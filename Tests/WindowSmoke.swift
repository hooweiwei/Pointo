import AppKit

// Runs only in the temporary app created by window-smoke.sh.
func windowSmoke() {
  setbuf(stdout, nil)
  let c = controller
  let b = WindowBridge.shared
  if ProcessInfo.processInfo.environment["WINDOW_FAIL_START"] == "1" {
    if WindowBridge.child { exit(3) }
    DispatchQueue.main.async { c.settings(.general) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
      precondition(!b.remote && !b.canRoute && c.prefsWindow != nil)
      c.prefsWindow?.close()
      defaults.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
      print("PASS startup recovery")
      exit(0)
    }
    return
  }
  let single = defaults.bool(forKey: "singleProcess")
  let start = ProcessInfo.processInfo.systemUptime
  func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - start }
  var phase = 0
  var uiPhase = 0
  var didClear = false
  var cycles = 0
  var closed = 0.0
  var childPID: pid_t?
  let shotFolder = FileManager.default.temporaryDirectory
  var receivedCatalog = false
  let subscription = VideoFlow.catalogUpdates.sink { list in
    receivedCatalog = list.first?.id == "smoke"
  }
  if !WindowBridge.child {
    defaults.set(true, forKey: "migrated")
    defaults.synchronize()
  }
  Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
    _ = subscription
    autoreleasepool {
      if elapsed() > 24 {
        print("timeout", phase, uiPhase, WindowBridge.child, b.state as Any, receivedCatalog, c.prefs.repeatFolder as Any)
        exit(1)
      }
      if WindowBridge.child || single {
        if WindowBridge.child { precondition(c.status == nil) }
        if uiPhase == 0, c.prefsWindow != nil {
          c.prefs.allowRecovery = true
          c.prefs.snapWindows = false
          c.prefs.theme.hex = "#479B78"
          c.prefs.closeAfterDrag = false
          c.prefs.closeAfterSave = false
          uiPhase = 8
        } else if uiPhase == 8, c.prefs.repeatFolder == shotFolder {
          VideoFlow.publishCatalog([Flow(id: "smoke", name: "Test")])
          c.prefsWindow?.close()
          uiPhase = 1
        } else if uiPhase == 1, let e = c.editor {
          e.recapture(scroll: cycles.isMultiple(of: 2))
          uiPhase = 4
        } else if uiPhase == 4, let e = c.editor, e.recaptureID == nil {
          precondition(e.window.isVisible && e.switches.isVisible)
          print("PASS restore on unavailable capture display")
          precondition(e.renderer.image.width == 3840 && e.name == "Test.png")
          e.sheet.marks.append(
            Mark(tool: .arrow, style: Style(), a: .zero, b: CGPoint(x: 150, y: 150)))
          guard let output = e.output() else { exit(2) }
          RecentEdit.shared.remember(e)
          c.pin(output, e.name)
          e.close()
          uiPhase = 2
        } else if uiPhase == 2, let p = c.pins.first, !p.panel.isVisible {
          if !didClear {
            guard RecentEdit.shared.available else { return }
            RecentEdit.shared.clearFromSettings()
            didClear = true
            uiPhase = 7
          } else {
            p.closePin()
            uiPhase = 1
          }
        } else if uiPhase == 7 && !RecentEdit.shared.available {
          precondition(c.prefs.allowRecovery)
          c.pins.first?.closePin()
          uiPhase = 1
        }
        if WindowBridge.child { return }
      } else {
        precondition(c.editor == nil && c.prefsWindow == nil && c.pins.isEmpty)
      }
      switch phase {
      case 0:
        print(single ? "single" : "split", "host", getpid(), footprint())
        c.settings(.general)
        phase = 1
      case 1 where c.prefs.allowRecovery && !c.prefs.snapWindows
        && c.prefs.theme.hex == "#479B78" && !c.prefs.closeAfterSave && !c.prefs.closeAfterDrag:
        if cycles == 0 {
          if c.prefs.repeatFolder != shotFolder { c.prefs.repeatFolder = shotFolder }
          guard receivedCatalog else { return }
          print("PASS shot folder and video catalog sync")
          childPID = b.pid
        }
        if !single { precondition(childPID != nil && b.pid == childPID) }
        let ctx = CGContext(
          data: nil, width: 3840, height: 2160, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0.6, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let area = RepeatArea(display: "unavailable", size: CGSize(width: 4000, height: 2400),
          scale: 1, rect: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        c.open(ctx.makeImage()!, name: "Test.png", area: area) { ok in precondition(ok) }
        phase = 2
      case 2
      where (single ? c.pins.first?.panel.isVisible : b.state?.visible) == true
        && RecentEdit.shared.current != nil:
        print("pin", cycles + 1, "combined MiB", footprint() + (b.pid.map(footprint) ?? 0))
        c.invoke(4)
        phase = 3
      case 3 where single ? c.pins.isEmpty : b.state?.pins == 0:
        if cycles == 0 {
          precondition(RecentEdit.shared.current == nil && c.prefs.allowRecovery)
          print("PASS clear from settings without disabling recovery")
        }
        cycles += 1
        closed = elapsed()
        phase = cycles == 6 ? 4 : 1
      case 4 where elapsed() - closed > 5.5 && !b.remote:
        print("idle after six sessions", elapsed(), footprint())
        precondition(single || b.canRoute)
        precondition(RecentEdit.shared.current?.sheet.marks.count == 1)
        c.invoke(13)
        phase = 5
        uiPhase = 3
      case 5 where single ? c.editor != nil : b.state?.editor == true:
        if !single {
          precondition(b.pid != childPID)
          b.post(.quit)
        }
        print("restored", elapsed())
        phase = 6
      case 6 where !b.remote:
        precondition(single || b.canRoute)
        defaults.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        defaults.synchronize()
        print("PASS window lifecycle")
        exit(0)
      default: break
      }
    }
  }
}
private func footprint(_ pid: pid_t = getpid()) -> Double {
  var usage = rusage_info_v4()
  let result = withUnsafeMutablePointer(to: &usage) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
    }
  }
  return result == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : 0
}
