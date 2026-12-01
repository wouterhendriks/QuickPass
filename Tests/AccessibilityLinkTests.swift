/* swiftc $(find Sources/QuickPass -name '*.swift' ! -name SnelWachtwoordApp.swift) Tests/AccessibilityLinkTests.swift -o /tmp/snelwachtwoord-link-tests && /tmp/snelwachtwoord-link-tests */
import SwiftUI
import Vision

private final class DeniedPasswords: PasswordsApp {
    override var hasAccess: Bool { false }
}

@main
struct AccessibilityLinkTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let model = SearchModel(preferences: .shared, passwords: DeniedPasswords(), persists: false)
        var opened: URL?
        let view = SearchView(model: model, preferences: .shared, activate: { _ in }, synchronize: {},
                              refreshAppleSearch: {}, toggleFavorite: { _ in }, copyFavorite: { _, _ in })
            .environment(\.openURL, OpenURLAction { opened = $0; return .handled })
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 680),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        func render() {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            window.displayIfNeeded()
        }
        model.toggleFavorite(Login(title: "Fixture", username: "test", index: 0, hasCode: false))
        render()
        func linkPosition() throws -> NSPoint? {
            let bounds = host.bounds
            let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds)!
            host.cacheDisplay(in: bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["nl-NL"]
            try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([request])
            for result in request.results ?? [] {
                guard let text = result.topCandidates(1).first,
                      let range = text.string.range(of: "Open Toegankelijkheid", options: .caseInsensitive),
                      let rect = try text.boundingBox(for: range)?.boundingBox else { continue }
                let y = host.isFlipped ? 1 - rect.midY : rect.midY
                return host.convert(NSPoint(x: rect.midX * bounds.width, y: y * bounds.height), to: nil)
            }
            return nil
        }
        guard let point = try! linkPosition() else { fatalError("Missing accessibility settings link") }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            // AppKit controls can track mouse-up inside the mouse-down handler.
            app.postEvent(event, atStart: false)
        }
        while let event = app.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: .distantPast, inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
        render()
        precondition(opened?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        model.status = "Andere melding"
        render()
        precondition((try! linkPosition()) == nil)
    }
}
