/* swiftc Sources/QuickPass/App/SearchModel.swift Sources/QuickPass/Passwords/{FavoritePasswordStore,Login,OnePasswordCLI,OnePasswordDesktop,PasswordGenerator,PasswordsApp}.swift Sources/QuickPass/Settings/{Preferences,Shortcut}.swift Sources/QuickPass/System/Keyboard.swift Tests/FavoriteSyncTests.swift -o /tmp/snelwachtwoord-sync-tests && /tmp/snelwachtwoord-sync-tests */
import AppKit
import Security

/// A Passwords window with a filtered All list. Only the fixture's AX rows can be selected.
private final class FilteredAppleWindow: PasswordsApp {
    let target = Login(title: "Example", username: "test@example.com", index: 42, hasCode: false, applePreview: true)
    private var attributes: [AXUIElement: [String: Any]] = [:]
    private let window = AXUIElementCreateApplication(101)
    private let list = AXUIElementCreateApplication(102)
    private let row = AXUIElementCreateApplication(103)

    private let precedingWindow: AXUIElement?
    private var distantRow: AXUIElement?
    private(set) var readDistantRow = false

    init(sidebar: Bool, duplicate: Bool = false, detailUsername: String? = nil, secondWindow: Bool = false, unfiltered: Bool = false) {
        precedingWindow = secondWindow ? AXUIElementCreateApplication(104) : nil
        super.init()
        func node(_ role: String, _ extra: [String: Any] = [:]) -> AXUIElement {
            let element = AXUIElementCreateApplication(pid_t(200 + attributes.count))
            attributes[element] = extra
            attributes[element]?[kAXRoleAttribute] = role
            return element
        }
        let title = node(kAXStaticTextRole, [kAXValueAttribute: target.title])
        let user = node(kAXStaticTextRole, [kAXValueAttribute: target.username])
        attributes[row] = [kAXChildrenAttribute: [title, user]]
        var rows = duplicate ? [row, node(kAXRowRole, [kAXChildrenAttribute: [title, user]])] : [row]
        if unfiltered {
            for name in ["Other account", "Unrelated account"] {
                let label = node(kAXStaticTextRole, [kAXValueAttribute: name])
                rows.append(node(kAXRowRole, [kAXChildrenAttribute: [label]]))
            }
            distantRow = rows.last
        }
        attributes[list] = [kAXRoleAttribute: kAXOutlineRole, kAXRowsAttribute: rows, kAXSelectedRowsAttribute: [] as [AXUIElement]]
        let search = node(kAXTextFieldRole, [kAXSubroleAttribute: kAXSearchFieldSubrole, kAXValueAttribute: unfiltered ? "" : "Exam"])
        let detailTitle = node(kAXTextFieldRole, [kAXIdentifierAttribute: "TitleField", kAXValueAttribute: target.title])
        let detailUser = node(kAXTextFieldRole, [kAXIdentifierAttribute: "UserNameField", kAXValueAttribute: detailUsername ?? target.username])
        var children = [list, search, detailTitle, detailUser]
        if sidebar {
            let button = node(kAXButtonRole, [kAXIdentifierAttribute: "AllTile"])
            let tile = node(kAXRowRole, [kAXChildrenAttribute: [button], kAXSelectedAttribute: true])
            children.insert(node(kAXOutlineRole, [kAXChildrenAttribute: [tile]]), at: 0)
        }
        let bundle = Bundle(path: "/System/Library/PrivateFrameworks/PasswordManagerUI.framework")
        let all = bundle?.localizedString(forKey: "All (source navigation title)", value: "All", table: nil) ?? "All"
        let format = bundle?.localizedString(forKey: "Searching “%@”", value: "Searching “%@”", table: nil) ?? "Searching “%@”"
        attributes[window] = [kAXTitleAttribute: String(format: format, all), kAXChildrenAttribute: children]
    }

    override var app: NSRunningApplication? { nil }
    override func prepare() {}
    override func windows() -> [AXUIElement] { [precedingWindow, window].compactMap { $0 } }
    override func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        if element == distantRow && attribute == kAXChildrenAttribute { readDistantRow = true }
        return attributes[element]?[attribute].map { $0 as CFTypeRef }
    }
    override func setSelectedRows(_ rows: [AXUIElement], in list: AXUIElement) -> Bool {
        guard list == self.list else { return false }
        attributes[list]?[kAXSelectedRowsAttribute] = rows
        return true
    }
    override func revealPassword(in window: AXUIElement, selectedList: AXUIElement?, whileAllowed: () -> Bool) -> String? {
        guard window == self.window, whileAllowed(), attributes[list]?[kAXSelectedRowsAttribute] as? [AXUIElement] == [row]
        else { return nil }
        return "fixture-filtered-password"
    }
}

private final class TestPasswords: PasswordsApp {
    static let favorite = Login(title: "Fictional example", username: "test@example.com", index: 1, hasCode: false)
    static let other = Login(title: "Another example", username: "other@example.com", index: 0, hasCode: false)
    private let lock = NSLock()
    private var readCount = 0
    private var requested: [Login] = []
    private var silentRequested: [Login] = []
    private var silentAvailable = false
    private var secret: String? = "fictional-password-one"
    private var listed = [TestPasswords.other, TestPasswords.favorite]
    private var visible: [Login] = []
    private var failedFavorite: Login?
    private var detailsFixture: [Login: [Field: String]] = [:]
    private var accessAllowed = true
    private var quitCount = 0

    var reads: Int { lock.withLock { readCount } }
    var requests: [Login] { lock.withLock { requested } }
    var silentRequests: [Login] { lock.withLock { silentRequested } }

    override var isRunning: Bool { true }
    override var hasAccess: Bool { lock.withLock { accessAllowed } }
    override var canRefreshFavoritesSilently: Bool { lock.withLock { silentAvailable } }
    func setSilentAvailable(_ available: Bool) { lock.withLock { silentAvailable = available } }
    var quits: Int { lock.withLock { quitCount } }
    func setAccess(_ allowed: Bool) { lock.withLock { accessAllowed = allowed } }
    func setLogins(_ logins: [Login]) { lock.withLock { listed = logins } }
    func setVisibleLogins(_ logins: [Login]) { lock.withLock { visible = logins } }
    func setDetails(_ details: [Field: String], for login: Login) { lock.withLock { detailsFixture[login] = details } }
    func failReadingFavorite(_ login: Login) { lock.withLock { failedFavorite = login } }
    override func visibleLogins(matching term: String) -> [Login] {
        lock.withLock { visible.filter { $0.title.contains(term) || $0.username.contains(term) } }
    }
    override func quitIfIdle() { lock.withLock { quitCount += 1 } }
    override func details(for login: Login, copyPassword: Bool) throws -> [Field: String] {
        try lock.withLock {
            readCount += 1
            guard let details = detailsFixture[login] else { throw PasswordsError.locked }
            return details
        }
    }
    override func unlock() -> Bool { false }

    func changePassword(to secret: String?) { lock.withLock { self.secret = secret } }

    override func loadLogins(fillBlanks: Bool) -> [Login]? {
        lock.withLock {
            readCount += 1
            return listed
        }
    }

    override func logins(from start: Int, max: Int, fillBlanks: Bool) -> (logins: [Login], total: Int)? {
        lock.withLock { readCount += 1 }
        return nil
    }

    override func favoritePassword(for login: Login, fromLoadedList: Bool = false) throws -> String? {
        try lock.withLock {
            requested.append(login)
            if login == failedFavorite { throw PasswordsError.notFound }
            guard let secret else { throw PasswordsError.copyFailed }
            return secret
        }
    }

    override func favoritePasswordSilently(for login: Login) -> String? {
        lock.withLock {
            silentRequested.append(login)
            return silentAvailable ? secret : nil
        }
    }
}

private final class TestOnePassword {
    static let secondID = "jq7v6d4n23mxpga5f2r3sw6czt"
    private let lock = NSLock()
    private var readRequests: [String] = []
    private var failure: Error?
    private var firstPassword = "fictional-onepassword\n"

    var requests: [String] { lock.withLock { readRequests } }

    func changeFirstPassword(to password: String, failingSecondWith error: Error?) {
        lock.withLock {
            firstPassword = password
            failure = error
        }
    }

    func run(_ arguments: [String]) throws -> Data {
        switch arguments {
        case ["account", "list", "--format=json"]:
            return Data(#"[{"user_uuid":"account","url":"test.1password.com"}]"#.utf8)
        case ["item", "list", "--categories=Login", "--account=account", "--format=json"]:
            return Data("""
                [{"id":"first","title":"Fictional example","vault":{"id":"vault","name":"Fixture"},"category":"LOGIN",
                 "urls":[{"href":"https://secondary.example"},{"href":"https://accounts.fixture.example/login?token=fictional-private","primary":true}]},
                 {"id":"\(Self.secondID)","title":"Fictional example","vault":{"id":"vault","name":"Fixture"},"category":"LOGIN",
                 "urls":[{"href":"another.fixture.example"}]},
                 {"id":"unpinned","title":"Unpinned example","vault":{"id":"vault","name":"Fixture"},"category":"LOGIN"}]
                """.utf8)
        default:
            guard arguments.count == 8, ["first", Self.secondID].contains(arguments[2]),
                  arguments == ["item", "get", arguments[2], "--vault=vault", "--account=account",
                                "--fields=username,password", "--reveal", "--format=json"] else {
                throw TestFailure(message: "Unexpected CLI call")
            }
            return try lock.withLock {
                let id = arguments[2]
                readRequests.append(id)
                if id == Self.secondID, let failure { throw failure }
                let fields = [
                    ["id": "username", "type": "STRING", "value": "test@example.com"],
                    ["id": "password", "type": "CONCEALED", "value": id == "first" ? firstPassword : "fictional-second"],
                ]
                return id == "first" ? try JSONEncoder().encode(fields) : try JSONEncoder().encode(["fields": fields])
            }
        }
    }
}

@main
struct FavoriteSyncTests {
    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--terminal-fixture") {
            try testTransport()
            return
        }
        for sidebar in [true, false] {
            let filtered = FilteredAppleWindow(sidebar: sidebar)
            try require(try filtered.favoritePassword(for: filtered.target) == "fixture-filtered-password",
                        "A unique login in the filtered All window could not be starred")
            let ambiguous = FilteredAppleWindow(sidebar: sidebar, duplicate: true)
            do {
                _ = try ambiguous.favoritePassword(for: ambiguous.target)
                throw TestFailure(message: "Identical filtered rows could be starred")
            } catch PasswordsError.ambiguousFavorite {}
        }
        let second = FilteredAppleWindow(sidebar: false, secondWindow: true)
        try require(try second.favoritePassword(for: second.target) == "fixture-filtered-password",
                    "Could not favorite the login selected in the second window")
        let full = FilteredAppleWindow(sidebar: true, unfiltered: true)
        var indexed = full.target
        indexed.index = 0
        indexed.applePreview = false
        try require(try full.favoritePassword(for: indexed, fromLoadedList: true) == "fixture-filtered-password" && !full.readDistantRow,
                    "A known favorite in the full list read unrelated rows")
        let changedDetail = FilteredAppleWindow(sidebar: true, detailUsername: "unrelated", unfiltered: true)
        do {
            _ = try changedDetail.favoritePassword(for: indexed, fromLoadedList: true)
            throw TestFailure(message: "An indexed lookup accepted the wrong detail pane")
        } catch PasswordsError.notFound {}
        let stale = FilteredAppleWindow(sidebar: false, detailUsername: "someone-else@example.com")
        do {
            _ = try stale.favoritePassword(for: stale.target)
            throw TestFailure(message: "A stale detail pane supplied a favorite password")
        } catch PasswordsError.notFound {}
        if CommandLine.arguments.contains("--filtered-apple-window") { return }
        let passwords = TestPasswords()
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        try require(pasteboard.setString("pasteboard-probe", forType: .string)
                    && pasteboard.string(forType: .string) == "pasteboard-probe", "The isolated test pasteboard is unavailable")
        let model = SearchModel(preferences: .shared, passwords: passwords, persists: false, pasteboard: pasteboard)
        let favorite = TestPasswords.favorite
        model.willOpen(showFavorites: true)
        model.didClose()
        try await Task.sleep(for: .milliseconds(300))
        try require(passwords.reads == 0, "Browsing favorites contacted Apple Passwords")

        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        try require(model.logins.count == 2 && passwords.requests.isEmpty, "Initial sync fetched unpinned passwords")
        passwords.setAccess(false)
        model.toggleFavorite(favorite)
        try require(model.favorites.isEmpty, "A star appeared before an Apple password was saved")
        let missingBeforeSync = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(!missingBeforeSync && passwords.requests.isEmpty, "Pinning or copying without source access read a password")

        passwords.setAccess(true)
        await withCheckedContinuation { continuation in model.toggleFavorite(favorite) { continuation.resume() } }
        try require(passwords.requests == [favorite] && model.favorites == [favorite], "Starring did not store just the selected Apple login")
        let copied = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(copied && pasteboard.string(forType: .string) == "fictional-password-one", "Wrong favorite password on clipboard")
        try require(passwords.requests == [favorite] && passwords.reads == 1, "Copy contacted Apple Passwords")
        let usernameCopied = await withCheckedContinuation { continuation in
            model.copy(.username, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(usernameCopied && pasteboard.string(forType: .string) == "test@example.com", "Wrong username on clipboard")

        passwords.changePassword(to: nil)
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        let copiedAfterFailure = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(copiedAfterFailure && pasteboard.string(forType: .string) == "fictional-password-one", "Failed sync overwrote the old snapshot")

        passwords.changePassword(to: "fictional-password-two")
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        let copiedAfterSync = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(copiedAfterSync && pasteboard.string(forType: .string) == "fictional-password-two", "Resync did not replace the old password")

        model.toggleFavorite(favorite)
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        passwords.setAccess(false)
        model.toggleFavorite(favorite)
        let copiedAfterRepin = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(!copiedAfterRepin, "Removing a favorite left a password behind")

        passwords.setAccess(true)
        await withCheckedContinuation { continuation in model.toggleFavorite(favorite) { continuation.resume() } }
        let erased = await withCheckedContinuation { continuation in
            model.eraseFavoritePasswords { continuation.resume(returning: $0) }
        }
        let copiedAfterErasing = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(erased && !copiedAfterErasing && model.favorites == [favorite], "Erasing local copies changed favorites or kept a password")
        model.lock()
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        try require(passwords.quits == 0, "Passive locking contacted Apple Passwords")
        model.lock(includingApplePasswords: true)
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        try require(passwords.quits == 1, "Explicit locking did not close idle Apple Passwords")

        let readsBeforeRevocation = passwords.reads
        passwords.setAccess(false)
        model.willOpen(showFavorites: false)
        model.query = "Fictional example"
        let copiedWithoutAccess = await withCheckedContinuation { continuation in
            model.copy(.password) { continuation.resume(returning: $0) }
        }
        try require(!copiedWithoutAccess && passwords.reads == readsBeforeRevocation,
                    "Live copy contacted Apple Passwords after Accessibility access was revoked")

        passwords.setAccess(true)
        var duplicate = favorite
        duplicate.copy = 1
        passwords.setLogins([favorite, duplicate])
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        model.willOpen(showFavorites: true)
        try require(model.results == [favorite], "An ambiguous Apple pin disappeared")
        let copiedDuplicate = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(!copiedDuplicate && model.status == PasswordsError.ambiguousFavorite.localizedDescription,
                    "An ambiguous Apple pin could still copy a password")

        passwords.setLogins([])
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        let copiedAfterEmptySync = await withCheckedContinuation { continuation in
            model.copy(.password, for: favorite) { continuation.resume(returning: $0) }
        }
        try require(!copiedAfterEmptySync && model.logins.isEmpty, "An empty source kept the previous snapshot")
        model.willOpen(showFavorites: true)
        try require(model.results == [favorite], "The Apple list refresh hid a saved pin from the favorites menu")
        try await testAppleSearchRefresh(pasteboard: pasteboard)
        try await testAppleFavoriteStorage(pasteboard: pasteboard)
        try await testDesktopSync(pasteboard: pasteboard)
        try await testMissingDesktopFavorite(pasteboard: pasteboard)
        try await testOnePassword(pasteboard: pasteboard)
        print("Favorite sync, clipboard and erasure checks passed.")
    }

    @MainActor private static func testAppleFavoriteStorage(pasteboard: NSPasteboard) async throws {
        let passwords = TestPasswords()
        let store = FavoritePasswordStore(inMemory: true)
        let model = SearchModel(preferences: .shared, passwords: passwords, persists: false, favoriteStore: store, pasteboard: pasteboard)
        let old = TestPasswords.other
        let added = TestPasswords.favorite
        await withCheckedContinuation { continuation in model.toggleFavorite(old) { continuation.resume() } }
        await withCheckedContinuation { continuation in model.toggleFavorite(added) { continuation.resume() } }
        try store.replace(with: [old: "fixture-previous-copy"])
        passwords.failReadingFavorite(old)
        passwords.setAccess(true)
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        let snapshot = try store.read()
        try require(snapshot[old] == "fixture-previous-copy" && snapshot[added] == "fictional-password-one",
                    "One unreadable Apple favorite prevented the other local copy from being stored")
        let copied = await withCheckedContinuation { continuation in
            model.copy(.password, for: added) { continuation.resume(returning: $0) }
        }
        try require(copied && pasteboard.string(forType: .string) == "fictional-password-one" && passwords.requests.count == 4,
                    "The newly stored Apple favorite could not be copied locally")

        let direct = TestPasswords()
        let directStore = FavoritePasswordStore(inMemory: true)
        let directModel = SearchModel(preferences: .shared, passwords: direct, persists: false, favoriteStore: directStore, pasteboard: pasteboard)
        await withCheckedContinuation { continuation in directModel.toggleFavorite(added) { continuation.resume() } }
        try require(try direct.reads == 0 && direct.requests == [added] && directStore.read()[added] == "fictional-password-one",
                    "Starring a visible Apple login did not save only that login directly")
        let providerLogin = Login(title: "Other provider", username: "other@example.test", index: 0, hasCode: false,
                                  onePassword: .init(account: "fixture", vault: "fixture", item: "other"))
        try directStore.update([providerLogin: "fixture-other-provider"])
        var unlocks = 0
        directModel.onUnlock = { unlocks += 1 }
        direct.changePassword(to: "fixture-apple-changed")
        direct.setSilentAvailable(true)
        directModel.willOpen(showFavorites: true)
        let copiedChanged = await withCheckedContinuation { continuation in
            directModel.copy(.password, for: added) { continuation.resume(returning: $0) }
        }
        try require(copiedChanged && pasteboard.string(forType: .string) == "fixture-apple-changed",
                    "Opening favorites left the old Apple password in the local copy")
        try require(try direct.silentRequests == [added] && direct.requests == [added] && unlocks == 0
                    && directStore.read()[providerLogin] == "fixture-other-provider",
                    "Silent refresh prompted, called the interactive read, or modified another provider")

        direct.setSilentAvailable(false)
        direct.changePassword(to: "fixture-apple-unavailable")
        directModel.refreshAppleFavoritesSilently()
        let copiedWhileUnavailable = await withCheckedContinuation { continuation in
            directModel.copy(.password, for: added) { continuation.resume(returning: $0) }
        }
        try require(copiedWhileUnavailable && pasteboard.string(forType: .string) == "fixture-apple-changed"
                    && direct.silentRequests == [added], "Unavailable Passwords did not leave the local copy alone")

        direct.setSilentAvailable(true)
        direct.changePassword(to: nil)
        directModel.refreshAppleFavoritesSilently()
        let copiedAfterReadFailure = await withCheckedContinuation { continuation in
            directModel.copy(.password, for: added) { continuation.resume(returning: $0) }
        }
        try require(copiedAfterReadFailure && pasteboard.string(forType: .string) == "fixture-apple-changed"
                    && direct.silentRequests == [added, added], "A failed silent read erased the previous Apple password")

        let erased = await withCheckedContinuation { continuation in
            directModel.eraseFavoritePasswords { continuation.resume(returning: $0) }
        }
        direct.changePassword(to: "fixture-apple-after-erasure")
        directModel.refreshAppleFavoritesSilently()
        let copiedAfterErasure = await withCheckedContinuation { continuation in
            directModel.copy(.password, for: added) { continuation.resume(returning: $0) }
        }
        try require(erased && !copiedAfterErasure && direct.silentRequests == [added, added],
                    "Background refresh fetched an Apple password after erasure")
    }

    @MainActor private static func testAppleSearchRefresh(pasteboard: NSPasteboard) async throws {
        let passwords = TestPasswords()
        let model = SearchModel(preferences: .shared, passwords: passwords, persists: false, pasteboard: pasteboard)
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        let newLogin = Login(title: "New mailbox", username: "recent@example.test", index: 0, hasCode: false)
        passwords.setVisibleLogins([newLogin])
        model.willOpen(showFavorites: true)
        model.query = newLogin.username
        for _ in 0..<30 where model.results.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try require(model.results == [newLogin], "Searching missed a new login in the open Apple Passwords list")
        try require(model.logins.contains(TestPasswords.other) && passwords.requests.isEmpty,
                    "Reading a filtered Apple list removed cached items or read favorite passwords")
        passwords.setDetails([.code: "654321"], for: newLogin)
        await withCheckedContinuation { continuation in model.openDetail { continuation.resume() } }
        try require(model.fields(for: newLogin).contains(.code) && model.value(.code, for: newLogin) == "654321",
                    "The quick Apple search hid the verification code on a new login")
        let copied = await withCheckedContinuation { continuation in
            model.copy(.code) { continuation.resume(returning: $0) }
        }
        try require(copied && pasteboard.string(forType: .string) == "654321", "The verification code shortcut could not copy the code")
        await withCheckedContinuation { continuation in model.toggleFavorite(TestPasswords.other) { continuation.resume() } }
        let offscreen = Login(title: "Offscreen mailbox", username: "offscreen@example.test", index: 3, hasCode: false)
        passwords.setLogins([TestPasswords.other, newLogin, offscreen])
        model.query = offscreen.username
        await withCheckedContinuation { continuation in model.synchronizeFavorites(searchOnly: true) { continuation.resume() } }
        try require(model.results == [offscreen] && model.favorites == [TestPasswords.other] && passwords.requests == [TestPasswords.other],
                    "Refreshing Apple search did not find the login or attempted to re-sync a favorite")
    }

    @MainActor private static func testDesktopSync(pasteboard: NSPasteboard) async throws {
        let cli = TestOnePassword()
        let store = FavoritePasswordStore(inMemory: true)
        var reads = 0
        let desktop = OnePasswordDesktop(exchange: { request in
            guard request.account == "Fixture account" else { throw TestFailure(message: "Wrong desktop account") }
            if request.operation == "list" {
                return Data(#"[{"id":"first","title":"Fixture login","vault":{"id":"vault","name":"Fixture"},"category":"LOGIN"},{"id":"unsynced","title":"Unsynced login","vault":{"id":"vault","name":"Fixture"},"category":"LOGIN"}]"#.utf8)
            }
            reads += 1
            if request.item == "unsynced" { throw OnePasswordError.desktopAccess }
            guard request.operation == "get", request.vault == "vault", request.item == "first" else {
                throw TestFailure(message: "Desktop tried to read an unrelated item")
            }
            if reads == 3 { throw OnePasswordError.desktopAccess }
            let password = reads == 1 ? "fictional-desktop-password" : "fictional-desktop-replacement"
            return Data("{\"username\":\"desktop@example.test\",\"password\":\"\(password)\"}".utf8)
        })
        let model = SearchModel(preferences: .shared, passwords: TestPasswords(),
                                onePassword: OnePasswordCLI(run: cli.run), onePasswordDesktop: desktop,
                                persists: false, favoriteStore: store, pasteboard: pasteboard)
        await withCheckedContinuation { continuation in model.loadOnePasswordLogins { continuation.resume() } }
        guard let pinned = model.logins.first(where: { $0.onePassword?.item == "first" }) else {
            throw TestFailure(message: "Could not set up a legacy pin")
        }
        await withCheckedContinuation { continuation in model.saveOnePasswordFavorite(pinned) { continuation.resume() } }
        model.setFavoriteName("My local title", for: pinned)
        await withCheckedContinuation { continuation in
            model.connectOnePassword(account: "Fixture account") { continuation.resume() }
        }
        let snapshot = try store.read()
        try require(model.onePasswordAccount == "Fixture account" && snapshot[pinned] == "fictional-desktop-password"
                    && model.favorites.first?.username == "desktop@example.test" && model.favoriteName(for: pinned) == "My local title"
                    && cli.requests == ["first"], "Finder desktop sync did not update the existing CLI pin in place")
        guard let linked = model.favorites.first else { throw TestFailure(message: "Linked pin disappeared") }
        let rawCopy = await withCheckedContinuation { continuation in
            model.copy(.password, for: linked) { continuation.resume(returning: $0) }
        }
        try require(rawCopy && reads == 1 && pasteboard.string(forType: .string) == "fictional-desktop-password",
                    "Copying a favorite contacted 1Password instead of using the local password")
        let usernameCopy = await withCheckedContinuation { continuation in
            model.copy(.username, for: linked) { continuation.resume(returning: $0) }
        }
        try require(usernameCopy && reads == 1 && pasteboard.string(forType: .string) == "desktop@example.test",
                    "Copying a favorite did not use the local username")
        await withCheckedContinuation { continuation in model.synchronizeOnePasswordFavorites { continuation.resume() } }
        try require(try reads == 2 && store.read()[pinned] == "fictional-desktop-replacement", "Explicit sync did not update the local copy")
        await withCheckedContinuation { continuation in model.synchronizeOnePasswordFavorites { continuation.resume() } }
        try require(model.status == OnePasswordError.desktopAccess.localizedDescription, "Explicit sync did not report denied access")
        let copyAfterDenial = await withCheckedContinuation { continuation in
            model.copy(.password, for: linked) { continuation.resume(returning: $0) }
        }
        try require(try copyAfterDenial && reads == 3 && pasteboard.string(forType: .string) == "fictional-desktop-replacement"
                    && store.read()[pinned] == "fictional-desktop-replacement", "Denied desktop access lost the local copy")
        guard let unsynced = model.logins.first(where: { $0.onePassword?.item == "unsynced" }) else {
            throw TestFailure(message: "Fixture login was not loaded")
        }
        await withCheckedContinuation { continuation in model.saveOnePasswordFavorite(unsynced) { continuation.resume() } }
        try require(!model.favorites.contains(unsynced) && reads == 4, "Denied 1Password access created a favorite without a local copy")
        for field: Field in [.password, .username] {
            let copied = await withCheckedContinuation { continuation in
                model.copy(field, for: unsynced) { continuation.resume(returning: $0) }
            }
            try require(!copied && reads == 4 && pasteboard.string(forType: .string) == "fictional-desktop-replacement",
                        "A missing local field contacted 1Password or overwrote the clipboard")
        }

        let duplicateRepair = Login(title: "Fixture login", username: "desktop@example.test", index: 0, hasCode: false)
        await withCheckedContinuation { continuation in model.toggleFavorite(duplicateRepair) { continuation.resume() } }
        var showedDuplicate = false
        model.onePasswordReplacements(for: duplicateRepair) { _ in showedDuplicate = true }
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        guard var duplicate = try desktop.loadLogins(account: "Fixture account").first(where: { $0.title == duplicateRepair.title }) else {
            throw TestFailure(message: "Could not set up the duplicate repair")
        }
        duplicate.onePasswordDesktopAccount = "Fixture account"
        await withCheckedContinuation { continuation in model.replaceAppleFavorite(duplicateRepair, with: duplicate) { continuation.resume() } }
        try require(!showedDuplicate && model.favorites == [pinned, duplicateRepair] && reads == 4,
                    "Repair offered or accepted a second copy of a migrated 1Password favorite")

        let orphan = Login(title: "Fixture Gmail", username: "restore@example.test", index: 0, hasCode: false)
        let missingApple = TestPasswords()
        let repairStore = FavoritePasswordStore(inMemory: true)
        var repairReads = 0
        let repairDesktop = OnePasswordDesktop(exchange: { request in
            if request.operation == "list" {
                return Data(#"[{"id":"gmail","title":"Fixture Gmail (restore@example.test)","vault":{"id":"vault","name":"Fixture"},"category":"LOGIN"},{"id":"unrelated","title":"Other login","vault":{"id":"vault","name":"Fixture"},"category":"LOGIN"}]"#.utf8)
            }
            guard request.operation == "get", request.item == "gmail", request.vault == "vault" else {
                throw TestFailure(message: "Repair read an unrelated login")
            }
            repairReads += 1
            let username = repairReads == 1 ? "wrong@example.test" : "restore@example.test"
            return Data("{\"username\":\"\(username)\",\"password\":\"fixture-recovered\"}".utf8)
        })
        let repairModel = SearchModel(preferences: .shared, passwords: missingApple, onePasswordDesktop: repairDesktop,
                                      persists: false, favoriteStore: repairStore, pasteboard: pasteboard)
        await withCheckedContinuation { continuation in repairModel.toggleFavorite(orphan) { continuation.resume() } }
        try repairStore.replace(with: [TestPasswords.other: "fixture-other-source"])
        repairModel.setFavoriteName("My Gmail", for: orphan)
        await withCheckedContinuation { continuation in repairModel.connectOnePassword(account: "Fixture account") { continuation.resume() } }
        let orphanCopied = await withCheckedContinuation { continuation in
            repairModel.copy(.password, for: orphan) { continuation.resume(returning: $0) }
        }
        try require(!orphanCopied && repairReads == 0 && repairModel.canRepairAppleFavorite(orphan)
                    && repairModel.status?.contains("ontbreekt in de Apple-lijst") == true,
                    "A missing Apple favorite kept sending the user back to Apple sync")
        repairModel.didClose()
        repairModel.willOpen(showFavorites: true)
        try require(repairModel.status == nil && repairModel.canRepairAppleFavorite(orphan),
                    "Reopening favorites hid the repair action")
        let choices = await withCheckedContinuation { continuation in
            repairModel.onePasswordReplacements(for: orphan) { continuation.resume(returning: $0) }
        }
        try require(choices.count == 1 && repairReads == 0, "Looking for replacements read credentials or found unrelated items")
        guard let gmail = choices.first else { throw TestFailure(message: "Repair did not find the matching 1Password login") }
        await withCheckedContinuation { continuation in repairModel.replaceAppleFavorite(orphan, with: gmail) { continuation.resume() } }
        try require(try repairModel.favorites == [orphan] && repairStore.read()[gmail] == nil,
                    "A mismatched username replaced the favorite")
        await withCheckedContinuation { continuation in repairModel.replaceAppleFavorite(orphan, with: gmail) { continuation.resume() } }
        try require(try repairModel.favorites == [gmail] && repairModel.favoriteName(for: gmail) == "My Gmail"
                    && repairStore.read() == [gmail: "fixture-recovered", TestPasswords.other: "fixture-other-source"],
                    "Confirmed repair did not preserve the name or the other local password")
        let recovered = await withCheckedContinuation { continuation in
            repairModel.copy(.password, for: gmail) { continuation.resume(returning: $0) }
        }
        try require(recovered && repairReads == 2 && pasteboard.string(forType: .string) == "fixture-recovered",
                    "A repaired favorite did not copy locally")
    }

    @MainActor private static func testMissingDesktopFavorite(pasteboard: NSPasteboard) async throws {
        let store = FavoritePasswordStore(inMemory: true)
        var removed = false
        var password = "fixture-before-removal"
        var requests: [String] = []
        let desktop = OnePasswordDesktop(exchange: { request in
            if request.operation == "list" {
                return try JSONSerialization.data(withJSONObject: (removed ? ["present"] : ["present", "removed"]).map {
                    ["id": $0, "title": $0, "vault": ["id": "vault", "name": "Fixture"], "category": "LOGIN"]
                })
            }
            guard let item = request.item else { throw TestFailure(message: "Missing fixture item") }
            requests.append(item)
            if item == "removed", removed { throw OnePasswordError.desktopAccess }
            return Data("{\"username\":\"fixture@example.test\",\"password\":\"\(item == "present" ? password : "fixture-removed")\"}".utf8)
        })
        let model = SearchModel(preferences: .shared, passwords: TestPasswords(), onePasswordDesktop: desktop,
                                persists: false, favoriteStore: store, pasteboard: pasteboard)
        await withCheckedContinuation { continuation in model.connectOnePassword(account: "Fixture account") { continuation.resume() } }
        guard let present = model.logins.first(where: { $0.title == "present" }),
              let missing = model.logins.first(where: { $0.title == "removed" }) else {
            throw TestFailure(message: "Fixture list was incomplete")
        }
        for login in [present, missing] {
            await withCheckedContinuation { continuation in model.saveOnePasswordFavorite(login) { continuation.resume() } }
        }
        removed = true
        password = "fixture-after-removal"
        await withCheckedContinuation { continuation in model.loadOnePasswordLogins { continuation.resume() } }
        try require(try requests == ["present", "removed", "present"] && store.read()[present] == password
                    && store.read()[missing] == "fixture-removed" && model.favorites == [present, missing],
                    "A missing 1Password item blocked the update of an existing favorite")
        password = "fixture-after-manual-sync"
        await withCheckedContinuation { continuation in model.synchronizeOnePasswordFavorites { continuation.resume() } }
        try require(try requests == ["present", "removed", "present", "present"] && store.read()[present] == password,
                    "Manual 1Password synchronization tried to read the missing item")
    }

    @MainActor private static func testOnePassword(pasteboard: NSPasteboard) async throws {
        let apple = TestPasswords()
        let onePassword = TestOnePassword()
        var testKeychain: SecKeychain?
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--keychain" {
            let path = CommandLine.arguments[2]
            try require(!FileManager.default.fileExists(atPath: path), "The isolated test Keychain must be new")
            let password = "fictional-keychain-password"
            let status = SecKeychainCreate(path, UInt32(password.utf8.count), password, false, nil, &testKeychain)
            try require(status == errSecSuccess && testKeychain != nil, "Could not create isolated test Keychain (\(status))")
            if let testKeychain { try removeFromSearchList(testKeychain) }
        }
        let store = FavoritePasswordStore(inMemory: testKeychain == nil, keychain: testKeychain)
        let model = SearchModel(preferences: .shared, passwords: apple, onePassword: OnePasswordCLI(run: onePassword.run),
                                persists: false, favoriteStore: store, pasteboard: pasteboard)
        model.willOpen(showFavorites: true)
        apple.setAccess(false)
        await withCheckedContinuation { continuation in model.loadOnePasswordLogins { continuation.resume() } }
        try require(model.logins.count == 3 && onePassword.requests.isEmpty && apple.reads == 0, "Discovery read unpinned secrets")
        guard let first = model.logins.first(where: { $0.onePassword?.item == "first" }),
              let second = model.logins.first(where: { $0.onePassword?.item == TestOnePassword.secondID }) else {
            throw TestFailure(message: "Fixture logins were not loaded")
        }
        model.query = "accounts.fixture.example"
        try require(model.results == [first], "Search by website did not distinguish the same-title Login items")
        try require(first.onePasswordLabel?.contains("accounts.fixture.example") == true
                    && second.onePasswordLabel?.contains("another.fixture.example") == true, "Result labels omit the website")
        let metadata = try JSONEncoder().encode(model.logins)
        try require(!String(decoding: metadata, as: UTF8.self).contains("fictional-private"), "Saved metadata contains a URL query")
        model.query = TestOnePassword.secondID
        try require(model.results == [second], "Search by full UUID did not find the exact item")
        try require(second.onePasswordLabel?.hasSuffix("r3sw6czt") == true, "The visible item code no longer matches the UUID suffix")
        model.query = "R3SW6CZT"
        try require(model.results == [second], "Search by the visible UUID suffix did not find the exact item")
        model.query = " \(TestOnePassword.secondID.uppercased())\n"
        try require(model.results == [second], "Search could not handle whitespace around a copied UUID")
        model.query = ""
        apple.setAccess(true)
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        let appleLogin = TestPasswords.favorite
        model.toggleFavorite(appleLogin)
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        await withCheckedContinuation { continuation in model.saveOnePasswordFavorite(first) { continuation.resume() } }
        model.setFavoriteName(" Work login ", for: first)
        model.setFavoriteName("Apple login", for: appleLogin)
        model.setFavoriteName("Unpinned login", for: second)
        try require(try store.read()[first] == "fictional-onepassword\n" && onePassword.requests == ["first"],
                    "Adding a 1Password favorite did not store only the chosen login")
        apple.setAccess(false)
        await withCheckedContinuation { continuation in model.loadOnePasswordLogins { continuation.resume() } }
        try require(model.favoriteName(for: first) == "Work login" && model.favoriteName(for: appleLogin) == "Apple login"
                    && model.favoriteName(for: second) == nil, "Refreshing favorites changed a local name or named an unpinned item")

        try require(onePassword.requests == ["first", "first"] && apple.requests == [appleLogin], "Sync crossed sources or requested unpinned secrets")
        try require(model.results.count == 2, "Favorite menu lost the Apple login or the matching 1Password login")
        try require(first.onePasswordLocation != second.onePasswordLocation, "Identical 1Password item titles lack distinct labels")
        guard let synced = model.results.first(where: { $0 == first }) else {
            throw TestFailure(message: "Synced 1Password login disappeared")
        }
        let copied = await withCheckedContinuation { continuation in model.copy(.password, for: synced) { continuation.resume(returning: $0) } }
        try require(copied && pasteboard.string(forType: .string) == "fictional-onepassword\n", "Password copy changed the 1Password value")
        let usernameCopied = await withCheckedContinuation { continuation in model.copy(.username, for: synced) { continuation.resume(returning: $0) } }
        try require(usernameCopied && pasteboard.string(forType: .string) == "test@example.com", "1Password username was not copied locally")
        try require(onePassword.requests == ["first", "first"] && apple.requests == [appleLogin], "Copy called a password source")
        try require(try store.read()[appleLogin] == "fictional-password-one", "1Password sync removed the Apple password")

        apple.changePassword(to: "fixture-apple-silent-replacement")
        apple.setSilentAvailable(true)
        model.refreshAppleFavoritesSilently()
        let copiedAfterSilentRefresh = await withCheckedContinuation { continuation in
            model.copy(.password, for: appleLogin) { continuation.resume(returning: $0) }
        }
        try require(try copiedAfterSilentRefresh && pasteboard.string(forType: .string) == "fixture-apple-silent-replacement"
                    && store.read()[first] == "fictional-onepassword\n" && onePassword.requests == ["first", "first"],
                    "Background refresh did not preserve the other provider while updating the local Apple password")
        apple.setSilentAvailable(false)

        apple.setAccess(true)
        apple.changePassword(to: "fixture-apple-replacement")
        await withCheckedContinuation { continuation in model.synchronizeFavorites { continuation.resume() } }
        try require(try store.read()[first] == "fictional-onepassword\n", "Apple sync removed the 1Password password")
        await withCheckedContinuation { continuation in model.saveOnePasswordFavorite(second) { continuation.resume() } }
        var olderSnapshot = try store.read()
        olderSnapshot.removeValue(forKey: second)
        try store.replace(with: olderSnapshot)
        for error: Error in [CancellationError(), OnePasswordError.requestFailed] {
            onePassword.changeFirstPassword(to: "fixture-not-committed", failingSecondWith: error)
            await withCheckedContinuation { continuation in model.synchronizeOnePasswordFavorites { continuation.resume() } }
            let snapshot = try store.read()
            try require(snapshot[first] == "fictional-onepassword\n" && snapshot[second] == nil
                        && snapshot[appleLogin] == "fixture-apple-replacement", "A failed or canceled 1Password sync changed the snapshot")
        }

        onePassword.changeFirstPassword(to: "fixture-first-replacement", failingSecondWith: nil)
        await withCheckedContinuation { continuation in model.synchronizeOnePasswordFavorites { continuation.resume() } }
        try require(try store.read()[second] == "fictional-second", "A second 1Password favorite could not be synchronized")
        if let testKeychain { try checkKeychainItems(testKeychain, expected: 1) }
        model.toggleFavorite(first)
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        let remaining = try store.read()
        try require(remaining[first] == nil && remaining[second] == "fictional-second"
                    && remaining[appleLogin] == "fixture-apple-replacement", "Unpinning changed other favorites' copies")
        try require(model.favoriteName(for: first) == nil, "Unpinning left a local name behind")
        model.setFavoriteName("Temporary name", for: second)
        model.setFavoriteName(" \n ", for: second)
        try require(model.favoriteName(for: second) == nil, "A blank name did not restore the original title")

        let erased = await withCheckedContinuation { continuation in model.eraseFavoritePasswords { continuation.resume(returning: $0) } }
        try require(try erased && store.read().isEmpty && model.favorites == [appleLogin, second], "Erase did not keep both pins and clear every copy")
        if let testKeychain { try checkKeychainItems(testKeychain, expected: 0) }
        print("1Password selection, isolation, cancellation and local copy checks passed.")
    }

    private static func removeFromSearchList(_ keychain: SecKeychain) throws {
        var result: CFArray?
        guard SecKeychainCopySearchList(&result) == errSecSuccess, let searchList = result as? [SecKeychain] else {
            throw TestFailure(message: "Could not read the Keychain search list")
        }
        let remaining = searchList.filter { !CFEqual($0, keychain) }
        if remaining.count != searchList.count {
            try require(SecKeychainSetSearchList(remaining as CFArray) == errSecSuccess, "Could not isolate the test Keychain")
        }
    }

    private static func checkKeychainItems(_ keychain: SecKeychain, expected: Int) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecMatchSearchList as String: [keychain],
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if expected == 0 {
            try require(status == errSecItemNotFound, "Erasing did not remove the Keychain item")
        } else {
            try require(status == errSecSuccess && (result as? [[String: Any]])?.count == expected,
                        "Expected one Keychain item for both sources")
        }
    }

    private static func testTransport() throws {
        try require(OnePasswordCLI.hasTerminal, "Run the fixture in a terminal with --1password")
        let command = """
            test -t 0 && test "$OP_BIOMETRIC_UNLOCK_ENABLED" = true &&
            test -z "${OP_SERVICE_ACCOUNT_TOKEN:-}" && test -z "${OP_SESSION_fixture:-}" &&
            test "$1" = --cache=false || exit 12
            printf 'fixture captured through stdout'
            printf 'fixture ignored on stderr' >&2
            """
        let shell = URL(fileURLWithPath: "/bin/sh")
        let output = try OnePasswordCLI.run(executable: shell, arguments: ["-c", command, "fixture"])
        try require(String(decoding: output, as: UTF8.self) == "fixture captured through stdout", "Wrong subprocess output")
        do {
            _ = try OnePasswordCLI.run(executable: shell, arguments: ["-c", "printf fictional-partial-data; exit 1", "fixture"])
            throw TestFailure(message: "A failed CLI command returned partial data")
        } catch OnePasswordError.requestFailed {}
        print("The subprocess kept the terminal, scrubbed its environment and discarded failed output.")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }
}

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
