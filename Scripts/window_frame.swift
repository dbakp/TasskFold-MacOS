// window_frame.swift <pid>: prints "x,y,w,h" (global points, top-left origin) of the union of that process's on-screen
// windows with a real size. Used by capture_onscreen.sh so that only the probe's own area is captured.
import AppKit
let pid = Int32(CommandLine.arguments[1]) ?? 0
var union = CGRect.null
var main = CGRect.null
for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [] {
    guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
          let dict = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict), r.width > 200 else { continue }
    union = union.union(r)
    if r.width * r.height > main.width * main.height || main.isNull { main = r }
}
guard !union.isNull else { exit(1) }
// A popover that hangs off the main window would put pixels of whatever is behind it into the image: refuse.
guard main.insetBy(dx: -1, dy: -1).contains(union) else { FileHandle.standardError.write(Data("windows extend past the main window; raise --window-height\n".utf8)); exit(2) }
print("\(Int(union.minX)),\(Int(union.minY)),\(Int(union.width)),\(Int(union.height))")
