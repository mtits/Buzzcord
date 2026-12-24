import AppKit

enum CallAction {
    case camera, screen
    case watch(String)   // whose screen
}

// The video window of a call, for both layouts: everyone's cameras and shared screens, and ours.
@MainActor
enum CallWindow {
    static func open(_ call: VoiceCall?, _ action: CallAction? = nil) {}
    // The Camera and Share buttons elsewhere: on opens the window, off needs no window.
    static func toggle(_ call: VoiceCall?, screen: Bool) {}
}
