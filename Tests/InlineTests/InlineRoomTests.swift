@testable import Inline
import XCTest

@MainActor
final class InlineRoomTests: XCTestCase {
    private let id = "aaaaaaaaaaaa"
    private var store: UserDefaults!

    override func setUp() async throws {
        store = UserDefaults(suiteName: "inline-tests")
        store.removePersistentDomain(forName: "inline-tests")
        URLProtocol.registerClass(Fake.self)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(Fake.self)
    }

    private func room(_ whenDown: InlineRoom.WhenDown = .letIn) -> InlineRoom {
        InlineRoom(id, whenDown: whenDown, queue: URL(string: "https://queue.test")!, store: store)
    }

    func testKeepsThePassAndSendsItWhileItLasts() async {
        var request = URLRequest(url: URL(string: "https://shop.test")!)
        room().authorize(&request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Inline-Pass"), "none")

        room().keep("a.b", seconds: 60)
        room().authorize(&request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Inline-Pass"), "a.b")
        let entry = await room().enter()
        XCTAssertEqual(entry, .letIn(pass: "a.b"))

        room().keep("c.d", seconds: 0)
        XCTAssertNil(room().pass)
    }

    func testGoesStraightOnWhenTheRoomIsOff() async {
        for off in ["draft", "ended"] {
            Fake.answer = (200, #"{"status":"\#(off)"}"#)
            let entry = await room().enter()
            XCTAssertEqual(entry, .letIn(pass: nil))
        }
    }

    func testDoesWhatTheOwnerChoseWhenTheRoomCantBeReached() async {
        for down in [(500, "oops"), (404, "{}"), (200, "not json")] {
            Fake.answer = down
            let letIn = await room().enter()
            XCTAssertEqual(letIn, .letIn(pass: nil))
            let held = await room(.hold).enter()
            XCTAssertEqual(held, .unavailable)
        }
    }

    func testRecognisesTheGuardAndForgetsThePassItRefused() {
        let room = room()
        room.keep("a.b", seconds: 60)
        let answer = { (status: Int, body: String) in
            room.mustWait(HTTPURLResponse(url: room.address, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        XCTAssertFalse(answer(200, "{}"))
        XCTAssertFalse(answer(429, "Too many requests"))
        XCTAssertFalse(answer(429, #"{"error":"slow down"}"#))
        XCTAssertEqual(room.pass, "a.b")
        XCTAssertTrue(answer(429, #"{"error":{"code":"queue","url":"https://queue.useinline.app/r/x"}}"#))
        XCTAssertNil(room.pass)
    }

    // MARK: The page

    private func page(patience: TimeInterval = 60) -> (InlineViewController, () -> [InlineViewController.Answer]) {
        var answers: [InlineViewController.Answer] = []
        let page = InlineViewController(address: URL(string: "https://queue.invalid/r/\(id)")!, patience: patience) { answers.append($0) }
        page.loadViewIfNeeded()
        return (page, { answers })
    }

    func testStaysHiddenUntilThereIsALineAndAnswersOnce() {
        let (page, answers) = page()
        XCTAssertFalse(page.shown)
        page.hear("not json")
        page.hear(#"{"type":"admitted"}"#)
        page.hear(#"{"type":"something new"}"#)
        XCTAssertEqual(answers(), [])
        page.hear(#"{"type":"waiting"}"#)
        XCTAssertTrue(page.shown)
        page.hear(#"{"type":"admitted","pass":"a.b","seconds":60}"#)
        page.hear(#"{"type":"open"}"#)
        XCTAssertEqual(answers(), [.admitted(pass: "a.b", seconds: 60)])
    }

    func testGivesUpOnAPageThatSaysNothing() async throws {
        let (page, answers) = page(patience: 0.2)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(answers(), [.unavailable])
        _ = page
    }
}

/// Stands in for the network.
private final class Fake: URLProtocol {
    nonisolated(unsafe) static var answer = (200, "")

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "queue.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (status, body) = Self.answer
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
