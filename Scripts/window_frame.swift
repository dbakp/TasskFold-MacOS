// window_frame.swift <pid>: prints the window IDs of that process's on-screen, normal-level windows with a real size,
// largest (the main window) first, one per line. Used by capture_onscreen.sh so that only the probe's own windows are
// captured, by window ID; no screen area is ever captured, so other apps' windows can never appear in the image.
import AppKit
let pid = Int32(CommandLine.arguments[1]) ?? 0
var windows: [(id: Int, area: CGFloat)] = []
for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [] {
    guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
          let id = w[kCGWindowNumber as String] as? Int,
          let dict = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict), r.width > 200 else { continue }
    windows.append((id, r.width * r.height))
}
guard !windows.isEmpty else { exit(1) }
for w in windows.sorted(by: { $0.area > $1.area }) { print(w.id) }
