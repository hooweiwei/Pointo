import AppKit

// Native drag panel with a synthetic preview, no camera or screen permissions.
func runChecks() {
  setbuf(stdout, nil)
  NSApp.setActivationPolicy(.accessory)
  let canvas = RecordingCanvas(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
  let panel = NSPanel(contentRect: canvas.bounds, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  panel.contentView = canvas
  panel.isReleasedWhenClosed = false
  panel.backgroundColor = .clear
  panel.isOpaque = false
  panel.orderFrontRegardless()
  let camera = RecordingCamera()
  autoreleasepool { camera.preview(in: canvas, style: CameraStyle()) }
  func measure(_ label: String, count: Int, _ action: (Int) -> Void) {
    let start = ProcessInfo.processInfo.systemUptime
    for i in 0..<count { autoreleasepool { action(i) } }
    let total = ProcessInfo.processInfo.systemUptime - start
    print(label, count, String(format: "%.3f µs/event", total * 1_000_000 / Double(count)))
  }
  func footprint() {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    precondition(result == KERN_SUCCESS)
    print(String(format: "%.2f MiB", Double(info.phys_footprint) / 1_048_576))
  }
  for _ in 0..<3 {
    measure("layout", count: 5000) { _ in camera.layout() }
    measure("drag", count: 1000) { i in
      camera.drag(to: CGPoint(x: 20 + i % 550, y: 50 + i % 250), snap: false)
    }
  }
  autoreleasepool { camera.close() }
  let handles = NSHashTable<NSPanel>.weakObjects()
  for _ in 0..<3 {
    for _ in 0..<100 {
      autoreleasepool {
        camera.preview(in: canvas, style: CameraStyle())
        handles.add(camera.controls!)
        camera.close()
        camera.preview(in: canvas, style: CameraStyle())
        handles.add(camera.controls!)
        camera.close()
      }
      autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
      precondition(camera.controls == nil && canvas.subviews.isEmpty)
    }
    footprint()
    autoreleasepool { print("retained panels", handles.allObjects.count) }
  }
  autoreleasepool { camera.shutdown() }
  autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }
  precondition(handles.allObjects.isEmpty)
  print("PASS no retained controls after shutdown")
  panel.close()
}
