import SwiftUI

// What a friend is playing or listening to, with its art and a running clock: in the buddy list
// for the selected friend, beside a DM, and on profiles.
struct ActivityCard: View {
    let activity: JObj
    @State private var appIcon: String?   // the game's own icon, for activities without a picture

    var body: some View {
        let app = activity.str("application_id"), assets = activity.obj("assets")
        let large = ActivityCard.assetUrl(app, assets?.str("large_image")) ?? appIcon
        VStack(alignment: .leading, spacing: 4) {
            Text(Presence.describe(activity) ?? "").font(.system(size: ts(11), weight: .bold)).foregroundStyle(Theme.accent).lineLimit(2)
            HStack(alignment: .top, spacing: 8) {
                if let large {
                    RemoteImage(url: large, corner: 3).frame(width: 48, height: 48)
                        .overlay(alignment: .bottomTrailing) {
                            if let small = ActivityCard.assetUrl(app, assets?.str("small_image")) {
                                RemoteImage(url: small, corner: 9).frame(width: 18, height: 18)
                                    .overlay(Circle().stroke(Theme.window, lineWidth: 2)).offset(x: 4, y: 4)
                            }
                        }
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(ActivityCard.lines(activity).enumerated()), id: \.offset) { Text($1).lineLimit(2) }
                    if ActivityCard.clock(activity, now: Date()) != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(ActivityCard.clock(activity, now: ctx.date) ?? "").foregroundStyle(Theme.sub).monospacedDigit()
                        }
                    }
                }
                .font(.system(size: ts(11)))
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.window)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.accentLight))
        .task(id: app) {
            appIcon = nil
            if let app, ActivityCard.assetUrl(app, assets?.str("large_image")) == nil { appIcon = await GameBoard.info(app).iconUrl }
        }
    }

    // Under the title: details and state with the party's size, or a song's album.
    static func lines(_ a: JObj) -> [String] {
        if a.str("name") == "Spotify" && a.long("type") == 2 { return a.obj("assets")?.str("large_text").map { ["on " + $0] } ?? [] }
        var state = a.str("state")
        if let size = a.obj("party")?.strs("size"), size.count == 2 { state = [state, "(\(size[0]) of \(size[1]))"].compactMap { $0 }.joined(separator: " ") }
        return [a.str("details"), state].compactMap { $0 }.filter { !$0.isEmpty }
    }

    // "4:10 left" when it says when it ends, else "12:45 elapsed".
    static func clock(_ a: JObj, now: Date) -> String? {
        guard let t = a.obj("timestamps") else { return nil }
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        if t.long("end") > ms { return time(t.long("end") - ms) + " left" }
        return t.long("start") > 0 ? time(ms - t.long("start")) + " elapsed" : nil
    }

    private static func time(_ ms: Int64) -> String {
        let secs = max(0, ms / 1000), h = secs / 3600, m = secs % 3600 / 60, s = secs % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func assetUrl(_ appId: String?, _ asset: String?) -> String? {
        guard let asset, !asset.isEmpty else { return nil }
        if asset.hasPrefix("mp:") { return "https://media.discordapp.net/" + asset.dropFirst(3) }
        if asset.hasPrefix("spotify:") { return "https://i.scdn.co/image/" + asset.dropFirst(8) }
        if asset.hasPrefix("http") { return asset }
        return appId.map { "https://cdn.discordapp.com/app-assets/\($0)/\(asset).png?size=128" }
    }
}
