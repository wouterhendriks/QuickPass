/* swiftc $(find Sources/QuickPass -name '*.swift' ! -name SnelWachtwoordApp.swift) Tests/FavoritePanelTests.swift -o /tmp/snelwachtwoord-panel-tests && /tmp/snelwachtwoord-panel-tests */
import AppKit
import CoreImage
import Vision

private final class FixturePasswords: PasswordsApp {
    private var unlocked = false
    override var isRunning: Bool { true }
    var accessAllowed = true
    override var hasAccess: Bool { accessAllowed }
    override var canRefreshFavoritesSilently: Bool { false }
    override func visibleLogins(matching term: String) -> [Login] { [] }
    override func favoritePassword(for login: Login, fromLoadedList: Bool = false) throws -> String? {
        guard unlocked else { throw PasswordsError.locked }
        return "fixture-password"
    }
    override func unlock() -> Bool { unlocked = true; return true }
}

@main
struct FavoritePanelTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let store = FavoritePasswordStore(inMemory: true)
        let passwords = FixturePasswords()
        let model = SearchModel(preferences: .shared, passwords: passwords, persists: false, favoriteStore: store)
        let delegate = AppDelegate(model: model)
        delegate.setUpSearchPanel()
        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        let panel = app.windows.compactMap { $0 as? SearchPanel }.first!
        let login = Login(title: "Voorbeeld", username: "test", index: 0, hasCode: false)
        model.query = "Voor"
        delegate.toggleFavorite(login)
        func waitForSave() {
            let deadline = Date(timeIntervalSinceNow: 3)
            while model.busy && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
            precondition(!model.busy)
        }
        waitForSave()
        // AppKit can hand focus to another window just after the save callback runs.
        let otherWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
        otherWindow.makeKeyAndOrderFront(nil)
        // A quick unlock can finish before the delayed window-hide callback gets its turn.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.2))
        precondition(model.favorites.contains(login))
        precondition(panel.isVisible && model.query == "Voor", "Panel disappeared after adding the favorite")
        let content = panel.contentView!
        let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["nl-NL"]
        request.minimumTextHeight = 0.008
        // The panel draws its text over a transparent material.
        let image = CIImage(cgImage: bitmap.cgImage!)
        let background = CIImage(color: .white).cropped(to: image.extent)
        try VNImageRequestHandler(ciImage: image.composited(over: background)).perform([request])
        let visibleText = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        precondition(visibleText.contains("toegevoegd aan je favorieten"), "Rendered fixture: \(visibleText)")

        for confirm in [false, true] {
            var sawDialog = false
            let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
                guard let modal = app.modalWindow else { return }
                timer.invalidate()
                sawDialog = true
                func button(in view: NSView) -> NSButton? {
                    if let button = view as? NSButton, button.title == (confirm ? "Verwijder uit favorieten" : "Annuleer") { return button }
                    return view.subviews.lazy.compactMap(button).first
                }
                guard let action = modal.contentView.flatMap(button) else { fatalError("Missing confirmation button") }
                action.performClick(nil)
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            delegate.toggleFavorite(login)
            timer.invalidate()
            waitForSave()
            let saved = try store.read()
            precondition(sawDialog && model.favorites.contains(login) == !confirm && (saved[login] != nil) == !confirm)
            if confirm { precondition(model.status == "“Voorbeeld” is uit je favorieten verwijderd.") }
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.1))
        passwords.accessAllowed = false
        delegate.toggleFavorite(login)
        precondition(model.status == SearchModel.accessibilityMessage)
        otherWindow.makeKeyAndOrderFront(nil)
        // The fixture uses two windows in one app. Opening System Settings also deactivates the app.
        delegate.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        precondition(!panel.isKeyWindow && !panel.isVisible, "A denied favorite action kept the panel open (key: \(panel.isKeyWindow), visible: \(panel.isVisible), other key: \(otherWindow.isKeyWindow))")
    }
}
