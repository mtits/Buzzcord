import Foundation

// What an alert may do, by your status and whether a game is running. Alerts always go into the
// history; this decides the rest. Same rule as Notifier.Decide on Windows.
extension Notifier {
    struct Decision: Equatable { var popup = false, sound = false, banner = false }

    static var quietWhileGaming: Bool { Prefs.bool("QuietWhileGaming", true) }

    // Busy: nothing interrupts. Gaming: no windows or sounds, just the banner. Otherwise as configured.
    nonisolated static func decide(status: String, gaming: Bool, quietWhileGaming: Bool, popups: Bool) -> Decision {
        if status == "dnd" { return Decision() }
        if gaming && quietWhileGaming { return Decision(banner: true) }
        return Decision(popup: popups, sound: true, banner: true)
    }

    static func decide(for s: Session) -> Decision {
        decide(status: s.status, gaming: GameDetector.shared.gaming, quietWhileGaming: quietWhileGaming, popups: Prefs.bool("PopupIMs", true))
    }
}
