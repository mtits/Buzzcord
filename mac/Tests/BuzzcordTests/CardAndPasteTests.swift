import XCTest
@testable import Buzzcord

// The activity card's lines, pictures copied in a browser, and the emoji picker's server emoji.
@MainActor
final class CardAndPasteTests: XCTestCase {
    func testActivityCardLines() {
        let game: JObj = ["type": 0, "name": "Star Courier", "details": "Chapter 2", "state": "In a group", "party": ["size": [2, 4]],
                          "timestamps": ["start": 1_000_000]]
        XCTAssertEqual(ActivityCard.lines(game), ["Chapter 2", "In a group (2 of 4)"])
        XCTAssertEqual(ActivityCard.clock(game, now: Date(timeIntervalSince1970: 1000 + 3725)), "1:02:05 elapsed")
        let song: JObj = ["type": 2, "name": "Spotify", "details": "A Song", "state": "A Band", "assets": ["large_text": "An Album"],
                          "timestamps": ["start": 1_000_000, "end": 1_200_000]]
        XCTAssertEqual(ActivityCard.lines(song), ["on An Album"])
        XCTAssertEqual(ActivityCard.clock(song, now: Date(timeIntervalSince1970: 1190)), "0:10 left")
        XCTAssertNil(ActivityCard.clock(["name": "x"], now: Date()))
        XCTAssertEqual(ActivityCard.assetUrl("5", "mp:external/abc"), "https://media.discordapp.net/external/abc")
        XCTAssertEqual(ActivityCard.assetUrl("5", "spotify:abc"), "https://i.scdn.co/image/abc")
        XCTAssertEqual(ActivityCard.assetUrl("5", "https://example.com/a.png"), "https://example.com/a.png")
        XCTAssertNil(ActivityCard.assetUrl("5", nil))
    }

    // A browser's Copy Image has only a still copy; its HTML has the original's address.
    func testPicturesCopiedInABrowser() async {
        let png = PastePick.Item(type: "public.png", ext: "png")
        let html = "<meta charset='utf-8'><img src=\"https://example.com/dance.gif?a=1&amp;b=2\" alt=\"\"/>"
        XCTAssertEqual(PastePick.imageSrc(html), "https://example.com/dance.gif?a=1&b=2")
        XCTAssertNil(PastePick.imageSrc("<p>look <img src=\"https://example.com/a.png\"></p>"), "words around it")
        XCTAssertNil(PastePick.imageSrc("<img src=\"https://example.com/a.png\"><img src=\"https://example.com/b.png\">"))
        XCTAssertNil(PastePick.imageSrc("<img src=\"file:///etc/hosts\">"))
        XCTAssertEqual(PastePick.choose([["public.html", "public.png"]], text: nil, imageSrc: "https://example.com/dance.gif"), .remote("https://example.com/dance.gif", [png]))
        XCTAssertEqual(PastePick.choose([["public.html", "public.utf8-plain-text"]], text: "hello", imageSrc: "https://example.com/a.png"), .text)
        XCTAssertEqual(PastePick.choose([["com.compuserve.gif", "public.html"]], text: nil, imageSrc: "https://example.com/a.gif"),
                       .data([.init(type: "com.compuserve.gif", ext: "gif")]), "already the real thing")
        let gif = Data("GIF89a".utf8) + Data([1, 0, 1, 0, 0x80, 0, 0, 0x3B])
        let fetched = await PastePick.fetchOriginal("data:image/gif;base64," + gif.base64EncodedString())
        XCTAssertEqual(fetched, gif)
        let text = await PastePick.fetchOriginal("data:image/gif;base64," + Data("not a picture at all".utf8).base64EncodedString())
        XCTAssertNil(text)
    }

    func testServerEmojiInThePicker() {
        let emojis: [JObj] = [["id": "1", "name": "gg"], ["id": "2", "name": "dance", "animated": true], ["id": "3", "name": "gone", "available": false]]
        XCTAssertEqual(EmojiPicker.serverItems(emojis, allowAnimated: false), [.server(id: "1", name: "gg")], "an animated one needs Nitro in a message")
        XCTAssertEqual(EmojiPicker.serverItems(emojis, allowAnimated: true).map(\.reactionKey), ["gg:1", "dance:2"])
        XCTAssertEqual(EmojiPicker.Item.server(id: "1", name: "gg").insertion, "<:gg:1>")
        XCTAssertEqual(EmojiPicker.Item.text("🎉").insertion, "🎉")
    }
}
