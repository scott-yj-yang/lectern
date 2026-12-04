import AppKit

/// Development aid: `AcademicTTS --login --dump-status-item DIR` waits 4 s, then draws the app's own
/// menu bar button(s) to `status-item-N.png` and describes their views (button title, image size,
/// template flag) in `status-item.txt`, then quits. No screen-recording permission needed.
@MainActor
enum StatusItemDump {
    static func write(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var lines: [String] = []
        for (n, window) in NSApp.windows.enumerated() where String(describing: type(of: window)).contains("StatusBar") {
            lines.append("window \(n): \(type(of: window)) frame=\(window.frame) appearance=\(window.effectiveAppearance.name.rawValue)")
            func walk(_ view: NSView, depth: Int) {
                var line = String(repeating: "  ", count: depth) + "\(type(of: view)) frame=\(view.frame)"
                if let button = view as? NSButton {
                    line += " title=\"\(button.title)\" attributed=\"\(button.attributedTitle.string)\" imagePosition=\(button.imagePosition.rawValue)"
                    if let image = button.image { line += " image=\(image.size) template=\(image.isTemplate) reps=\(image.representations.count)" }
                }
                lines.append(line)
                view.subviews.forEach { walk($0, depth: depth + 1) }
            }
            if let content = window.contentView {
                walk(content, depth: 1)
                if let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("status-item-\(n).png"))
                }
            }
        }
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("status-item.txt"), atomically: true, encoding: .utf8)
    }
}
