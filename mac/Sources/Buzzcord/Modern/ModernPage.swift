import AppKit
import WebKit

// Hands the web view the modern layout's page (ui/, the same files Windows runs) from the app's
// own Resources, and nothing else. The policy is the Windows one: the page has no network except
// Discord's picture hosts, and can't run anything that isn't one of these files.
@MainActor
final class ModernPage: NSObject, WKURLSchemeHandler {
    static let scheme = "buzzcord-ui"
    static let origin = scheme + "://app/"
    static let start = URL(string: origin + "index.html")!

    static let pictures = "https://cdn.discordapp.com https://media.discordapp.net https://images-ext-1.discordapp.net https://images-ext-2.discordapp.net"
    static let policy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https://i.scdn.co "
        + pictures + "; media-src " + pictures + "; base-uri 'none'; form-action 'none'"

    // ui/ also holds the Windows call window and the page's own test bench, which the Mac doesn't
    // ship. build.sh copies these.
    static let files = ["index.html", "style.css", "core.js", "emoji.js", "list.js", "chat.js", "info.js", "inbox.js", "windows.js", "app.js"]
    private static let types = ["html": "text/html", "js": "text/javascript", "css": "text/css"]

    static let folder: URL? = {
        if let u = Bundle.main.resourceURL?.appendingPathComponent("ui"), FileManager.default.fileExists(atPath: u.path) { return u }
        #if DEBUG
        return URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../../ui").standardized   // swift run and swift test have no bundle
        #else
        return nil
        #endif
    }()

    static func file(_ name: String) -> Data? {
        guard files.contains(name), let folder else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(name))
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let name = String(url.path.dropFirst()), data = Self.file(name), type = Self.types[url.pathExtension] ?? "text/plain"
        guard let head = HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Type": type + "; charset=utf-8", "Cache-Control": "no-store", "Content-Security-Policy": Self.policy]) else { return }
        task.didReceive(head)
        task.didReceive(data ?? Data())
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    // Keys in order, so the same state is the same text and needn't be sent again. Checked first:
    // JSONSerialization throws an Objective-C exception, which Swift can't catch, for a value it can't write.
    static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else {
            Log.write("modern: something the page can't be told: \(type(of: value))")
            return "null"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// The page's web view. Files dropped on it are taken here: WebKit never tells a page where a file is.
final class ModernWeb: WKWebView {
    var canTake: () -> Bool = { false }   // a chat is open and you can write in it
    var onDrag: ((Bool) -> Void)?
    var onDropFiles: (([URL]) -> Void)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard DroppedFiles.has(sender) else { return super.draggingEntered(sender) }
        guard canTake() else { return [] }
        onDrag?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard DroppedFiles.has(sender) else { return super.draggingUpdated(sender) }
        return canTake() ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDrag?(false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDrag?(false)
        guard DroppedFiles.has(sender) else { return super.performDragOperation(sender) }
        guard canTake(), let onDropFiles else { return false }
        return DroppedFiles.take(sender, onDropFiles)
    }
}
