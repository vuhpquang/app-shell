import AppKit
import AppShellCore
import Testing
import UpdaterKit
@testable import AboutKit

private struct NotesTransport: UpdateTransport {
    func latestRelease(repo: String, userAgent: String) async throws -> Release {
        try Release.decode(Data(#"{"tag_name":"v1.0.0","body":"- Note","published_at":null,"assets":[]}"#.utf8))
    }
    func release(repo: String, tag: String, userAgent: String) async throws -> Release {
        try await latestRelease(repo: repo, userAgent: userAgent)
    }
    func download(_ url: URL) async throws -> URL { throw URLError(.cancelled) }
}

/// Done used to close `NSApp.keyWindow`. In SwiftUI-lifecycle apps `dismiss()` had already closed What's New,
/// so that was the app's main window, and apps that quit after their last window quit.
@MainActor
@Test func doneClosesOnlyTheWhatsNewWindow() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let main = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
    main.isReleasedWhenClosed = false
    main.makeKeyAndOrderFront(nil)
    defer { main.close() }

    // A test process is rarely the active app, so its `keyWindow` is unreliable: pin it to the main window,
    // the state Done ran into in the apps.
    let getter = try #require(class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.keyWindow)))
    let pinned: @convention(block) (AnyObject) -> NSWindow? = { _ in main }
    let original = method_setImplementation(getter, imp_implementationWithBlock(pinned))
    defer { method_setImplementation(getter, original) }

    let app = AppIdentity(name: "Test", tagline: "", repo: "a/b", firstYear: 2026)
    // Twice: the window is reused, so Done must work on every show.
    for _ in 1...2 {
        WhatsNewWindow.show(app: app, version: "1.0.0", transport: NotesTransport())
        let whatsNew = try #require(NSApp.windows.first { $0.isVisible && $0 !== main && $0.title == "What's New" })
        try await Task.sleep(for: .milliseconds(500))
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: whatsNew.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(whatsNew.performKeyEquivalent(with: enter))
        try await Task.sleep(for: .milliseconds(800))
        #expect(!whatsNew.isVisible)
        #expect(main.isVisible)
    }
}
