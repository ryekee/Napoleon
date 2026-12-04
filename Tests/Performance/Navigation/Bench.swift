import AppKit
import NapoleonCore
import QuartzCore

@main struct Bench {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    guard
      let owner = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
        .first,
      owner.icon != nil
    else { fatalError("Finder must be running and have an icon for this benchmark") }
    let pid = owner.processIdentifier
    let image = CGContext(
      data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      .makeImage()!
    for n in [4, 12, 36] {
      let windows = (1...n).map { i in
        WindowInfo(
          id: UInt32(i), pid: pid, appName: "Finder", appBundleID: "com.apple.finder",
          title: "Document \(i)")
      }
      let oldItems = windows.map { BaselineSwitcherItem([$0]) }
      let newItems = windows.map { SwitcherItem([$0]) }
      let oldView = BaselineSwitcherView(frame: .zero, style: .default)
      let newView = SwitcherView(frame: .zero, style: .default)
      let panels = [oldView as NSView, newView as NSView].map { view in
        let w = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
          backing: .buffered, defer: false)
        w.contentView = view
        return w
      }
      func icon(_ info: WindowInfo) -> NSImage? {
        NSRunningApplication(processIdentifier: info.pid)?.icon
      }
      func old(_ index: Int) {
        oldView.render(
          items: oldItems, selected: index, query: "", groupingByApplication: false,
          showsGroupingToggle: true, iconProvider: icon, thumbnailProvider: { _ in image })
      }
      old(0)
      newView.render(
        items: newItems, selected: 0, query: "", groupingByApplication: false,
        showsGroupingToggle: true, iconProvider: icon, thumbnailProvider: { _ in image })
      withExtendedLifetime(panels) {
        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        for i in 1...260 {
          for baseline in [i.isMultiple(of: 2), !i.isMultiple(of: 2)] {
            let start = DispatchTime.now().uptimeNanoseconds
            if baseline { old(i % n) } else { newView.updateSelection(i % n) }
            let end = DispatchTime.now().uptimeNanoseconds
            CATransaction.flush()
            guard i > 40 else { continue }
            let us = Double(end - start) / 1000
            if baseline { oldTimes.append(us) } else { newTimes.append(us) }
          }
        }
        oldTimes.sort()
        newTimes.sort()
        print(
          "unit=µs windows=\(n) old50=\(oldTimes[110]) new50=\(newTimes[110]) old95=\(oldTimes[209]) new95=\(newTimes[209])"
        )
      }
    }
  }
}
