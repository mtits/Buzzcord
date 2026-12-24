import Foundation

// The video half of a call, as the rest of the app sees it. A person is named by user id.
@MainActor
extension VoiceCall {
    var cameraOn: Bool { false }
    var sharing: Bool { false }
    // Discord's own limits for sharing: 1080p with Nitro or on a boosted server, else 720p.
    var maxScreenHeight: Int { 720 }
    func hasCamera(_ userId: String) -> Bool { session.voiceStates[userId].map { $0.channelId == channel.id && $0.selfVideo } ?? false }
    func hasScreen(_ userId: String) -> Bool { session.voiceStates[userId].map { $0.channelId == channel.id && $0.selfStream } ?? false }
    func isLive(_ owner: String) -> Bool { false }
    func isWatching(_ owner: String) -> Bool { false }
}
