import AppKit

// Options > Text Size: Small, Normal, Large or Larger, on top of macOS's own display scaling.
// It's read once at launch, so a change applies after a restart (Buzzcord offers one), as on
// Windows. Fonts in the buddy list, chat windows and lists go through ts(); the chat pages are
// zoomed by the same factor.
enum TextSize {
    static let choices: [(percent: Int, label: String)] = [(90, "Small"), (100, "Normal"), (115, "Large"), (130, "Larger")]

    static func valid(_ percent: Int) -> Int { choices.contains { $0.percent == percent } ? percent : 100 }

    static var saved: Int { valid((UserDefaults.standard.object(forKey: "TextSize") as? NSNumber)?.intValue ?? 100) }

    // --textsize 130 on the command line tries a size without saving it (for the demo).
    static let percent: Int = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--textsize"), i + 1 < args.count, let p = Int(args[i + 1]) { return valid(p) }
        return saved
    }()

    static let scale = CGFloat(percent) / 100

    static func scaled(_ v: CGFloat, percent: Int) -> CGFloat { (v * CGFloat(percent) / 100 * 2).rounded() / 2 }
}

// A font size at the chosen text size, to the nearest half point.
func ts(_ v: CGFloat) -> CGFloat { TextSize.scale == 1 ? v : TextSize.scaled(v, percent: TextSize.percent) }

// Options > Theme: follow macOS, or always light or dark.
@MainActor
enum ThemeChoice {
    static let choices: [(key: String, label: String)] = [("system", "Match macOS"), ("light", "Light"), ("dark", "Dark")]

    static var current: String {
        let v = Prefs.string("Theme") ?? "system"
        return choices.contains { $0.key == v } ? v : "system"
    }

    static func apply() {
        switch current {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    static func set(_ key: String) {
        Prefs.set("Theme", key)
        apply()
    }
}

@MainActor
enum Relaunch {
    // Quits and opens Buzzcord again once this copy has gone.
    static func now() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open -n \"$1\"", "sh", Bundle.main.bundlePath]
        do { try p.run() } catch { showError("Buzzcord couldn't restart itself: \(error.localizedDescription)\n\nQuit and open it again."); return }
        NSApp.terminate(nil)
    }
}
