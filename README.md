# Inline for iOS

Shows your waiting room in your app while there is a line, and lets people through when there isn't. iOS 15 and newer, no other libraries.

## Install it

In Xcode, choose File, Add Package Dependencies, and enter `https://github.com/useinline-app/inline-ios`. Or in `Package.swift`:

```swift
.package(url: "https://github.com/useinline-app/inline-ios", from: "0.1.0")
```

## Use it

```swift
let room = InlineRoom("your room's ID")

func checkOut() async throws {
    var request = URLRequest(url: checkout)
    room.authorize(&request)
    let (body, response) = try await URLSession.shared.data(for: request)
    if room.mustWait(response, body) {
        switch await room.enter() {
        case .letIn: try await checkOut()
        case .closed: break       // they keep their place
        case .unavailable: break  // only with whenDown: .hold
        }
    }
}
```

- `authorize` adds the pass, or says that there is none. Use it on every request to your protected API.
- Your API needs an [Inline guard](https://useinline.app/docs/snippets), which checks the pass. Without one, the waiting room can be got around.
- **Release your update before you turn the guard on for everyone.** Older versions of your app can't show the waiting room.
- `enter()` can also be called first, before any request. Someone who still has a pass goes straight through. It shows the room over whatever is on the screen; pass a view controller to choose.
- `forget()` ends the pass early, for example after a purchase.
- `whenDown: .hold` holds people when the waiting room can't be reached. The standard is to let them in.

Your room's secret and API key never belong in an app.

## Help

The tests that run it against a real waiting room are in our own repository. Tell us about problems at contact@useinline.app.
