import Foundation

struct OnePasswordID: Codable, Hashable {
    /// CLI pins keep their original account key when linked to the desktop integration.
    let account: String
    let vault: String
    let item: String

    var itemSuffix: Substring { item.suffix(8) }

    func sameVaultItem(as other: OnePasswordID?) -> Bool { vault == other?.vault && item == other?.item }
}

/// One saved login. Holds no secrets.
struct Login: Codable, Hashable {
    enum Source { case apple, onePassword }

    let title: String
    var username: String
    /// Row position in Passwords' "All" list when it was read. A lookup hint, not part of identity.
    var index: Int
    var hasCode: Bool
    /// Passwords can hold several logins with the same title and username. They sit together in
    /// the list, and this counts which one it is from the top of that run, 0 for the first.
    var copy = 0
    var onePassword: OnePasswordID?
    var onePasswordLocation: String?
    var onePasswordWebsiteHost: String?
    var onePasswordDesktopAccount: String?
    var applePreview = false
    /// Local to the saved pin.
    var favoriteName: String?

    var source: Source { onePassword == nil ? .apple : .onePassword }
    var mayHaveCode: Bool { hasCode || applePreview }

    var onePasswordLabel: String? {
        guard onePassword != nil else { return nil }
        return ["1Password", onePasswordWebsiteHost, onePasswordLocation].compactMap { $0 }.joined(separator: " · ")
    }

    static func == (a: Login, b: Login) -> Bool {
        if a.onePassword != nil || b.onePassword != nil { return a.onePassword == b.onePassword }
        return a.sameName(as: b) && a.copy == b.copy
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(source)
        if let onePassword { hasher.combine(onePassword); return }
        hasher.combine(title)
        hasher.combine(username)
        hasher.combine(copy)
    }

    func sameName(as other: Login) -> Bool { source == other.source && title == other.title && username == other.username }

    func uniqueAppleRow(in logins: [Login]) -> Int? {
        var match: Int?
        for (index, login) in logins.enumerated() {
            // An incomplete row can conceal a second copy of the same login.
            guard !login.title.isEmpty else { return nil }
            if sameName(as: login) {
                guard match == nil else { return nil }
                match = index
            }
        }
        return match
    }

    static func favorites(in logins: [Login], pinned: Set<Login>) -> [Login] {
        // Passwords has no stable ID for rows with identical titles and usernames.
        logins.filter { login in
            guard pinned.contains(login) else { return false }
            if login.source == .onePassword { return true }
            return login.copy == 0 && !logins.contains { $0.copy != login.copy && $0.sameName(as: login) }
        }
    }

    /// Stable key for storing per-login data such as usage counts.
    var key: String {
        if let onePassword { return "1Password/\(onePassword.account)/\(onePassword.vault)/\(onePassword.item)" }
        return copy == 0 ? "\(title)\n\(username)" : "\(title)\n\(username)\n\(copy)"
    }
}

extension Login {
    /// Existing Apple favorites and Keychain snapshots have no 1Password fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(title: try c.decode(String.self, forKey: .title), username: try c.decode(String.self, forKey: .username),
                  index: try c.decode(Int.self, forKey: .index), hasCode: try c.decode(Bool.self, forKey: .hasCode),
                  copy: try c.decodeIfPresent(Int.self, forKey: .copy) ?? 0,
                  onePassword: try c.decodeIfPresent(OnePasswordID.self, forKey: .onePassword),
                  onePasswordLocation: try c.decodeIfPresent(String.self, forKey: .onePasswordLocation),
                  onePasswordWebsiteHost: try c.decodeIfPresent(String.self, forKey: .onePasswordWebsiteHost),
                  onePasswordDesktopAccount: try c.decodeIfPresent(String.self, forKey: .onePasswordDesktopAccount),
                  applePreview: try c.decodeIfPresent(Bool.self, forKey: .applePreview) ?? false,
                  favoriteName: try c.decodeIfPresent(String.self, forKey: .favoriteName))
    }
}

/// The parts of a login QuickPass can show or copy.
///
/// Raw values are the AXMenuItemCmdModifiers of the matching Copy command in Passwords' Edit menu
/// (⇧⌘C, ⌥⌘C, ⌃⌘C, ⇧⌥⌘C), which is how the bridge finds those commands in any language.
enum Field: Int, CaseIterable {
    case username = 1
    case password = 2
    case code = 4
    case website = 3
}

/// A row in the detail view: a field to copy, or an action to run.
enum DetailItem: Hashable {
    case field(Field)
    case fill
    case fillCode
    case openInPasswords
    case delete
}

/// What the new-login form holds.
struct NewLogin {
    /// The name Passwords lists it under. Passwords falls back to the website when it's empty.
    var title: String
    var website: String
    var username = ""
    var password: String
}
