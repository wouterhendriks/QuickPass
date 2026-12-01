import AppKit
import LocalAuthentication

/// State behind the search panel: the login list, the search, the selection, and values fetched
/// from Passwords. Lives on the main thread; Passwords work happens on a background queue.
final class SearchModel: ObservableObject {
    @Published var query = "" {
        didSet {
            if query != oldValue {
                selection = 0
                detail = false
                scheduleAppleSearch()
            }
        }
    }
    /// The new-login form, when it's open.
    @Published var newLogin: NewLogin?
    /// The ⌘G generator's password, when it's open.
    @Published var generatedPassword: String?
    @Published var selection = 0 { didSet { if selection != oldValue { detailSelection = 0 } } }
    /// Showing the selected login's details instead of the result list.
    @Published var detail = false { didSet { if detail != oldValue { detailSelection = 0; reveal = false } } }
    @Published var detailSelection = 0 { didSet { confirmingDelete = false } }
    /// Delete asks once more inside the panel before it touches Passwords.
    @Published var confirmingDelete = false
    /// Holding ⌥ in the detail view shows a password that has already been fetched.
    @Published var reveal = false
    @Published private(set) var logins: [Login] = []
    @Published private(set) var favorites: Set<Login> = []
    @Published private(set) var openedFromMenuBar = false
    @Published private(set) var copied: [Login: Set<Field>] = [:]
    @Published var status: String?
    static let accessibilityMessage = "SnelWachtwoord heeft toegang nodig om Apple Wachtwoorden te lezen."
    @Published private(set) var busy = false
    @Published private(set) var onePasswordAccount: String?
    private(set) var usingOnePassword = false
    /// True while an action has Passwords in front on purpose: Touch ID, copying a password,
    /// saving or opening a login. Focus moving around then isn't the user clicking away.
    private(set) var usingPasswords = false
    /// Bumped every time the panel opens, so the view can refocus the search field.
    @Published private(set) var opens = 0

    /// Called just before Passwords comes forward for Touch ID.
    var onUnlock: (() -> Void)?

    /// Values fetched from Passwords, held so one Touch ID covers a whole login.
    private struct Held {
        var values: [Field: String] = [:]
        var fetched: Set<Field> = []
        var codeAt = Date.distantPast
    }

    @Published private var held: [Login: Held] = [:]
    private var usage: [String: Int]
    private var pending = 0 { didSet { busy = pending > 0 } }
    /// Fields being fetched right now, by login. A repeat press during a fetch is dropped, since
    /// the first one finishes the job and every extra fetch goes back to Passwords.
    private var fetching: [Login: Set<Field>] = [:]
    private var lastUsed = Date.distantPast
    /// When the list was last read from Passwords. Touched only on the Passwords queue.
    private var lastLoaded = Date.distantPast
    /// A background reload's progress: whether one is running, the rows read so far, and the
    /// list's row count when it started. Touched only on the Passwords queue.
    private var reloading = false
    /// Bumped by each new reload, so pieces left queued by a stopped one do nothing.
    private var reloadRun = 0
    private var reloadRead: [Login] = []
    private var reloadTotal = 0
    private var appleSearch: DispatchWorkItem?
    private var silentAppleRefreshRunning = false
    private var silentAppleRefreshPaused = false
    private var codeTimer: Timer?
    private var lastCodeAttempt = Date.distantPast
    private let passwords: PasswordsApp
    private let onePassword: OnePasswordCLI
    private let onePasswordDesktop: OnePasswordDesktop
    private let favoriteStore: FavoritePasswordStore
    private let pasteboard: NSPasteboard
    private var favoriteAuthentication: LAContext?
    private var favoritesUnlocked = false
    private var lockGeneration = 0
    /// False in demo mode, which must never touch the real saved files.
    private let persists: Bool
    private let queue = DispatchQueue(label: "SnelWachtwoord.Passwords")
    private let preferences: Preferences

    /// Titles and usernames only, so search works before Touch ID. Never passwords or codes.
    private static let cacheURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("nl.webwerf.snelwachtwoord/logins.json")
    private static let usageKey = "usage"
    private static let favoritesKey = "favorites"
    private static let onePasswordAccountKey = "onePasswordDesktopAccount"

    /// Where to tuck Passwords' window while QuickPass works in it. See PasswordsApp.hidingSpot.
    var passwordsHidingSpot: () -> CGRect? {
        get { passwords.hidingSpot }
        set { passwords.hidingSpot = newValue }
    }

    init(preferences: Preferences, passwords: PasswordsApp = PasswordsApp(), onePassword: OnePasswordCLI = OnePasswordCLI(),
         onePasswordDesktop: OnePasswordDesktop = OnePasswordDesktop(),
         persists: Bool = true, favoriteStore: FavoritePasswordStore? = nil,
         pasteboard: NSPasteboard = .general) {
        self.preferences = preferences
        self.passwords = passwords
        self.onePassword = onePassword
        self.onePasswordDesktop = onePasswordDesktop
        self.onePasswordAccount = persists ? UserDefaults.standard.string(forKey: Self.onePasswordAccountKey) : nil
        self.persists = persists
        self.favoriteStore = favoriteStore ?? FavoritePasswordStore(inMemory: !persists)
        self.pasteboard = pasteboard
        usage = persists ? UserDefaults.standard.dictionary(forKey: Self.usageKey) as? [String: Int] ?? [:] : [:]
        // Opening Passwords yourself is how logins get edited, so values read before can't be trusted.
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, !self.usingPasswords, Date().timeIntervalSince(self.passwords.activatedAt) > 2,
                  (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == PasswordsApp.bundleID else { return }
            self.forget()
        }
        guard persists else { return }
        if let data = UserDefaults.standard.data(forKey: Self.favoritesKey),
           let saved = try? JSONDecoder().decode(Set<Login>.self, from: data) {
            favorites = saved
        }
        if let data = try? Data(contentsOf: Self.cacheURL), let saved = try? JSONDecoder().decode([Login].self, from: data) {
            logins = saved.filter { $0.source == .apple }
        }
        let pinnedOnePasswordLogins = favorites.filter { $0.source == .onePassword }.map { pin in
            var login = pin
            login.favoriteName = nil
            return login
        }
        logins.append(contentsOf: pinnedOnePasswordLogins.sorted { $0.title < $1.title })
    }

    // MARK: - What the panel shows

    var showsFavorites: Bool { openedFromMenuBar && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var authenticatingFavorite: Bool { favoriteAuthentication != nil }
    var hasPasswordsAccess: Bool { passwords.hasAccess }

    func canFavorite(_ login: Login) -> Bool {
        !login.title.isEmpty && (login.source == .onePassword || (login.copy == 0 && canDelete(login)))
    }

    func canRepairAppleFavorite(_ login: Login) -> Bool {
        login.source == .apple && onePasswordAccount != nil && favorites.contains(login) && !logins.contains(login)
    }

    func favoriteName(for login: Login) -> String? {
        favorites.firstIndex(of: login).flatMap { favorites[$0].favoriteName }
    }

    func setFavoriteName(_ name: String, for login: Login) {
        guard let index = favorites.firstIndex(of: login) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var pin = favorites[index]
        pin.favoriteName = trimmed.isEmpty ? nil : trimmed
        favorites.update(with: pin)
        saveFavorites()
    }

    private func updatePinnedLogin(_ login: Login) {
        var pin = login
        pin.favoriteName = favoriteName(for: login)
        favorites.update(with: pin)
    }

    func toggleFavorite(_ login: Login, afterAppleSync: @escaping () -> Void = {}) {
        guard !busy else { return }
        if favorites.contains(login) {
            changeFavoritePasswords({ store in
                var passwords = try store.read()
                passwords.removeValue(forKey: login)
                try store.replace(with: passwords)
            }) { succeeded in
                guard succeeded, let removed = self.favorites.remove(login) else { return }
                self.saveFavorites()
                self.status = "“\(removed.favoriteName ?? removed.title)” is uit je favorieten verwijderd."
            }
        } else if canFavorite(login) {
            if login.source == .apple {
                synchronizeFavorites(only: login, done: afterAppleSync)
            } else {
                saveOnePasswordFavorite(login)
            }
        }
    }

    private func saveFavorites() {
        selection = min(selection, results.count)
        if persists { UserDefaults.standard.set(try? JSONEncoder().encode(favorites), forKey: Self.favoritesKey) }
    }

    /// Item IDs and title prefixes first, then titles, then usernames and websites. Within each group,
    /// the logins used most come first.
    var results: [Login] {
        if showsFavorites {
            let available = Login.favorites(in: logins, pinned: favorites)
            return available + favorites.subtracting(available).sorted { $0.title < $1.title }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ranked: [(login: Login, rank: Int)] = q.isEmpty ? logins.map { ($0, 0) } : logins.compactMap { login in
            let title = login.title.lowercased()
            let id = login.onePassword
            let matchesItemID = id?.item.lowercased() == q || id?.itemSuffix.lowercased() == q
            if title.hasPrefix(q) || matchesItemID { return (login, 0) }
            if title.contains(q) { return (login, 1) }
            if login.username.lowercased().contains(q) || login.onePasswordWebsiteHost?.contains(q) == true { return (login, 2) }
            return nil
        }
        return ranked.enumerated().sorted { a, b in
            if a.element.rank != b.element.rank { return a.element.rank < b.element.rank }
            let useA = usage[a.element.login.key, default: 0]
            let useB = usage[b.element.login.key, default: 0]
            return useA != useB ? useA > useB : a.offset < b.offset
        }
        .map(\.element.login)
    }

    var selectedLogin: Login? {
        let results = self.results
        return results.indices.contains(selection) ? results[selection] : nil
    }

    var canOpenSelectedDetails: Bool { selectedLogin?.source == .apple }

    /// Fields in the detail view. Website shows until a fetch finds there isn't one.
    func fields(for login: Login) -> [Field] {
        var fields: [Field] = []
        if !login.username.isEmpty { fields.append(.username) }
        fields.append(.password)
        if hasCode(for: login) { fields.append(.code) }
        let h = held[login]
        if !(h?.fetched.contains(.website) ?? false) || h?.values[.website] != nil { fields.append(.website) }
        return fields
    }

    private func hasCode(for login: Login) -> Bool {
        login.hasCode || held[login]?.values[.code] != nil
    }

    func value(_ field: Field, for login: Login) -> String? {
        field == .username ? login.username : held[login]?.values[field]
    }

    /// 2FA codes roll over every 30 seconds, so a fetched code only counts within its own window.
    func codeIsFresh(for login: Login, at date: Date = Date()) -> Bool {
        guard let h = held[login], h.values[.code] != nil else { return false }
        return Self.codeWindow(h.codeAt) == Self.codeWindow(date)
    }

    // MARK: - Panel lifecycle

    /// Starts fresh unless the panel was used recently.
    func willOpen(showFavorites: Bool) {
        let changedEntryPoint = openedFromMenuBar != showFavorites
        openedFromMenuBar = showFavorites
        let expired = Date().timeIntervalSince(lastUsed) > TimeInterval(preferences.rememberSearchFor)
        if expired { forget() }
        if expired || changedEntryPoint || showFavorites {
            query = ""
            selection = 0
            detail = false
            newLogin = nil
            generatedPassword = nil
        }
        status = nil
        opens += 1
        silentAppleRefreshPaused = false
        if showFavorites { refreshAppleFavoritesSilently() }
        if !query.isEmpty { scheduleAppleSearch() }
        if detail { startCodeTimer() }
    }

    func didClose() {
        appleSearch?.cancel()
        appleSearch = nil
        lastUsed = Date()
        codeTimer?.invalidate()
        let rememberFor = TimeInterval(preferences.rememberSearchFor)
        DispatchQueue.main.asyncAfter(deadline: .now() + rememberFor + 1) { [weak self] in
            guard let self, Date().timeIntervalSince(self.lastUsed) > rememberFor else { return }
            self.forget()
        }
    }

    /// Forgets fetched passwords and codes and the last search, so the next visit starts over.
    /// Stops a reload, so Passwords can quit and lock right away.
    func lock(includingApplePasswords: Bool = false) {
        lockGeneration += 1
        silentAppleRefreshPaused = true
        appleSearch?.cancel()
        appleSearch = nil
        onePasswordDesktop.stop()
        favoriteAuthentication?.invalidate()
        favoriteAuthentication = nil
        favoritesUnlocked = false
        forget()
        lastUsed = .distantPast
        queue.async {
            self.reloading = false
            if includingApplePasswords { self.passwords.quitIfIdle() }
        }
    }

    // MARK: - Navigation

    /// The list always ends with a "Create a new login" row, one past the last result.
    func move(_ delta: Int) {
        let lastRow = results.count - (showsFavorites ? 1 : 0)
        selection = max(0, min(lastRow, selection + delta))
    }

    var isOnCreateRow: Bool { !showsFavorites && selection == results.count }

    /// Opens the new-login form using an address or title from the search.
    func startNewLogin() {
        let typed = query.trimmingCharacters(in: .whitespaces)
        let isAddress = typed.contains(".") && !typed.contains(" ")
        let website = isAddress ? typed.lowercased() : ""
        let siteName = Self.siteName(fromHost: website).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        let title = isAddress || typed.isEmpty ? siteName : typed
        newLogin = NewLogin(title: title, website: website, password: preferences.generatePassword())
        status = nil
    }

    /// The label just left of the domain suffix, so subdomains and "co.uk" style suffixes drop off.
    private static func siteName(fromHost host: String) -> String? {
        let parts = host.lowercased().split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return nil }
        let secondLevel: Set = ["co", "com", "org", "net", "gov", "ac", "edu"]
        let index = parts.count >= 3 && secondLevel.contains(parts[parts.count - 2]) ? parts.count - 3 : parts.count - 2
        return parts[index]
    }

    func moveInDetail(_ delta: Int) {
        guard let login = selectedLogin else { return }
        detailSelection = max(0, min(items(for: login).count - 1, detailSelection + delta))
    }

    /// Website, code and password come from Passwords' detail pane without bringing it forward,
    /// in one visit, so copying any of them afterwards is instant. The password stays as dots.
    /// Calls done when anything it had to fetch has arrived, which may have taken Touch ID.
    func openDetail(done: @escaping () -> Void) {
        guard let login = selectedLogin, login.source == .apple else { return }
        detail = true
        startCodeTimer()
        let missing = ([Field.website] + (login.mayHaveCode ? [.code] : [])).filter { field in
            field == .code ? !codeIsFresh(for: login) : !(held[login]?.fetched.contains(field) ?? false)
        }
        if missing.isEmpty { done(); return }
        load(missing, for: login, allowUnlock: true) { _ in done() }
    }

    // MARK: - Actions

    /// Puts a field of the selected login on the clipboard. Calls done(true) once it's there.
    func copy(_ field: Field, for favorite: Login? = nil, done: @escaping (Bool) -> Void) {
        guard let login = favorite ?? selectedLogin else { return }
        let usesLocalCopy = favorite != nil || login.source == .onePassword
        guard !usesLocalCopy || !busy else { done(false); return }
        if usesLocalCopy, field == .password {
            copyFavoritePassword(for: login, done: done)
            return
        }
        if login.source == .onePassword, field != .username { done(false); return }
        if field == .code, !login.mayHaveCode { NSSound.beep(); done(false); return }
        if let value = freshValue(field, for: login) {
            finishCopy(value, field, login)
            done(true)
            return
        }
        if field == .username || (field != .code && held[login]?.fetched.contains(field) == true) {
            fail(login.source == .onePassword ? "Geen lokale gebruikersnaam. Werk je favorieten bij via het menu 1Password."
                 : "Dit veld is leeg in Wachtwoorden.")
            done(false)
            return
        }
        load([field], for: login, allowUnlock: true) { ok in
            guard ok else { done(false); return }
            if let value = self.freshValue(field, for: login) {
                self.finishCopy(value, field, login)
                done(true)
            } else {
                self.fail(field == .code ? "Er is geen verificatiecode opgehaald. Probeer het opnieuw." : "Dit veld is leeg in Wachtwoorden.")
                done(false)
            }
        }
    }

    private func copyFavoritePassword(for login: Login, done: @escaping (Bool) -> Void) {
        guard favorites.contains(login) else {
            fail(login.source == .onePassword ? "Kies Bewaar via 1Password… om dit wachtwoord lokaal op te slaan."
                 : "Voeg deze inloggegevens toe aan je favorieten om het wachtwoord lokaal op te slaan.")
            done(false)
            return
        }
        guard login.source != .apple || canFavorite(login) else {
            fail(PasswordsError.ambiguousFavorite.localizedDescription)
            done(false)
            return
        }
        let generation = lockGeneration
        pending += 1
        let copy = {
            self.queue.async {
                let result = Result { try self.favoriteStore.read()[login] }
                DispatchQueue.main.async {
                    self.pending -= 1
                    guard generation == self.lockGeneration else { return }
                    switch result {
                    case .success(let password?):
                        self.finishCopy(password, .password, login)
                        done(true)
                    case .success(nil):
                        if login.source == .apple, !self.logins.contains(login) {
                            self.fail("Deze favoriet ontbreekt in de Apple-lijst.")
                            done(false)
                            return
                        }
                        self.fail(login.source == .onePassword
                                  ? "Kies Synchroniseer 1Password-favorieten om dit wachtwoord lokaal op te slaan."
                                  : "Kies Synchroniseer Apple-favorieten om dit wachtwoord lokaal op te slaan.")
                        done(false)
                    case .failure:
                        self.fail("De lokale kopie kon niet uit de sleutelhanger worden gelezen.")
                        done(false)
                    }
                }
            }
        }
        if !persists || favoritesUnlocked { copy(); return }

        let context = LAContext()
        favoriteAuthentication = context
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Ontgrendel je lokale favoriete wachtwoorden.") { allowed, _ in
            DispatchQueue.main.async {
                guard generation == self.lockGeneration else { self.pending -= 1; return }
                self.favoriteAuthentication = nil
                guard allowed else {
                    self.pending -= 1
                    self.status = "De lokale favorieten zijn vergrendeld."
                    done(false)
                    return
                }
                self.favoritesUnlocked = true
                copy()
            }
        }
    }

    func eraseFavoritePasswords(done: @escaping (Bool) -> Void) {
        changeFavoritePasswords({ try $0.replace(with: [:]) }, done: done)
    }

    private func changeFavoritePasswords(_ change: @escaping (FavoritePasswordStore) throws -> Void,
                                         done: @escaping (Bool) -> Void) {
        guard !busy else { done(false); return }
        pending += 1
        queue.async {
            let result = Result { try change(self.favoriteStore) }
            DispatchQueue.main.async {
                self.pending -= 1
                switch result {
                case .success: done(true)
                case .failure:
                    self.fail("De lokale kopieën konden niet worden bijgewerkt.")
                    done(false)
                }
            }
        }
    }

    /// Rows in the detail view: the fields, then the actions.
    func items(for login: Login) -> [DetailItem] {
        fields(for: login).map(DetailItem.field) + [.fill] + (hasCode(for: login) ? [.fillCode] : []) + [.openInPasswords]
            + (canDelete(login) ? [.delete] : [])
    }

    /// Identical logins only differ by password, so QuickPass can't confirm which one it would delete.
    func canDelete(_ login: Login) -> Bool {
        login.source == .apple && !logins.contains { $0.sameName(as: login) && $0.copy != login.copy }
    }

    /// The highlighted row in the detail view.
    var selectedItem: DetailItem? {
        guard let login = selectedLogin else { return nil }
        let items = items(for: login)
        return items.indices.contains(detailSelection) ? items[detailSelection] : nil
    }

    /// The selected login's website, fetching it from Passwords if needed.
    func website(completion: @escaping (URL?) -> Void) {
        guard let login = selectedLogin else { return }
        guard login.source == .apple else { completion(nil); return }
        let deliver = {
            guard let site = self.held[login]?.values[.website],
                  let url = URL(string: site.contains("://") ? site : "https://\(site)"),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
                self.fail("Er is geen geldige website voor deze inloggegevens.")
                completion(nil)
                return
            }
            self.recordUse(of: login)
            completion(url)
        }
        if held[login]?.fetched.contains(.website) == true { deliver(); return }
        load([.website], for: login, allowUnlock: true) { ok in ok ? deliver() : completion(nil) }
    }

    /// Saves the new-login form into Passwords, then copies the password for the sign-up form.
    func saveNewLogin(done: @escaping (Bool) -> Void) {
        guard let draft = newLogin else { return }
        guard !draft.website.trimmingCharacters(in: .whitespaces).isEmpty else { fail("Vul eerst een website in."); return }
        guard !draft.password.isEmpty else { fail("Vul eerst een wachtwoord in."); return }
        guard requirePasswordsAccess() else { done(false); return }
        pending += 1
        usingPasswords = true
        status = nil
        queue.async {
            var result = Result { try self.passwords.create(draft) }
            if case .failure(let error) = result, error as? PasswordsError == .locked {
                DispatchQueue.main.sync { self.onUnlock?() }
                result = self.passwords.unlock() ? Result { try self.passwords.create(draft) } : .failure(PasswordsError.unlockFailed)
            }
            DispatchQueue.main.async {
                self.pending -= 1
                self.usingPasswords = false
                switch result {
                case .success:
                    // A new login can take the title and username of one read earlier.
                    self.forget()
                    self.putOnClipboard(draft.password, secret: true)
                    self.newLogin = nil
                    done(true)
                case .failure(let error):
                    self.fail(error.localizedDescription)
                    done(false)
                }
            }
            // Pick up the new login so it's searchable right away.
            if case .success = result {
                self.lastLoaded = .distantPast
                // A reload already running starts over on its own, since the list grew a row.
                self.reloadIfStale(fillBlanks: true)
            }
        }
    }

    /// Deletes the selected login in Passwords, which keeps it in its Deleted section for 30 days.
    func delete(done: @escaping (Bool) -> Void) {
        guard let login = selectedLogin, login.source == .apple else { return }
        confirmingDelete = false
        guard requirePasswordsAccess() else { done(false); return }
        pending += 1
        usingPasswords = true
        status = nil
        queue.async {
            var result = Result { try self.passwords.delete(login) }
            if case .failure(let error) = result, error as? PasswordsError == .locked {
                DispatchQueue.main.sync { self.onUnlock?() }
                result = self.passwords.unlock() ? Result { try self.passwords.delete(login) } : .failure(PasswordsError.unlockFailed)
            }
            DispatchQueue.main.async {
                self.pending -= 1
                self.usingPasswords = false
                switch result {
                case .success:
                    self.detail = false
                    self.held[login] = nil
                    self.update(self.logins.filter { $0.source == .apple && $0 != login }, for: .apple)
                    self.status = "“\(login.title)” is verwijderd. Je kunt deze inloggegevens nog 30 dagen herstellen in Wachtwoorden."
                    done(true)
                case .failure(let error):
                    self.fail(error.localizedDescription)
                    done(false)
                }
            }
        }
    }

    /// Shows the selected login in the Passwords app. Calls done(true) once Passwords is in front.
    func openInPasswords(done: @escaping (Bool) -> Void) {
        guard let login = selectedLogin else { return }
        guard login.source == .apple else { done(false); return }
        guard requirePasswordsAccess() else { done(false); return }
        pending += 1
        usingPasswords = true
        status = nil
        queue.async {
            var result = Result { try self.passwords.reveal(login) }
            if case .failure(let error) = result, error as? PasswordsError == .locked {
                DispatchQueue.main.sync { self.onUnlock?() }
                result = self.passwords.unlock() ? Result { try self.passwords.reveal(login) } : .failure(PasswordsError.unlockFailed)
            }
            DispatchQueue.main.async {
                self.pending -= 1
                self.usingPasswords = false
                if case .failure(let error) = result {
                    self.fail(error.localizedDescription)
                    done(false)
                } else {
                    self.recordUse(of: login)
                    // The user is about to work in Passwords and may change what was read.
                    self.forget()
                    done(true)
                }
            }
        }
    }

    /// Username and password of the selected login, for filling them in.
    func credentials(completion: @escaping ((username: String, password: String)?) -> Void) {
        guard let login = selectedLogin else { return }
        guard login.source == .apple else { completion(nil); return }
        let deliver = {
            guard let password = self.held[login]?.values[.password] else {
                self.fail("Er is geen wachtwoord opgeslagen voor deze inloggegevens.")
                completion(nil)
                return
            }
            self.recordUse(of: login)
            completion((login.username, password))
        }
        if held[login]?.fetched.contains(.password) == true { deliver(); return }
        load([.password], for: login, allowUnlock: true) { ok in ok ? deliver() : completion(nil) }
    }

    /// The current 2FA code for filling into another app, fetched from Passwords when needed.
    func code(completion: @escaping (String?) -> Void) {
        guard let login = selectedLogin, login.mayHaveCode else { completion(nil); return }
        let deliver = {
            guard let code = self.freshValue(.code, for: login) else {
                self.fail("Er is geen verificatiecode opgehaald. Probeer het opnieuw.")
                completion(nil)
                return
            }
            self.recordUse(of: login)
            completion(code)
        }
        if freshValue(.code, for: login) != nil { deliver(); return }
        load([.code], for: login, allowUnlock: true) { ok in ok ? deliver() : completion(nil) }
    }

    /// A failed password read leaves that favorite's local copy intact.
    func synchronizeFavorites(only login: Login? = nil, searchOnly: Bool = false, done: @escaping () -> Void = {}) {
        guard !busy else { return }
        guard requirePasswordsAccess() else { done(); return }
        let pinned = Set(favorites.filter { $0.source == .apple && (login == nil || $0 == login) })
        let generation = lockGeneration
        pending += 1
        usingPasswords = true
        status = nil
        queue.async {
            let wasRunning = self.passwords.isRunning
            var list: [Login]?
            let result = Result<(count: Int, issue: String?), Error> {
                try self.checkSyncGeneration(generation)
                if let login {
                    let password = try self.readAppleFavorite(login, generation: generation)
                    try self.checkSyncGeneration(generation)
                    try self.favoriteStore.update([login: password])
                    return (1, nil)
                }

                list = self.passwords.loadLogins()
                if list == nil {
                    DispatchQueue.main.sync { self.onUnlock?() }
                    guard self.passwords.unlock() else { throw PasswordsError.unlockFailed }
                    list = self.passwords.loadLogins()
                }
                guard let list else { throw PasswordsError.listUnavailable }
                self.lastLoaded = Date()
                if searchOnly { return (0, nil) }
                var passwords: [Login: String] = [:]
                var failed: Set<Login> = []
                var issue: String?
                for login in Login.favorites(in: list, pinned: pinned) {
                    try self.checkSyncGeneration(generation)
                    do {
                        guard let password = try self.passwords.favoritePassword(for: login, fromLoadedList: true), !password.isEmpty else { throw PasswordsError.copyFailed }
                        passwords[login] = password
                    } catch {
                        failed.insert(login)
                        if issue == nil { issue = error.localizedDescription }
                    }
                }
                try self.checkSyncGeneration(generation)
                let retained = try self.favoriteStore.read().filter { $0.key.source != .apple || failed.contains($0.key) }
                try self.favoriteStore.replace(with: retained.merging(passwords) { _, refreshed in refreshed })
                return (passwords.count, issue)
            }
            // A copy uses only the keychain, so a Passwords instance opened for sync can go away now.
            if !wasRunning { self.passwords.quitIfIdle() }
            let loaded = list
            DispatchQueue.main.async {
                self.pending -= 1
                self.usingPasswords = false
                guard generation == self.lockGeneration else { return }
                if let loaded { self.update(loaded, for: .apple) }
                switch result {
                case .success where searchOnly: break
                case .success where login != nil:
                    if let login, self.favorites.insert(login).inserted {
                        self.saveFavorites()
                        self.status = "“\(login.title)” is toegevoegd aan je favorieten."
                    }
                case .success where pinned.isEmpty:
                    self.status = "Kies met de ster je favorieten en synchroniseer opnieuw."
                case .success(let result) where result.count == pinned.count:
                    if login == nil { self.status = "Apple-favorieten gesynchroniseerd." }
                case .success(let result):
                    self.status = "\(result.count) van \(pinned.count) Apple-favorieten opgeslagen. \(result.issue ?? "De overige logins ontbreken of zijn dubbel in Wachtwoorden.")"
                case .failure(let error as PasswordsError): self.fail(error.localizedDescription)
                case .failure: self.fail("De lokale kopieën konden niet worden opgeslagen.")
                }
                done()
            }
        }
    }

    private func readAppleFavorite(_ login: Login, generation: Int) throws -> String {
        let password: String?
        do {
            password = try passwords.favoritePassword(for: login)
        } catch PasswordsError.locked {
            try checkSyncGeneration(generation)
            DispatchQueue.main.sync { onUnlock?() }
            guard passwords.unlock() else { throw PasswordsError.unlockFailed }
            try checkSyncGeneration(generation)
            password = try passwords.favoritePassword(for: login)
        }
        guard let password, !password.isEmpty else { throw PasswordsError.copyFailed }
        return password
    }

    func refreshAppleFavoritesSilently() {
        guard !busy, !silentAppleRefreshRunning, !silentAppleRefreshPaused else { return }
        let pinned = favorites.filter { $0.source == .apple }
        guard !pinned.isEmpty, passwords.canRefreshFavoritesSilently else { return }
        silentAppleRefreshRunning = true
        let generation = lockGeneration
        queue.async {
            defer { DispatchQueue.main.async { self.silentAppleRefreshRunning = false } }
            do {
                let copies = try self.favoriteStore.readSilently()
                var refreshed: [Login: String] = [:]
                // Erasing local copies revokes background refresh until a copy is explicitly stored again.
                for login in pinned where copies[login] != nil {
                    try self.checkSyncGeneration(generation)
                    if let password = self.passwords.favoritePasswordSilently(for: login),
                       !password.isEmpty, password != copies[login] {
                        refreshed[login] = password
                    }
                }
                guard !refreshed.isEmpty else { return }
                try self.checkSyncGeneration(generation)
                try self.favoriteStore.replaceSilently(with: copies.merging(refreshed) { _, new in new })
            } catch {
                // Defer until the next safe opportunity if the screen locked or the Keychain refused a silent write.
            }
        }
    }

    func loadOnePasswordLogins(done: @escaping () -> Void = {}) {
        loadOnePasswordLogins(account: onePasswordAccount, done: done)
    }

    func connectOnePassword(account: String, done: @escaping () -> Void = {}) {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty, account.utf8.count <= 512, !account.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            fail("Vul de naam van je 1Password-account in.")
            done()
            return
        }
        loadOnePasswordLogins(account: account, done: done)
    }

    func onePasswordReplacements(for login: Login, show: @escaping ([Login]) -> Void) {
        guard let account = onePasswordAccount, canRepairAppleFavorite(login) else { return }
        performOnePassword({ _ in
            try self.onePasswordDesktop.loadLogins(account: account)
        }, finish: { logins in
            let matches = logins.filter {
                $0.title.localizedCaseInsensitiveCompare(login.title) == .orderedSame
                    || (!login.username.isEmpty && $0.title.localizedCaseInsensitiveContains(login.username))
            }.map { login in
                var candidate = login
                candidate.onePasswordDesktopAccount = account
                return candidate
            }.filter { self.matchingOnePasswordPins($0, in: self.favorites, account: account).isEmpty }
            if matches.isEmpty {
                self.fail("Geen passende 1Password-login gevonden voor deze favoriet.")
            } else {
                show(matches)
            }
        }, done: { _ in })
    }

    func replaceAppleFavorite(_ login: Login, with replacement: Login, done: @escaping () -> Void = {}) {
        guard let account = onePasswordAccount, replacement.onePasswordDesktopAccount == account,
              let id = replacement.onePassword, login.source == .apple, favorites.contains(login),
              matchingOnePasswordPins(replacement, in: favorites, account: account).isEmpty else { done(); return }
        performOnePassword({ generation in
            let credentials = try self.onePasswordDesktop.credentials(account: account, id: id)
            guard login.username.isEmpty || credentials.username.caseInsensitiveCompare(login.username) == .orderedSame else {
                throw OnePasswordError.usernameMismatch
            }
            try self.checkSyncGeneration(generation)
            var updated = replacement
            updated.username = credentials.username
            var passwords = try self.favoriteStore.read()
            passwords.removeValue(forKey: login)
            passwords[updated] = credentials.password
            try self.favoriteStore.replace(with: passwords)
            return updated
        }, finish: { updated in
            var pin = updated
            pin.favoriteName = self.favoriteName(for: login)
            self.favorites.remove(login)
            self.favorites.insert(pin)
            self.update(self.logins.filter { $0.source == .onePassword && $0 != updated } + [updated], for: .onePassword)
            self.saveFavorites()
            self.status = "Favoriet hersteld. Het wachtwoord is lokaal opgeslagen."
        }, done: { _ in done() })
    }

    private func loadOnePasswordLogins(account: String?, done: @escaping () -> Void) {
        var catalog: [Login]?
        performOnePassword({ _ in
            try self.readOnePasswordCatalog(account: account)
        }, finish: { list in
            catalog = list
            if let account {
                self.onePasswordAccount = account
                if self.persists { UserDefaults.standard.set(account, forKey: Self.onePasswordAccountKey) }
            }
            let pinned = self.favorites.filter { $0.source == .onePassword }
            let loaded = list.map { login in
                var latest = login
                let matching = self.matchingOnePasswordPins(login, in: pinned, account: account)
                let previous = pinned.first(where: { $0 == login }) ?? (matching.count == 1 ? matching.first : nil)
                latest.onePasswordDesktopAccount = account
                if let previous {
                    latest.onePassword = previous.onePassword
                    latest.username = previous.username
                    self.updatePinnedLogin(latest)
                }
                return latest
            }
            self.update(loaded + pinned.filter { !loaded.contains($0) }, for: .onePassword)
            self.saveFavorites()
            self.status = list.isEmpty ? "Er zijn geen inloggegevens gevonden in 1Password." : nil
        }, done: { succeeded in
            if succeeded {
                self.synchronizeOnePasswordFavorites(catalog: catalog, announce: false, done: done)
            } else {
                done()
            }
        })
    }

    private func readOnePasswordCatalog(account: String?) throws -> [Login] {
        if let account { return try onePasswordDesktop.loadLogins(account: account) }
        return try onePassword.loadLogins()
    }

    private func matchingOnePasswordPins(_ login: Login, in pinned: Set<Login>, account: String?) -> Set<Login> {
        pinned.filter { pin in
            if pin == login { return true }
            // A legacy CLI pin has a different account ID, even after linking to the same desktop vault and item.
            guard let account, pin.onePasswordDesktopAccount == nil || pin.onePasswordDesktopAccount == account else { return false }
            return login.onePassword?.sameVaultItem(as: pin.onePassword) == true
        }
    }

    func synchronizeOnePasswordFavorites(done: @escaping () -> Void = {}) {
        synchronizeOnePasswordFavorites(catalog: nil, announce: true, done: done)
    }

    private func synchronizeOnePasswordFavorites(catalog: [Login]?, announce: Bool, done: @escaping () -> Void) {
        guard !busy else { done(); return }
        let account = onePasswordAccount
        let pinned = logins.filter {
            $0.source == .onePassword && favorites.contains($0)
                && (account == nil || $0.onePasswordDesktopAccount == account)
        }
        guard !pinned.isEmpty else {
            if announce { status = "Voeg eerst 1Password-inloggegevens toe aan je favorieten." }
            done()
            return
        }
        performOnePassword({ generation in
            let listed = try catalog ?? self.readOnePasswordCatalog(account: account)
            var passwords: [Login: String] = [:]
            // The authorized catalog can omit a deleted or archived item. Its local copy is still useful.
            for login in pinned where listed.contains(where: { candidate in
                candidate == login || (account != nil && candidate.onePassword?.sameVaultItem(as: login.onePassword) == true)
            }) {
                try self.checkSyncGeneration(generation)
                let saved = try self.readOnePasswordFavorite(login, account: account)
                passwords[saved.login] = saved.password
            }
            try self.checkSyncGeneration(generation)
            if !passwords.isEmpty { try self.favoriteStore.update(passwords) }
            return Array(passwords.keys)
        }, finish: { updated in
            self.updateOnePasswordFavorites(updated)
            if announce {
                self.status = updated.count == pinned.count ? "1Password-favorieten gesynchroniseerd."
                    : "\(updated.count) van \(pinned.count) 1Password-favorieten bijgewerkt. De overige items ontbreken in de lijst."
            }
        }, done: { _ in done() })
    }

    func saveOnePasswordFavorite(_ login: Login, done: @escaping () -> Void = {}) {
        guard canFavorite(login), login.source == .onePassword else { done(); return }
        let account = onePasswordAccount
        performOnePassword({ generation in
            let saved = try self.readOnePasswordFavorite(login, account: account)
            try self.checkSyncGeneration(generation)
            try self.favoriteStore.update([saved.login: saved.password])
            return saved.login
        }, finish: { self.updateOnePasswordFavorites([$0]) }, done: { _ in done() })
    }

    private func readOnePasswordFavorite(_ login: Login, account: String?) throws -> (login: Login, password: String) {
        guard let id = login.onePassword, account == nil || login.onePasswordDesktopAccount == account else {
            throw OnePasswordError.desktopAccess
        }
        var updated = login
        let password: String
        if let account {
            let credentials = try onePasswordDesktop.credentials(account: account, id: id)
            updated.username = credentials.username
            password = credentials.password
        } else {
            let credentials = try onePassword.credentials(for: id)
            updated.username = credentials.username
            password = credentials.password
        }
        guard !password.isEmpty else { throw OnePasswordError.missingPassword }
        return (updated, password)
    }

    private func updateOnePasswordFavorites(_ updated: [Login]) {
        let byID = Dictionary(uniqueKeysWithValues: updated.map { ($0, $0) })
        for login in updated { updatePinnedLogin(login) }
        update(logins.filter { $0.source == .onePassword }.map { byID[$0] ?? $0 }, for: .onePassword)
        saveFavorites()
    }

    // The SDK can reauthorize on expiry. Only explicit 1Password actions may call this.
    private func performOnePassword<T>(_ work: @escaping (Int) throws -> T,
                                       finish: @escaping (T) -> Void, done: @escaping (Bool) -> Void) {
        guard !busy else { done(false); return }
        let generation = lockGeneration
        pending += 1
        usingOnePassword = true
        status = nil
        queue.async {
            let result = Result {
                try self.checkSyncGeneration(generation)
                return try work(generation)
            }
            DispatchQueue.main.async {
                self.pending -= 1
                self.usingOnePassword = false
                guard generation == self.lockGeneration else { done(false); return }
                switch result {
                case .success(let value):
                    finish(value)
                    done(true)
                    return
                case .failure(let error as OnePasswordError): self.fail(error.localizedDescription)
                case .failure(let error) where error is CancellationError: self.status = "Synchronisatie geannuleerd."
                case .failure: self.fail("De lokale kopieën konden niet worden opgeslagen.")
                }
                done(false)
            }
        }
    }

    private func checkSyncGeneration(_ generation: Int) throws {
        guard DispatchQueue.main.sync(execute: { lockGeneration == generation }) else { throw CancellationError() }
    }

    // MARK: - Fetching

    private func scheduleAppleSearch() {
        appleSearch?.cancel()
        appleSearch = nil
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, hasPasswordsAccess else { return }
        let generation = lockGeneration
        let opening = opens
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.busy else { return }
            self.queue.async {
                guard self.passwords.isRunning, self.passwords.hasAccess else { return }
                let matches = self.passwords.visibleLogins(matching: term)
                guard !matches.isEmpty else { return }
                DispatchQueue.main.async {
                    guard self.appleSearch != nil, self.opens == opening, self.lockGeneration == generation,
                          self.query.trimmingCharacters(in: .whitespacesAndNewlines) == term else { return }
                    // A filtered or scrolled Apple list may omit unrelated cached logins.
                    var existing = Set(self.logins)
                    let new = matches.compactMap { match -> Login? in
                        var login = match
                        login.applePreview = true
                        return existing.insert(login).inserted ? login : nil
                    }
                    guard !new.isEmpty else { return }
                    self.update(self.logins.filter { $0.source == .apple } + new, for: .apple)
                }
            }
        }
        appleSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(160), execute: work)
    }

    private static func codeWindow(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 30) }

    private func freshValue(_ field: Field, for login: Login) -> String? {
        switch field {
        case .username: login.username.isEmpty ? nil : login.username
        case .code: codeIsFresh(for: login) ? held[login]?.values[.code] : nil
        default: held[login]?.values[field]
        }
    }

    /// Username comes from the cached list. The rest comes from Passwords' detail pane while it
    /// stays hidden. Each visit to a login waits about half a second for the pane, so a visit
    /// also picks up whatever else is missing: the website, the code and, if Passwords reveals it,
    /// the password.
    private func load(_ requested: [Field], for login: Login, allowUnlock: Bool,
                      completion: @escaping (Bool) -> Void) {
        guard allowUnlock ? requirePasswordsAccess() : hasPasswordsAccess else { completion(false); return }
        var fields = Set(requested)
        if held[login]?.fetched.contains(.website) != true { fields.insert(.website) }
        if login.mayHaveCode, !codeIsFresh(for: login) { fields.insert(.code) }
        if held[login]?.fetched.contains(.password) != true { fields.insert(.password) }
        guard !fields.isSubset(of: fetching[login] ?? []) else { return }
        fetching[login, default: []].formUnion(fields)
        pending += 1
        if requested.contains(.password) { usingPasswords = true }
        if allowUnlock { status = nil }
        // The password fallback for a login Passwords won't reveal takes seconds, so it's only for a copy.
        let work = {
            if !allowUnlock, !self.passwords.isRunning { throw PasswordsError.locked }
            return try self.passwords.details(for: login, copyPassword: requested.contains(.password))
        }
        queue.async {
            var result = Result { try work() }
            var unlocked = false
            if allowUnlock, case .failure(let error) = result, error as? PasswordsError == .locked {
                DispatchQueue.main.sync { self.usingPasswords = true; self.onUnlock?() }
                unlocked = self.passwords.unlock()
                result = unlocked ? Result { try work() } : .failure(PasswordsError.unlockFailed)
            }
            DispatchQueue.main.async {
                self.pending -= 1
                self.usingPasswords = false
                self.fetching[login]?.subtract(fields)
                switch result {
                case .success(let values):
                    var h = self.held[login] ?? Held()
                    for field in fields {
                        h.values[field] = values[field]
                        // A missing password means try again on copy, not "nothing saved".
                        if field != .password || values[field] != nil { h.fetched.insert(field) }
                    }
                    if fields.contains(.code) { h.codeAt = Date() }
                    self.held[login] = h
                    completion(true)
                case .failure(let error):
                    if allowUnlock { self.fail(error.localizedDescription) }
                    completion(false)
                }
            }
        }
    }

    /// Picks up changes made in Passwords, at most every 15 minutes and only while Passwords is
    /// running. Runs on the Passwords queue.
    private func reloadIfStale(fillBlanks: Bool) {
        guard !reloading, Date().timeIntervalSince(lastLoaded) > 15 * 60, passwords.isRunning else { return }
        reloading = true
        reloadRun += 1
        reloadPiece(run: reloadRun, fillBlanks: fillBlanks)
    }

    /// Reading every row takes seconds, so the reload reads 100 rows per turn on the queue and a
    /// copy or delete waits for one piece at most. A reload that stops keeps what it read and
    /// carries on from there next time. The list is only replaced once every row is read.
    private func reloadPiece(run: Int, fillBlanks: Bool) {
        guard reloading, run == reloadRun else { return }
        guard passwords.isRunning,
              let piece = passwords.logins(from: reloadRead.count, max: 100, fillBlanks: fillBlanks) else { return endReload() }
        if reloadRead.isEmpty {
            reloadTotal = piece.total
        } else if piece.total != reloadTotal {
            // A login was added or removed, so the rows read so far may have moved.
            reloadRead = []
            queue.async { self.reloadPiece(run: run, fillBlanks: fillBlanks) }
            return
        }
        reloadRead += piece.logins
        if reloadRead.count < reloadTotal {
            queue.async { self.reloadPiece(run: run, fillBlanks: fillBlanks) }
            return
        }
        guard let withCodes = passwords.loginsWithCodes() else { return endReload() }
        var fresh = reloadRead
        for i in fresh.indices where withCodes.contains(where: { $0.sameName(as: fresh[i]) }) { fresh[i].hasCode = true }
        reloadRead = []
        lastLoaded = Date()
        DispatchQueue.main.async { self.update(fresh, for: .apple) }
        endReload()
    }

    private func endReload() {
        reloading = false
    }

    /// Keeps the code in the detail view current. Never asks for Touch ID on its own.
    private func startCodeTimer() {
        codeTimer?.invalidate()
        codeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, self.detail, let login = self.selectedLogin else { timer.invalidate(); return }
            guard self.hasCode(for: login), !self.codeIsFresh(for: login),
                  Date().timeIntervalSince(self.lastCodeAttempt) > 5 else { return }
            self.lastCodeAttempt = Date()
            self.load([.code], for: login, allowUnlock: false) { _ in }
        }
    }

    // MARK: - Bookkeeping

    private func finishCopy(_ value: String, _ field: Field, _ login: Login) {
        putOnClipboard(value, secret: field == .password || field == .code)
        copied[login, default: []].insert(field)
        recordUse(of: login)
        status = nil
    }

    func openGenerator() {
        generatedPassword = preferences.generatePassword()
    }

    /// A new password for whichever view is generating one: the generator or the new-login form.
    func regenerate() {
        if generatedPassword != nil { generatedPassword = preferences.generatePassword() }
        if newLogin != nil { newLogin?.password = preferences.generatePassword() }
    }

    /// Copies the generator's password, for a sign-up form.
    func copyGeneratedPassword() {
        guard let password = generatedPassword else { return }
        putOnClipboard(password, secret: true)
        generatedPassword = nil
    }

    private func putOnClipboard(_ value: String, secret: Bool) {
        let pasteboard = self.pasteboard
        // Copied login fields stay on this Mac instead of reaching nearby devices through Universal Clipboard.
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(value, forType: .string)
        guard secret else { return }
        // Asks clipboard managers not to record it.
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let clearAfter = preferences.clearClipboardAfter
        guard clearAfter > 0 else { return }
        let count = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(clearAfter)) {
            if pasteboard.changeCount == count { pasteboard.clearContents() }
        }
    }

    private func recordUse(of login: Login) {
        usage[login.key, default: 0] += 1
        if persists { UserDefaults.standard.set(usage, forKey: Self.usageKey) }
    }

    private func forget() {
        held = [:]
        copied = [:]
    }

    private func requirePasswordsAccess() -> Bool {
        guard hasPasswordsAccess else {
            fail(Self.accessibilityMessage)
            return false
        }
        return true
    }

    private func fail(_ message: String) {
        status = message
        NSSound.beep()
    }

    /// Replaces the list, keeps the same login selected, and saves it for the next launch.
    private func update(_ list: [Login], for source: Login.Source) {
        let current = selectedLogin
        let others = logins.filter { $0.source != source }
        logins = source == .apple ? list + others : others + list
        if let current, let index = results.firstIndex(of: current), index != selection { selection = index }
        guard persists, source == .apple else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(list).write(to: Self.cacheURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.cacheURL.path)
    }
}
