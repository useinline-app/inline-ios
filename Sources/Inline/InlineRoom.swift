import UIKit

/// One of your waiting rooms. Ask it to let someone in before something that can get busy, such as a checkout:
///
/// ```swift
/// let room = InlineRoom("your room's ID")
/// if case .letIn = await room.enter() {
///     var request = URLRequest(url: checkout)
///     room.authorize(&request)
///     …
/// }
/// ```
///
/// People only see the waiting room when there is a line. Call ``authorize(_:)`` on every request to your
/// protected API, where the Inline guard checks the pass. The room's secret stays on your server and is never
/// needed here.
@MainActor
public final class InlineRoom {
    /// How a visit to the waiting room went.
    public enum Entry: Equatable, Sendable {
        /// Go on. There is no pass when the room is off, or can't be reached and lets people in then.
        case letIn(pass: String?)
        /// They closed the waiting room. They keep their place for when they come back.
        case closed
        /// The waiting room can't be reached, and ``WhenDown/hold`` says to hold people then.
        case unavailable
    }

    public enum WhenDown: Sendable {
        /// Let people in, so a problem at Inline doesn't stop your sales. The guard on your server has the same setting.
        case letIn
        /// Hold them, for an event where a rush would be worse.
        case hold
    }

    /// The request header that holds the pass.
    public nonisolated static let header = "X-Inline-Pass"

    public let id: String
    let address: URL
    private let whenDown: WhenDown
    private let store: UserDefaults
    private var visit: Task<Entry, Never>?

    /// - Parameters:
    ///   - id: your waiting room's ID
    ///   - whenDown: what happens when the waiting room can't be reached
    ///   - queue: where waiting rooms are. Only for testing.
    public convenience init(_ id: String, whenDown: WhenDown = .letIn, queue: URL = URL(string: "https://queue.useinline.app")!) {
        self.init(id, whenDown: whenDown, queue: queue, store: .standard)
    }

    init(_ id: String, whenDown: WhenDown, queue: URL, store: UserDefaults) {
        precondition(id.range(of: "^[a-z0-9]{12}$", options: .regularExpression) != nil, "Inline: the room's ID is wrong")
        self.id = id
        self.whenDown = whenDown
        self.store = store
        address = queue.appendingPathComponent("r").appendingPathComponent(id)
    }

    // MARK: The pass

    private var key: String { "app.useinline.\(id)" }

    /// The pass of someone who was let in, until it ends.
    public var pass: String? {
        guard let kept = store.dictionary(forKey: key), let until = kept["until"] as? Date, until > Date() else { return nil }
        return kept["pass"] as? String
    }

    /// Adds the pass to a request to your protected API. Do this without a pass too: the guard then knows that it talks to an app.
    public func authorize(_ request: inout URLRequest) {
        request.setValue(pass ?? "none", forHTTPHeaderField: Self.header)
    }

    /// Whether your API's answer is the guard's "wait in line first". Then call ``enter(from:)`` and send the request again.
    /// A pass the guard didn't accept is forgotten.
    public func mustWait(_ response: URLResponse, _ body: Data) -> Bool {
        struct Answer: Decodable {
            struct Problem: Decodable { let code: String }
            let error: Problem
        }
        guard (response as? HTTPURLResponse)?.statusCode == 429, (try? JSONDecoder().decode(Answer.self, from: body))?.error.code == "queue" else { return false }
        forget()
        return true
    }

    /// Forgets the pass, for example after a purchase, so the next visit starts in line again.
    public func forget() {
        store.removeObject(forKey: key)
    }

    func keep(_ pass: String, seconds: TimeInterval) {
        store.set(["pass": pass, "until": Date().addingTimeInterval(seconds)], forKey: key)
    }

    // MARK: The line

    /// Lets someone in, at once or after waiting in line. Someone who still has a pass goes straight through.
    /// Calling it again while it is busy doesn't start a second visit; both get the same answer.
    ///
    /// - Parameter from: where to show the waiting room. Left out, that is whatever is on the screen.
    public func enter(from: UIViewController? = nil) async -> Entry {
        if let pass { return .letIn(pass: pass) }
        if let visit { return await visit.value }
        let mine = Task { await start(from: from) }
        visit = mine
        let entry = await mine.value
        visit = nil
        return entry
    }

    private func start(from: UIViewController?) async -> Entry {
        // Most of the time the room is off, and then the page isn't needed.
        guard let status = await status() else { return down }
        if status == "draft" || status == "ended" { return .letIn(pass: nil) }
        guard var below = from ?? Self.onScreen() else { return .closed }
        while let above = below.presentedViewController, !above.isBeingDismissed { below = above }
        guard below.viewIfLoaded?.window != nil else { return .closed }

        let answer = await withCheckedContinuation { done in
            let page = InlineViewController(address: address) { done.resume(returning: $0) }
            below.present(page, animated: false)
        }
        switch answer {
        case let .admitted(pass, seconds):
            keep(pass, seconds: seconds)
            return .letIn(pass: pass)
        case .open: return .letIn(pass: nil)
        case .closed: return .closed
        case .unavailable: return down
        }
    }

    private var down: Entry { whenDown == .letIn ? .letIn(pass: nil) : .unavailable }

    /// The room's state, or nil when it can't be reached or doesn't exist.
    private func status() async -> String? {
        struct Status: Decodable { let status: String }
        let request = URLRequest(url: address.appendingPathComponent("status"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        guard let (body, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Status.self, from: body))?.status
    }

    private static func onScreen() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return (scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first)?.rootViewController
    }
}
