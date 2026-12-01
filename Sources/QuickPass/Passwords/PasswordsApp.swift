import AppKit
import ApplicationServices
import os

/// Why a step in Passwords failed. Never logs passwords or login details.
/// Watch with: log stream --predicate 'subsystem == "nl.webwerf.snelwachtwoord"'
private let log = Logger(subsystem: "nl.webwerf.snelwachtwoord", category: "Passwords")

enum PasswordsError: LocalizedError {
    case locked, unlockFailed, listUnavailable, notFound, copyFailed, saveFailed, deleteFailed, notSureWhichLogin, ambiguousFavorite

    var errorDescription: String? {
        switch self {
        case .locked: "Wachtwoorden is vergrendeld."
        case .unlockFailed: "Wachtwoorden is niet ontgrendeld."
        case .listUnavailable: "De Apple-lijst kon niet volledig worden gelezen. Open Wachtwoorden, kies All en probeer opnieuw."
        case .notFound: "Deze inloggegevens zijn niet gevonden in Wachtwoorden. Probeer het zo opnieuw."
        case .copyFailed: "Kopiëren uit Wachtwoorden is mislukt. Probeer het opnieuw."
        case .saveFailed: "Wachtwoorden heeft de inloggegevens niet opgeslagen. Probeer het opnieuw."
        case .deleteFailed: "Wachtwoorden heeft de inloggegevens niet verwijderd. Probeer het opnieuw."
        case .notSureWhichLogin: "De selectie kon niet worden bevestigd. Kies ‘Open in Wachtwoorden’ om de juiste inloggegevens te verwijderen."
        case .ambiguousFavorite: "Meerdere inloggegevens hebben dezelfde titel en gebruikersnaam. Geef ze verschillende titels in Wachtwoorden."
        }
    }
}

/// Reads from Apple's Passwords app through the Accessibility API.
///
/// Apple doesn't let other apps read the Passwords store, so QuickPass drives the Passwords app
/// itself, the way a screen reader would: it reads the visible list and detail pane, and uses
/// Passwords' own Copy commands for the password. Passwords stays hidden except for Touch ID.
///
/// Every call blocks while it waits on Passwords, so use one serial background queue.
class PasswordsApp {
    static let bundleID = "com.apple.Passwords"
    static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// Where QuickPass's search bar is on screen, measured from the top-left, while it's open.
    /// Passwords' window is tucked behind it while QuickPass works in Passwords. Called on the main thread.
    var hidingSpot: () -> CGRect? = { nil }

    /// When QuickPass last brought Passwords forward behind the scenes, so that isn't taken for the
    /// user opening it. Main thread only.
    private(set) var activatedAt = Date.distantPast

    /// What the list shows in place of a missing username. Accessibility doesn't mark it as a placeholder.
    private static let noUsernameLabel = appleString("no user name (label)", fallback: "no user name")
    private static let revealPasswordLabel = appleString("Reveal Password", fallback: "Reveal Password")

    /// One of Passwords' own strings in the system language, so matching what Passwords shows
    /// works in any language.
    private static func appleString(_ key: String, fallback: String) -> String {
        guard let bundle = Bundle(path: "/System/Library/PrivateFrameworks/PasswordManagerUI.framework"),
              let language = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: Locale.preferredLanguages).first,
              let path = bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language),
              let strings = NSDictionary(contentsOfFile: path) as? [String: String] else { return fallback }
        return strings[key] ?? fallback
    }

    var app: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first
    }

    // MARK: - Reading

    /// Reads hydrated title and username rows from an open All view without changing its search or selection.
    func visibleLogins(matching term: String) -> [Login] {
        for window in windows() {
            guard let list = allList(in: window),
                  let rows = value(list, kAXRowsAttribute) as? [AXUIElement], !rows.isEmpty else { continue }
            let visible = value(list, kAXVisibleRowsAttribute) as? [AXUIElement] ?? []
            // shortcut: Only inspect rendered rows, use the explicit full refresh for offscreen or unloaded logins.
            let scope = visible.isEmpty ? rows.prefix(100) : visible.prefix(100)
            let matches = scope.compactMap { row -> Login? in
                guard let index = rows.firstIndex(of: row) else { return nil }
                let login = self.login(of: row, at: index)
                guard !login.title.isEmpty, login.title.localizedCaseInsensitiveContains(term)
                        || login.username.localizedCaseInsensitiveContains(term) else { return nil }
                return login
            }
            if !matches.isEmpty { return matches }
        }
        return []
    }

    /// Every login in the "All" list, marked with whether it has a 2FA code. nil while locked.
    /// Filling blank rows brings Passwords forward for a moment, so without fillBlanks a list with
    /// blank rows comes back nil.
    func loadLogins(fillBlanks: Bool = true) -> [Login]? {
        prepare()
        guard list() != nil, clearSearch(), show("AllTile") else { return nil }
        guard let initial = list().flatMap({ value($0, kAXRowsAttribute) as? [AXUIElement] }) else { return nil }
        var visibleRows = initial
        // A zero-row result can be real, but the list also passes through zero while drawing.
        for _ in 0..<20 where visibleRows.isEmpty {
            usleep(50_000)
            guard let current = list().flatMap({ value($0, kAXRowsAttribute) as? [AXUIElement] }) else { return nil }
            visibleRows = current
        }
        if visibleRows.isEmpty {
            guard let sidebar = outlines().first, isTileSelected("AllTile", in: sidebar) else { return nil }
            return []
        }
        var logins = visibleRows.enumerated().map { login(of: $1, at: $0) }
        if logins.contains(where: { $0.title.isEmpty }) {
            guard fillBlanks else { return nil }
            fillBlankRows()
            visibleRows = rows()
            logins = visibleRows.enumerated().map { login(of: $1, at: $0) }
        }
        guard !logins.contains(where: { $0.title.isEmpty }) else { return nil }
        numberCopies(&logins, in: visibleRows)
        guard !logins.isEmpty, let withCodes = loginsWithCodes() else { return nil }
        for i in logins.indices where withCodes.contains(where: { $0.sameName(as: logins[i]) }) { logins[i].hasCode = true }
        return logins
    }

    /// Up to `max` rows of the All list from row `start`, and how many rows the list has. Reading
    /// the whole list takes seconds, so background reloads read it in pieces and other work runs
    /// in between. nil while locked, or when a row is blank and `fillBlanks` is off.
    func logins(from start: Int, max: Int, fillBlanks: Bool) -> (logins: [Login], total: Int)? {
        prepare()
        guard list() != nil, clearSearch(), show("AllTile") else { return nil }
        var rows = rows()
        func piece() -> [Login] {
            var logins = rows.indices.dropFirst(start).prefix(max).map { login(of: rows[$0], at: $0) }
            numberCopies(&logins, in: rows)
            return logins
        }
        var logins = piece()
        // An empty read means the list hadn't drawn yet.
        guard !rows.isEmpty else { return nil }
        if logins.contains(where: { $0.title.isEmpty }) {
            guard fillBlanks else { return nil }
            fillBlankRows()
            rows = self.rows()
            logins = piece()
        }
        return (logins, rows.count)
    }

    /// The logins listed under Codes. nil if Passwords locked while reading, since the reads
    /// then come back empty.
    func loginsWithCodes() -> Set<Login>? {
        guard show("CodesTile") else { return nil }
        let withCodes = Set(rows().compactMap(codeEntry).map { Login(title: $0.title, username: $0.username, index: 0, hasCode: true) })
        guard show("AllTile") else { return nil }
        return list() != nil ? withCodes : nil
    }

    /// Website, current 2FA code and the password if Passwords reveals it, all read in one visit to
    /// the login's detail pane while Passwords stays hidden. Each visit waits about half a second
    /// for the pane. `copyPassword` falls back to Copy Password, which brings Passwords forward and
    /// takes a few seconds, so it's only for an actual password copy.
    func details(for login: Login, copyPassword: Bool) throws -> [Field: String] {
        let window = try select(login)
        var out: [Field: String] = [:]
        if let site = field("WebsiteField", in: window), !site.isEmpty { out[.website] = site }
        let code = login.mayHaveCode ? field("VerificationCodeField", in: window)?.filter(\.isNumber) ?? "" : ""
        if !code.isEmpty { out[.code] = code }
        // Revealing clears the selection afterwards, so it comes after the pane's other fields.
        out[.password] = try copyPassword ? password(in: window, for: login, website: out[.website], selection: login.applePreview ? .favorite : .standard)
            : revealPassword(in: window)
        // Switching to the Codes list moves away from the login, so it comes last.
        if login.hasCode, code.isEmpty { out[.code] = try codeFromList(for: login) }
        if login.applePreview, !login.hasCode, code.isEmpty { out[.code] = try? codeFromList(for: login) }
        return out
    }

    func favoritePassword(for login: Login, fromLoadedList: Bool = false) throws -> String? {
        let selection: Selection = fromLoadedList ? .loadedFavorite : .favorite
        let window = try select(login, selection: selection)
        return try password(in: window, for: login, website: field("WebsiteField", in: window), selection: selection)
    }

    var canRefreshFavoritesSilently: Bool {
        guard let app else { return false }
        return app.isHidden && !app.isActive && hasAccess
    }

    /// The background path uses the already unlocked All view and never opens a window or uses Copy Password.
    func favoritePasswordSilently(for login: Login) -> String? {
        guard login.copy == 0, let app, hasAccess else { return nil }
        let hidden = { app.isHidden && !app.isActive && !app.isTerminated }
        guard hidden() else { return nil }
        for window in windows() {
            let candidate: (AXUIElement, AXUIElement)?
            do { candidate = try favoriteRow(for: login, in: window, whileAllowed: hidden) }
            catch { return nil }
            guard let (list, match) = candidate, let previous = value(list, kAXSelectedRowsAttribute) as? [AXUIElement] else { continue }
            guard hidden(), setSelectedRows([match], in: list) else { continue }
            defer { if hidden() { setSelectedRows(previous, in: list) } }
            if confirmsFavorite(login, row: match, list: list, window: window, whileAllowed: hidden) {
                return revealPassword(in: window, selectedList: list, whileAllowed: hidden)
            }
        }
        return nil
    }

    /// Read with Passwords' own Reveal Password, which works while Passwords stays hidden and keeps
    /// the password off the clipboard. A Passwords without it falls back to Copy Password, which
    /// puts the password on the clipboard and only works while Passwords is the active app.
    private func password(in window: AXUIElement, for login: Login, website: String?, selection: Selection) throws -> String? {
        if let password = revealPassword(in: window, selectedList: allList(in: window)), !password.isEmpty { return password }
        // A failed Reveal can clear the selection. Confirm the same login again before copying.
        let selected = try select(login, selection: selection)
        return try whileActive {
            if selection != .standard {
                guard windows().first == selected, let list = allList(in: selected),
                      let selection = value(list, kAXSelectedRowsAttribute) as? [AXUIElement],
                      selection.count == 1, let row = selection.first, self.login(of: row, at: 0).sameName(as: login),
                      field("TitleField", in: selected) == login.title else { throw PasswordsError.notFound }
            }
            let saved = snapshotPasteboard()
            let changeCount = NSPasteboard.general.changeCount
            defer { if NSPasteboard.general.changeCount != changeCount { restorePasteboard(saved) } }
            let password = try copy(.password)
            // Copy Password is found by its shortcut. Reject the username or website if the shortcut changed.
            if let password, !password.isEmpty, [login.username, website].contains(password) { throw PasswordsError.copyFailed }
            return password
        }
    }

    /// Shows the password in the detail pane and reads it. It stays shown until the selection
    /// changes, and running Reveal again doesn't hide it, so the selection is cleared afterwards.
    func revealPassword(in window: AXUIElement, selectedList: AXUIElement? = nil,
                        whileAllowed: () -> Bool = { true }) -> String? {
        guard whileAllowed(), let field = formElement("PasswordField", in: window),
              let masked = value(field, kAXValueAttribute) as? String,
              let reveal = actionNames(field).first(where: { $0.hasPrefix("Name:\(Self.revealPasswordLabel)") }),
              whileAllowed() else { return nil }
        AXUIElementPerformAction(field, reveal as CFString)
        defer { if let list = selectedList ?? list() { setSelectedRows([], in: list) } }
        for _ in 0..<40 {
            guard whileAllowed() else { return nil }
            if let shown = formElement("PasswordField", in: window).flatMap({ value($0, kAXValueAttribute) as? String }),
               shown != masked { return shown }
            usleep(25_000)
        }
        return nil
    }

    /// Saves a new login through Passwords' own New Password form, out of sight like a password copy.
    ///
    /// The fields are typed into, moving between them with Tab the way a person would. Two things
    /// that look simpler don't work: setting a field's value through Accessibility shows the text
    /// but doesn't reach the form's data, and focusing a field through Accessibility doesn't move
    /// the keyboard to it. Everything is read back before Save, and the form is cancelled on any
    /// mismatch, so Passwords never keeps a half-filled login.
    func create(_ login: NewLogin) throws {
        prepare()
        guard list() != nil else { throw PasswordsError.locked }
        guard let app else { throw PasswordsError.saveFailed }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let parked = activateParked(app) { self.value(root, kAXFrontmostAttribute) as? Bool == true }
        defer { restore(app, parked) }

        log.notice("create: Passwords frontmost \(self.value(root, kAXFrontmostAttribute) as? Bool == true, privacy: .public)")
        pressMenuItem(char: "N", modifiers: 0) // File > New Password… (⌘N)
        func formField(_ identifier: String) -> AXUIElement? {
            windows().lazy.compactMap { self.formElement(identifier, in: $0) }.first
        }
        for _ in 0..<40 where formField("SaveButton") == nil { usleep(50_000) }
        guard let save = formField("SaveButton") else {
            log.error("create: the New Password form didn't open")
            throw PasswordsError.saveFailed
        }
        var saved = false
        defer {
            if !saved, let cancel = formField("CancelButton") { AXUIElementPerformAction(cancel, kAXPressAction as CFString) }
        }

        let website = login.website.trimmingCharacters(in: .whitespaces)
        usleep(300_000) // the form opens with the cursor in Title
        // Tab until the cursor is in the wanted field. Passwords puts buttons between some fields,
        // so the number of Tabs isn't fixed.
        func moveCursor(to identifier: String) throws {
            for _ in 0..<10 {
                if focusedIdentifier(in: root) == identifier { return }
                Keyboard.pressTab()
                usleep(60_000)
            }
            guard focusedIdentifier(in: root) == identifier else {
                log.error("create: Tab never reached \(identifier, privacy: .public), focus is on \(self.focusedIdentifier(in: root) ?? "nothing", privacy: .public)")
                throw PasswordsError.saveFailed
            }
        }
        func text(_ identifier: String) -> String { formField(identifier).flatMap { value($0, kAXValueAttribute) as? String } ?? "" }
        let title = login.title.trimmingCharacters(in: .whitespaces)
        try moveCursor(to: "TitleField")
        Keyboard.type(title)
        try moveCursor(to: "UserNameTextField")
        Keyboard.type(login.username)
        try moveCursor(to: "WebsiteTextField")
        Keyboard.type(website)
        usleep(200_000)
        // The password goes in last: editing the website makes Passwords put a fresh suggestion of
        // its own in the password field.
        try moveCursor(to: "PasswordTextField")
        try pastePassword(login.password, into: { text("PasswordTextField") })

        // The password field shows one dot per character, so its length is all that can be compared.
        guard text("TitleField") == title, text("WebsiteTextField") == website, text("UserNameTextField") == login.username,
              text("PasswordTextField").count == login.password.count else {
            log.error("create: read back didn't match. title \(text("TitleField") == title, privacy: .public), website \(text("WebsiteTextField") == website, privacy: .public), username \(text("UserNameTextField") == login.username, privacy: .public), password length \(text("PasswordTextField").count == login.password.count, privacy: .public)")
            throw PasswordsError.saveFailed
        }

        AXUIElementPerformAction(save, kAXPressAction as CFString)
        for _ in 0..<40 {
            if formField("SaveButton") == nil { saved = true; return }
            usleep(50_000)
        }
        log.error("create: the form was still open 2 s after Save")
        throw PasswordsError.saveFailed
    }

    /// The password goes in by pasting, Select All then ⌘V. Paste is pressed as a keystroke because
    /// Passwords on macOS 27 reports its Paste menu item as disabled to Accessibility, so pressing
    /// the menu item does nothing. A one-character paste comes first, so the length check afterwards
    /// can't pass by coincidence with Passwords' own suggestion still in the field.
    private func pastePassword(_ password: String, into field: () -> String) throws {
        let saved = snapshotPasteboard()
        defer { restorePasteboard(saved) }
        func paste(_ text: String) {
            pressMenuItem(char: "A", modifiers: 0) // Edit > Select All
            usleep(80_000)
            // Kept off Universal Clipboard, like every password QuickPass copies.
            _ = NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            NSPasteboard.general.setString(text, forType: .string)
            // Asks clipboard managers not to record it.
            NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            Keyboard.pressCommand("v")
            usleep(200_000)
        }
        paste("x")
        let first = field().count
        guard first == 1 else {
            log.error("create: test paste left \(first, privacy: .public) characters in the password field, not 1")
            throw PasswordsError.saveFailed
        }
        paste(password)
        let pasted = field().count
        guard pasted == password.count else {
            log.error("create: password field has \(pasted, privacy: .public) characters after paste, expected \(password.count, privacy: .public)")
            throw PasswordsError.saveFailed
        }
    }

    /// The identifier of the element that has the keyboard in Passwords, such as "WebsiteTextField".
    private func focusedIdentifier(in root: AXUIElement) -> String? {
        guard let focused = value(root, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return value(focused as! AXUIElement, kAXIdentifierAttribute) as? String
    }

    /// An element by identifier, such as a New Password form field. Skips the list, which holds thousands of rows.
    private func formElement(_ identifier: String, in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 12 else { return nil }
        for child in children(element) where role(child) != kAXOutlineRole {
            if value(child, kAXIdentifierAttribute) as? String == identifier { return child }
            if let found = formElement(identifier, in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// Deletes a login with Passwords' own Delete command and confirms Passwords' prompt.
    /// Stricter than other actions: the detail pane has to show this login's username as well as
    /// its title, or nothing happens.
    func delete(_ login: Login) throws {
        log.notice("delete: start")
        let window = try select(login)
        if !login.username.isEmpty, field("UserNameField", in: window) != login.username {
            throw PasswordsError.notSureWhichLogin
        }
        guard let at = find(login)?.index else { throw PasswordsError.notFound }
        // Identical logins only differ by password, so nothing here shows which one is selected.
        let listed = rows()
        if [at - 1, at + 1].contains(where: { listed.indices.contains($0) && self.login(of: listed[$0], at: $0).sameName(as: login) }) {
            throw PasswordsError.notSureWhichLogin
        }
        let count = listed.count
        try whileActive {
            // Delete only applies to the list's selection, and stays disabled while the search
            // field has focus.
            guard let delete = menuItem(identifier: "delete:"), let list = list() else { throw PasswordsError.deleteFailed }
            AXUIElementSetAttributeValue(list, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<20 where value(delete, kAXEnabledAttribute) as? Bool != true { usleep(50_000) }
            AXUIElementPerformAction(delete, kAXPressAction as CFString)
            try confirmDeletePrompt()
        }
        // Gone once the list is a row shorter and the login isn't at its row or the one above,
        // where it would sit if a different row had gone. Looking through every row takes seconds.
        for _ in 0..<40 {
            let rows = rows()
            if rows.count == count - 1,
               ![at - 1, at].contains(where: { rows.indices.contains($0) && self.login(of: rows[$0], at: $0) == login }) {
                log.notice("delete: done, confirmed from the row count")
                return
            }
            usleep(50_000)
        }
        // The count can be off if Passwords added or removed another login meanwhile.
        if find(login) == nil {
            log.notice("delete: done, confirmed by reading the whole list")
            return
        }
        log.error("delete: the login was still listed afterwards")
        throw PasswordsError.deleteFailed
    }

    /// Passwords asks before deleting, in a sheet on its window.
    private func confirmDeletePrompt() throws {
        for _ in 0..<40 {
            for window in windows() {
                for sheet in children(window) where role(sheet) == kAXSheetRole {
                    if let button = element(in: sheet, identifier: "ConfirmationDialogDeleteButton") {
                        AXUIElementPerformAction(button, kAXPressAction as CFString)
                        return
                    }
                }
            }
            usleep(50_000)
        }
        throw PasswordsError.deleteFailed
    }

    /// Selects the login and brings Passwords' window forward, centered, for the user to work in.
    func reveal(_ login: Login) throws {
        let window = try select(login)
        guard let app else { return }
        center(window)
        DispatchQueue.main.sync { _ = app.unhide(); _ = app.activate() }
    }

    /// Quits Passwords if QuickPass left it running in the background: not in front, and hidden or
    /// without a window. Leaves it alone while the user has it open.
    func quitIfIdle() {
        guard let app, !app.isActive, app.isHidden || windows().isEmpty else { return }
        DispatchQueue.main.sync { _ = app.terminate() }
    }

    var isRunning: Bool { app != nil }
    var hasAccess: Bool { AXIsProcessTrusted() }

    /// Passwords shows its Touch ID prompt by itself when its locked window comes forward.
    /// Moving the window or pressing its unlock button while the prompt is up cancels Touch ID,
    /// so center the window once and leave it alone.
    func unlock() -> Bool {
        prepare()
        if list() != nil { return true }
        guard let app else { return false }
        windows().forEach(center)
        // macOS only lets an app come forward when the active app hands over to it.
        DispatchQueue.main.sync { NSApp.yieldActivation(to: app); _ = app.unhide(); _ = app.activate() }
        defer { DispatchQueue.main.sync { _ = app.hide() } }
        // Once Passwords has come forward and then stepped back (a click elsewhere, or Cancel),
        // there is nothing left to wait for. If it never comes forward, its Touch ID prompt can
        // still show on its own, so wait a while for that before giving up.
        var wasActive = false
        var inactiveChecks = 0
        for attempt in 0..<240 {
            if list() != nil {
                waitForListToFill()
                return true
            }
            if app.isActive {
                wasActive = true
                inactiveChecks = 0
            } else {
                inactiveChecks += 1
            }
            if wasActive, inactiveChecks >= 3 { return false }
            if !wasActive, attempt >= 80 { return false }
            usleep(250_000)
        }
        return false
    }

    /// Right after an unlock Passwords fills its list in over a moment. Reading it too early
    /// misses logins, so wait until the row count holds steady.
    private func waitForListToFill() {
        var last = -1
        for _ in 0..<20 {
            let count = rows().count
            if count > 0, count == last { return }
            last = count
            usleep(250_000)
        }
    }

    // MARK: - Passwords app state

    /// Launches Passwords hidden if needed and makes sure it has a window to read.
    func prepare() {
        if app == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            NSWorkspace.shared.openApplication(at: url, configuration: config)
            for _ in 0..<50 where app == nil { usleep(100_000) }
            usleep(500_000)
        }
        if windows().isEmpty {
            pressMenuItem(char: "N", modifiers: 1) // File > New Window (⇧⌘N)
            for _ in 0..<20 where windows().isEmpty { usleep(100_000) }
            if let app, !app.isActive { DispatchQueue.main.sync { _ = app.hide() } }
        }
    }

    func windows() -> [AXUIElement] {
        guard let app else { return [] }
        return value(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    /// The lock screen has no outlines. Unlocked, the sidebar comes first and the login list second.
    private func outlines() -> [AXUIElement] {
        for window in windows() {
            var found: [AXUIElement] = []
            findOutlines(in: window, depth: 0, into: &found)
            if found.count >= 2 { return found }
        }
        return []
    }

    private func findOutlines(in element: AXUIElement, depth: Int, into found: inout [AXUIElement]) {
        guard depth < 9 else { return }
        for child in children(element) {
            if role(child) == kAXOutlineRole { found.append(child) } else { findOutlines(in: child, depth: depth + 1, into: &found) }
        }
    }

    private func list() -> AXUIElement? { outlines().last }

    private func allList(in window: AXUIElement) -> AXUIElement? {
        var outlines: [AXUIElement] = []
        findOutlines(in: window, depth: 0, into: &outlines)
        guard let list = outlines.last else { return nil }
        if outlines.count >= 2, let sidebar = outlines.first {
            return isTileSelected("AllTile", in: sidebar) ? list : nil
        }
        let allTitle = Self.appleString("All (source navigation title)", fallback: "All")
        let searchingAll = String(format: Self.appleString("Searching “%@”", fallback: "Searching “%@”"), allTitle)
        let title = value(window, kAXTitleAttribute) as? String
        return outlines.count == 1 && (title == allTitle || title == searchingAll) ? list : nil
    }

    private func rows() -> [AXUIElement] {
        list().flatMap { value($0, kAXRowsAttribute) as? [AXUIElement] } ?? []
    }

    /// Passwords' own search box filters the list QuickPass reads, and setting its text through
    /// Accessibility doesn't refresh the list. A new window starts unfiltered, so open one and close
    /// the filtered ones. Opening first matters: closing the last window locks Passwords.
    private func clearSearch() -> Bool {
        func hasSearch(_ window: AXUIElement) -> Bool {
            guard let search = searchField(in: window) else { return false }
            return !(value(search, kAXValueAttribute) as? String ?? "").isEmpty
        }
        let filtered = windows().filter(hasSearch)
        guard !filtered.isEmpty else { return true }
        let count = windows().count
        pressMenuItem(char: "N", modifiers: 1) // File > New Window (⇧⌘N)
        for _ in 0..<20 where windows().count <= count { usleep(100_000) }
        guard windows().count > count else { return false }
        for window in filtered {
            if let close = value(window, kAXCloseButtonAttribute), CFGetTypeID(close) == AXUIElementGetTypeID() {
                AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
            }
        }
        usleep(300_000)
        return !windows().contains(where: hasSearch)
    }

    private func searchField(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 8 else { return nil }
        for child in children(element) where role(child) != kAXOutlineRole {
            if value(child, kAXSubroleAttribute) as? String == kAXSearchFieldSubrole { return child }
            if let found = searchField(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// Passwords fills in list rows as its window lays out. Rows that load while it's hidden, as
    /// right after an unlock, can stay blank. Bringing it forward off-screen for a moment lets
    /// them fill in.
    /// Blank rows can be anywhere in the list, so this waits on the ones that were blank, not just
    /// the last row.
    private func fillBlankRows() {
        let blank = rows().enumerated().filter { isBlank($1) }.map(\.offset)
        guard let app, !blank.isEmpty else { return }
        let parked = activateParked(app) {
            let rows = self.rows()
            return blank.allSatisfy { rows.indices.contains($0) && !self.isBlank(rows[$0]) }
        }
        restore(app, parked)
    }

    private func isBlank(_ row: AXUIElement) -> Bool {
        texts(in: row, depth: 0).first?.isEmpty ?? true
    }

    private func tileButton(_ tile: String) -> AXUIElement? {
        outlines().first.flatMap { element(in: $0, identifier: tile) }
    }

    private func isTileSelected(_ tile: String, in sidebar: AXUIElement) -> Bool {
        guard let button = element(in: sidebar, identifier: tile) else { return false }
        if value(button, kAXSelectedAttribute) as? Bool == true { return true }
        // Some layouts put AXSelected on the enclosing sidebar row.
        let rows = value(sidebar, kAXRowsAttribute) as? [AXUIElement] ?? children(sidebar)
        return rows.contains { row in
            role(row) == kAXRowRole && value(row, kAXSelectedAttribute) as? Bool == true
                && element(in: row, identifier: tile) == button
        }
    }

    /// An AX press can succeed while the previous list is still visible.
    @discardableResult
    private func show(_ tile: String) -> Bool {
        guard let button = tileButton(tile) else { return false }
        if let sidebar = outlines().first, isTileSelected(tile, in: sidebar) { return true }
        func titles() -> [String] { windows().compactMap { value($0, kAXTitleAttribute) as? String } }
        let before = titles()
        guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { return false }
        for _ in 0..<40 {
            if titles() != before, let sidebar = outlines().first, isTileSelected(tile, in: sidebar) { return true }
            usleep(10_000)
        }
        return false
    }

    // MARK: - Finding a login

    private func favoriteRow(for login: Login, in window: AXUIElement, whileAllowed: () -> Bool = { true }) throws -> (AXUIElement, AXUIElement)? {
        guard login.copy == 0, whileAllowed(), let list = allList(in: window),
              let search = searchField(in: window), let query = value(search, kAXValueAttribute) as? String,
              query.isEmpty || login.title.localizedCaseInsensitiveContains(query) || login.username.localizedCaseInsensitiveContains(query),
              let rows = value(list, kAXRowsAttribute) as? [AXUIElement] else { return nil }
        // A filter matching the title or username includes every identical login.
        var match: AXUIElement?
        for row in rows {
            guard whileAllowed() else { return nil }
            let current = self.login(of: row, at: 0)
            guard !current.title.isEmpty else { return nil }
            if current.sameName(as: login) {
                guard match == nil else { throw PasswordsError.ambiguousFavorite }
                match = row
            }
        }
        return match.map { (list, $0) }
    }

    private func confirmsFavorite(_ login: Login, row: AXUIElement, list: AXUIElement, window: AXUIElement,
                                  whileAllowed: () -> Bool = { true }) -> Bool {
        for _ in 0..<16 {
            guard whileAllowed() else { return false }
            if (value(list, kAXSelectedRowsAttribute) as? [AXUIElement]) == [row],
               field("TitleField", in: window) == login.title,
               (field("UserNameField", in: window) ?? "") == login.username { return true }
            usleep(25_000)
        }
        return false
    }

    private enum Selection { case standard, favorite, loadedFavorite }

    /// Full sync already loaded the sorted All list and provides a current row index for each favorite.
    private func select(_ login: Login, selection: Selection = .standard) throws -> AXUIElement {
        prepare()
        if selection == .favorite {
            for window in windows() {
                guard let (list, row) = try favoriteRow(for: login, in: window) else { continue }
                if setSelectedRows([row], in: list), confirmsFavorite(login, row: row, list: list, window: window) { return window }
                if login.applePreview { throw PasswordsError.notFound }
            }
        }
        guard list() != nil else { throw PasswordsError.locked }
        guard clearSearch(), show("AllTile") else { throw PasswordsError.listUnavailable }
        var found = find(login)
        if found == nil {
            fillBlankRows()
            found = find(login)
        }
        guard let found, let list = list() else { throw PasswordsError.notFound }
        var others = sameTitleUsernames(as: login, around: found.index)
        if selection != .standard, others.contains(login.username) {
            throw PasswordsError.ambiguousFavorite
        }
        others.remove(login.username)
        guard setSelectedRows([found.row], in: list) else { throw PasswordsError.notFound }
        if selection == .loadedFavorite {
            guard let window = windows().first(where: { allList(in: $0) == list }),
                  confirmsFavorite(login, row: found.row, list: list, window: window) else { throw PasswordsError.notFound }
            return window
        }
        // The list can show an account's display name where the detail pane shows the username,
        // so the username can't be required to match. A pane still showing another login with the
        // same title is turned away by its username, since the title alone would pass it.
        usleep(150_000)
        for _ in 0..<40 {
            if let window = windows().first(where: {
                guard field("TitleField", in: $0) == login.title else { return false }
                let username = field("UserNameField", in: $0)
                return login.applePreview ? (username ?? "") == login.username : username.map(others.contains) != true
            }) { return window }
            usleep(25_000)
        }
        throw PasswordsError.notFound
    }

    /// Usernames of the other logins titled like this one. The list is sorted by title, so they
    /// sit next to its row.
    private func sameTitleUsernames(as login: Login, around index: Int) -> Set<String> {
        let rows = rows()
        var names: Set<String> = []
        for step in [-1, 1] {
            var i = index + step
            while rows.indices.contains(i) {
                let other = self.login(of: rows[i], at: i)
                guard other.title == login.title else { break }
                names.insert(other.username)
                i += step
            }
        }
        return names
    }

    /// The login's row and row number. Adding or removing a login moves the rows below it, usually
    /// by a few, so this reads outward from the saved position. Reading the whole list takes seconds.
    private func find(_ login: Login) -> (row: AXUIElement, index: Int)? {
        let rows = rows()
        if login.applePreview {
            // A result from a filtered view has no trustworthy duplicate ordinal in the All list.
            let logins = rows.enumerated().map { self.login(of: $1, at: $0) }
            guard let index = login.uniqueAppleRow(in: logins) else { return nil }
            return (rows[index], index)
        }
        let index = rows.indices
            .sorted { abs($0 - login.index) < abs($1 - login.index) }
            .first { isRow($0, of: rows, login) }
        return index.map { (rows[$0], $0) }
    }

    /// Whether the row at `index` is `login`, counting identical rows above it for the copy.
    private func isRow(_ index: Int, of rows: [AXUIElement], _ login: Login) -> Bool {
        self.login(of: rows[index], at: index).sameName(as: login) && copyNumber(at: index, in: rows) == login.copy
    }

    private func copyNumber(at index: Int, in rows: [AXUIElement]) -> Int {
        let here = login(of: rows[index], at: index)
        var copy = 0
        while index - copy > 0, login(of: rows[index - copy - 1], at: 0).sameName(as: here) { copy += 1 }
        return copy
    }

    /// Numbers identical logins in `logins`, which are consecutive rows of `rows`. The first may
    /// continue a run from the rows above it.
    private func numberCopies(_ logins: inout [Login], in rows: [AXUIElement]) {
        for i in logins.indices {
            if i == 0 {
                logins[0].copy = rows.indices.contains(logins[0].index) ? copyNumber(at: logins[0].index, in: rows) : 0
            } else if logins[i].sameName(as: logins[i - 1]) {
                logins[i].copy = logins[i - 1].copy + 1
            }
        }
    }

    /// Rows in the All list read [title, username].
    private func login(of row: AXUIElement, at index: Int) -> Login {
        let t = texts(in: row, depth: 0)
        return Login(title: t.first ?? "", username: t.count > 1 ? username(t[1]) : "", index: index, hasCode: false)
    }

    /// Rows in the Codes list read [title, code, username].
    private func codeEntry(_ row: AXUIElement) -> (title: String, code: String, username: String)? {
        let t = texts(in: row, depth: 0)
        guard t.count >= 2 else { return nil }
        return (t[0], t[1].filter(\.isNumber), t.count > 2 ? username(t[2]) : "")
    }

    private func username(_ text: String) -> String {
        text == Self.noUsernameLabel ? "" : text
    }

    /// Fallback when the detail pane doesn't show a code: the Codes list does.
    private func codeFromList(for login: Login) throws -> String? {
        guard show("CodesTile") else { throw PasswordsError.listUnavailable }
        defer { show("AllTile") }
        return rows().lazy.compactMap(codeEntry).first { $0.title == login.title && $0.username == login.username }?.code
    }

    /// A detail-pane value by its identifier. Skips the sidebar and list, which hold thousands of rows.
    private func field(_ identifier: String, in element: AXUIElement, depth: Int = 0) -> String? {
        guard depth < 14 else { return nil }
        for child in children(element) where role(child) != kAXOutlineRole {
            if value(child, kAXIdentifierAttribute) as? String == identifier { return value(child, kAXValueAttribute) as? String }
            if let found = field(identifier, in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    // MARK: - Copying the password

    /// Passwords only enables its Copy commands while it's the active app. Activate it with its
    /// windows parked off-screen, run the copy, then hide it and put the windows back.
    private func whileActive<T>(_ body: () throws -> T) throws -> T {
        guard let app else { throw PasswordsError.copyFailed }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let parked = activateParked(app) { self.value(root, kAXFrontmostAttribute) as? Bool == true && self.copyEnabled() }
        defer { restore(app, parked) }
        guard value(root, kAXFrontmostAttribute) as? Bool == true else { throw PasswordsError.copyFailed }
        return try body()
    }

    private typealias Parked = [(window: AXUIElement, position: CGPoint, size: CGSize)]

    /// Activates Passwords with its windows out of the way. While the search bar is open they shrink
    /// to their smallest size and sit behind it, since the bar floats above every window. Otherwise
    /// they move off-screen, where macOS still keeps a small corner visible.
    private func activateParked(_ app: NSRunningApplication, until ready: () -> Bool) -> Parked {
        let parked = windows().map { (window: $0, position: position(of: $0), size: size(of: $0)) }
        let spot = DispatchQueue.main.sync { hidingSpot() }
        if spot != nil {
            // Passwords won't go below its minimum size, so asking for 1×1 gives the smallest it allows.
            parked.forEach { resize($0.window, to: CGSize(width: 1, height: 1)) }
        }
        DispatchQueue.main.sync { _ = app.unhide() }
        park(parked, behind: spot)
        DispatchQueue.main.sync { activatedAt = Date(); _ = app.activate() }
        // Activation can pull windows back into view, so keep placing them until it settles.
        for _ in 0..<100 {
            park(parked, behind: spot)
            if ready() { break }
            usleep(10_000)
        }
        return parked
    }

    private func park(_ parked: Parked, behind spot: CGRect?) {
        for (window, _, _) in parked {
            guard let spot else { move(window, to: CGPoint(x: 30_000, y: 30_000)); continue }
            let width = size(of: window).width
            move(window, to: CGPoint(x: spot.midX - width / 2, y: spot.minY + 8))
        }
    }

    private func restore(_ app: NSRunningApplication, _ parked: Parked) {
        DispatchQueue.main.sync { _ = app.hide() }
        usleep(50_000)
        for (window, position, size) in parked {
            resize(window, to: size)
            move(window, to: position)
        }
    }

    private func copyEnabled() -> Bool {
        [Field.username, .password, .website].contains { field in
            menuItem(char: "C", modifiers: field.rawValue).map { value($0, kAXEnabledAttribute) as? Bool == true } ?? false
        }
    }

    private func copy(_ field: Field) throws -> String? {
        guard let item = menuItem(char: "C", modifiers: field.rawValue) else { throw PasswordsError.copyFailed }
        guard value(item, kAXEnabledAttribute) as? Bool == true else { return nil }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { throw PasswordsError.copyFailed }
        for _ in 0..<40 {
            if pasteboard.changeCount != before { return pasteboard.string(forType: .string) }
            usleep(25_000)
        }
        throw PasswordsError.copyFailed
    }

    /// Copying goes through the clipboard, so put back whatever was there.
    private func snapshotPasteboard() -> [NSPasteboardItem] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    private func restorePasteboard(_ items: [NSPasteboardItem]) {
        let pasteboard = NSPasteboard.general
        // Restoring a local-only item must not make it available to Universal Clipboard.
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    // MARK: - Menu commands

    private func pressMenuItem(char: String, modifiers: Int) {
        if let item = menuItem(char: char, modifiers: modifiers) {
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        }
    }

    /// Edit › Delete has no shortcut to match, but AppKit names it after its action, `delete:`.
    private func menuItem(identifier: String) -> AXUIElement? {
        guard let app,
              let bar = value(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for top in children(bar as! AXUIElement) {
            for menu in children(top) {
                for item in children(menu) where value(item, kAXIdentifierAttribute) as? String == identifier {
                    return item
                }
            }
        }
        return nil
    }

    /// Matches by keyboard shortcut rather than title so it works in any system language.
    private func menuItem(char: String, modifiers: Int) -> AXUIElement? {
        guard let app,
              let bar = value(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for top in children(bar as! AXUIElement) {
            for menu in children(top) {
                for item in children(menu)
                where value(item, kAXMenuItemCmdCharAttribute) as? String == char
                    && value(item, kAXMenuItemCmdModifiersAttribute) as? Int == modifiers {
                    return item
                }
            }
        }
        return nil
    }

    // MARK: - Window position

    private func position(of window: AXUIElement) -> CGPoint {
        var point = CGPoint.zero
        if let v = value(window, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &point) }
        return point
    }

    private func size(of window: AXUIElement) -> CGSize {
        var size = CGSize.zero
        if let v = value(window, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        return size
    }

    private func resize(_ window: AXUIElement, to size: CGSize) {
        var s = size
        if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v) }
    }

    private func move(_ window: AXUIElement, to point: CGPoint) {
        var p = point
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, v) }
    }

    /// Accessibility positions are measured from the top-left, AppKit's from the bottom-left.
    private func center(_ window: AXUIElement) {
        var size = CGSize.zero
        if let v = value(window, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        let (visible, primaryHeight) = DispatchQueue.main.sync {
            (NSScreen.main?.visibleFrame ?? .zero, NSScreen.screens.first?.frame.height ?? 0)
        }
        move(window, to: CGPoint(x: visible.midX - size.width / 2, y: primaryHeight - visible.midY - size.height / 2))
    }

    // MARK: - Accessibility helpers

    @discardableResult
    func setSelectedRows(_ rows: [AXUIElement], in list: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(list, kAXSelectedRowsAttribute as CFString, rows as CFArray) == .success
    }

    func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &v) == .success ? v : nil
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func role(_ element: AXUIElement) -> String? {
        value(element, kAXRoleAttribute) as? String
    }

    private func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        return names as? [String] ?? []
    }

    private func element(in root: AXUIElement, identifier: String, depth: Int = 0) -> AXUIElement? {
        guard depth < 8 else { return nil }
        for child in children(root) {
            if value(child, kAXIdentifierAttribute) as? String == identifier { return child }
            if let found = element(in: child, identifier: identifier, depth: depth + 1) { return found }
        }
        return nil
    }

    private func texts(in element: AXUIElement, depth: Int) -> [String] {
        guard depth < 6 else { return [] }
        return children(element).flatMap { child -> [String] in
            role(child) == kAXStaticTextRole ? [value(child, kAXValueAttribute) as? String ?? ""] : texts(in: child, depth: depth + 1)
        }
    }
}
