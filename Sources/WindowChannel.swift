import AppKit

// One private socket pair per UI process. Each byte transfers ownership of a
// separate, unlinked file. No discoverable service, paths or clipboard traffic.
struct WindowRequest: Codable {
  var id = UUID()
  var source: URL?
  var anchor: CGRect?
  var name: String?
  var area: RepeatArea?
  var sheet: Sheet?
  var replacing: UUID?
  var pixels: WindowPixels?
}

// Copy only visible row bytes. A cropped image can have a larger backing store.
// Keep its native component order and ICC profile, and map it read-only in the UI.
struct WindowPixels: Codable {
  let width: Int
  let height: Int
  let bitmap: UInt32
  let profile: Data
  let intent: Int32

  init?(_ image: CGImage) {
    guard image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.decode == nil,
      image.colorSpace?.model == .rgb, let icc = image.colorSpace?.copyICCData()
    else { return nil }
    width = image.width
    height = image.height
    bitmap = image.bitmapInfo.rawValue
    profile = icc as Data
    intent = image.renderingIntent.rawValue
  }

  func read(_ file: FileHandle, offset: UInt64) throws -> CGImage {
    let error = Failure("无法读取窗口像素")
    let length = try file.seekToEnd()
    guard width > 0, height > 0, length > offset, length <= UInt64(Int.max),
      (length - offset) / 4 / UInt64(width) == UInt64(height),
      length - offset == UInt64(width) * UInt64(height) * 4,
      let space = CGColorSpace(iccData: profile as CFData),
      let base = mmap(nil, Int(length), PROT_READ, MAP_PRIVATE, file.fileDescriptor, 0),
      base != MAP_FAILED
    else { throw error }
    guard
      let provider = CGDataProvider(
        dataInfo: base, data: base.advanced(by: Int(offset)), size: Int(length - offset),
        releaseData: { base, ptr, count in
          if let base {
            munmap(base, base.distance(to: UnsafeMutableRawPointer(mutating: ptr)) + count)
          }
        })
    else {
      munmap(base, Int(length))
      throw error
    }
    guard
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: bitmap),
        provider: provider,
        decode: nil, shouldInterpolate: false,
        intent: CGColorRenderingIntent(rawValue: intent) ?? .defaultIntent)
    else { throw error }
    return image
  }
}

struct WindowState: Codable {
  var editor: Bool
  var settings: Int?
  var pins: Int
  var visible: Bool
  var passThrough: Bool
  var busy: Bool
  var recording: Bool
  var idle: Bool { !editor && settings == nil && pins == 0 && !busy }
}

struct HostState: Codable {
  var allowed: Bool
  var resetting: Bool
  var needsRestart: Bool
  var checking: Bool
  var downloading: Bool
  var installing: Bool
  var staged: Bool
  var available: String?
  var message: String
  var automatic: Bool
  var hasDraft: Bool
  var failures: Set<String>
}

enum WindowMessage: Codable {
  case open(WindowRequest)
  case accepted(UUID, Bool)
  case settings(String)
  case recapture(UUID, RepeatArea, Bool)
  case resumeCapture(UUID)
  case invoke(Int)
  case invoked
  case state(WindowState)
  case host(HostState)
  case preferences, restore, quit, cancelled, idle
  case videoOptionsChanged, repeatFolderChanged
  case videoCatalog([Flow])
  case clearDraft
  case draft(Sheet, String, URL?)
  case register(String, String)
  case registered(String, String, Bool)
  case permissions, authorize, repair, restart, check, download, cancelDownload, discard, install
  case refresh
  case conflict(String)
  case exiting
  case automatic(Bool)
  case requestQuit
  case failed(UUID)
  case ready
}

private func scratch() throws -> FileHandle {
  var path = Array(
    FileManager.default.temporaryDirectory.appendingPathComponent("Pointo-XXXXXX").path.utf8CString)
  let fd = mkstemp(&path)
  guard fd >= 0 else { throw Failure("无法创建窗口缓存") }
  let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  guard unlink(path) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) >= 0 else { throw Failure("无法保护窗口缓存") }
  return file
}

struct WindowPacket {
  let file: FileHandle
  let message: WindowMessage
  let offset: UInt64

  init(_ message: WindowMessage, image: CGImage? = nil, draft: Draft? = nil) throws {
    var payload = message
    var raw: CFData?
    if case .open(var request) = message, let image, let format = WindowPixels(image),
      let bytes = image.dataProvider?.data,
      CFDataGetLength(bytes) >= (image.height - 1) * image.bytesPerRow + image.width * 4
    {
      raw = bytes
      request.pixels = format
      payload = .open(request)
    }
    self.message = payload
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    let body = try encoder.encode(payload)
    guard body.count <= 64 << 20 else { throw Failure("标注数据过大") }
    file = try scratch()
    var n = UInt32(body.count)
    try file.write(contentsOf: withUnsafeBytes(of: &n) { Data($0) })
    try file.write(contentsOf: body)
    offset = UInt64((body.count + 4 + 63) & ~63)
    if image != nil || draft != nil { try file.seek(toOffset: offset) }
    if let raw, let image {
      try withExtendedLifetime(raw) {
        let ptr = UnsafeMutableRawPointer(mutating: CFDataGetBytePtr(raw)!)
        let stride = image.bytesPerRow
        let row = image.width * 4
        if stride == row {
          try file.write(
            contentsOf: Data(bytesNoCopy: ptr, count: row * image.height, deallocator: .none))
        } else {
          for y in 0..<image.height {
            try file.write(
              contentsOf: Data(
                bytesNoCopy: ptr.advanced(by: y * stride), count: row, deallocator: .none))
          }
        }
      }
    } else if let image {
      try writeImage(image)
    } else if let draft {
      try draft.copyOriginal(to: file)
    }
  }

  init(receiving file: FileHandle) throws {
    self.file = file
    try file.seek(toOffset: 0)
    guard let size = try file.read(upToCount: 4), size.count == 4 else { throw Failure("窗口数据不完整") }
    let n = Int(size.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    guard n > 0, n <= 64 << 20, let data = try file.read(upToCount: n), data.count == n else {
      throw Failure("窗口消息不完整")
    }
    offset = UInt64((n + 4 + 63) & ~63)
    message = try PropertyListDecoder().decode(WindowMessage.self, from: data)
  }

  // Other pixel formats use the same PNG path as recovery drafts.
  private func writeImage(_ image: CGImage) throws {
    guard let data = png(image) else { throw Failure("无法传递图片") }
    try file.write(contentsOf: data)
  }
  func image() throws -> CGImage {
    if case .open(let request) = message, let pixels = request.pixels {
      return try pixels.read(file, offset: offset)
    }
    return try Draft.read(file, offset: offset)
  }
}

final class WindowChannel {
  private let socket: FileHandle
  private let reader: DispatchSourceRead
  private let receive: (WindowPacket?) -> Void
  private var closed = false
  init(_ socket: FileHandle, receive: @escaping (WindowPacket?) -> Void) {
    self.socket = socket
    self.receive = receive
    let fd = socket.fileDescriptor
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    reader.setEventHandler { [weak self] in self?.read() }
    reader.setCancelHandler { try? socket.close() }
    reader.activate()
  }
  deinit { reader.cancel() }
  func close() {
    closed = true
    reader.cancel()
  }
  // Darwin aligns SCM_RIGHTS payloads to 4 bytes.
  private func transfer(_ outgoing: Int32?) -> Int32? {
    var control = [UInt32](repeating: 0, count: 4)
    var byte: UInt8 = 1
    return control.withUnsafeMutableBytes { raw in
      var header = cmsghdr(cmsg_len: 16, cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS)
      if let outgoing {
        raw.storeBytes(of: header, as: cmsghdr.self)
        raw.storeBytes(of: outgoing, toByteOffset: 12, as: Int32.self)
      }
      return withUnsafeMutablePointer(to: &byte) { ptr in
        var vector = iovec(iov_base: ptr, iov_len: 1)
        return withUnsafeMutablePointer(to: &vector) { io in
          var msg = msghdr()
          msg.msg_iov = io
          msg.msg_iovlen = 1
          msg.msg_control = raw.baseAddress
          msg.msg_controllen = 16
          let fd = socket.fileDescriptor
          if outgoing != nil { return sendmsg(fd, &msg, MSG_DONTWAIT) == 1 ? 0 : nil }
          guard recvmsg(fd, &msg, MSG_DONTWAIT) == 1, msg.msg_controllen == 16 else { return nil }
          header = raw.load(as: cmsghdr.self)
          guard header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_RIGHTS,
            header.cmsg_len == 16
          else { return nil }
          return raw.load(fromByteOffset: 12, as: Int32.self)
        }
      }
    }
  }
  @discardableResult func send(_ packet: WindowPacket) -> Bool {
    guard !closed else { return false }
    return withExtendedLifetime(packet) { transfer(packet.file.fileDescriptor) != nil }
  }
  @discardableResult func post(_ message: WindowMessage) -> Bool {
    guard let packet = try? WindowPacket(message) else { return false }
    return send(packet)
  }
  private func read() {
    guard !closed else { return }
    if let fd = transfer(nil) {
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      if fcntl(fd, F_SETFD, FD_CLOEXEC) >= 0, let packet = try? WindowPacket(receiving: file) {
        receive(packet)
        return
      }
    }
    close()
    receive(nil)
  }
}
