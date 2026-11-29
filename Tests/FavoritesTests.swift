/* swiftc Sources/QuickPass/Passwords/Login.swift Tests/FavoritesTests.swift -o /tmp/quickpass-favorites-tests && /tmp/quickpass-favorites-tests */
import Foundation

@main
struct FavoritesTests {
    static func main() throws {
        let pinned = Login(title: "Example", username: "alice@example.com", index: 8, hasCode: false)
        let other = Login(title: "Example", username: "bob@example.com", index: 2, hasCode: false)
        var moved = pinned
        moved.index = 3
        moved.hasCode = true
        assert(Login.favorites(in: [other, moved], pinned: [pinned]).map(\.index) == [3])
        assert(Login.favorites(in: [other], pinned: [pinned]).isEmpty)

        var duplicate = moved
        duplicate.copy = 1
        assert(Login.favorites(in: [moved, other, duplicate], pinned: [pinned]).isEmpty)
        assert(pinned.uniqueAppleRow(in: [other, moved]) == 1)
        assert(pinned.uniqueAppleRow(in: [moved, other, duplicate]) == nil,
               "A filtered result cannot distinguish identical rows after clearing the filter")
        let unreadable = Login(title: "", username: "", index: 0, hasCode: false)
        assert(pinned.uniqueAppleRow(in: [unreadable, moved]) == nil, "An unreadable row might hide a duplicate")

        let encoded = try JSONEncoder().encode(Set([pinned, other]))
        let decoded = try JSONDecoder().decode(Set<Login>.self, from: encoded)
        assert(Login.favorites(in: [other, moved], pinned: decoded).map(\.index) == [2, 3])

        let onePassword = try JSONDecoder().decode(Login.self, from: Data("""
            {"title":"Example","username":"alice@example.com","index":0,"hasCode":false,
             "onePassword":{"account":"account","vault":"vault","item":"item"}}
            """.utf8))
        assert(Set([pinned, onePassword]).count == 2, "An Apple login and a 1Password login must have separate identities")
        let renamed = Login(title: "New title", username: "new@example.com", index: 0, hasCode: false,
                            onePassword: onePassword.onePassword)
        let differentVault = Login(title: "Example", username: "alice@example.com", index: 0, hasCode: false,
                                   onePassword: OnePasswordID(account: "account", vault: "other", item: "item"))
        let otherAccount = Login(title: "Example", username: "alice@example.com", index: 0, hasCode: false,
                                 onePassword: OnePasswordID(account: "second", vault: "vault", item: "item"))
        assert(renamed == onePassword && renamed.key == onePassword.key)
        assert(Set([pinned, onePassword, differentVault, otherAccount]).count == 4)
        assert(Login.favorites(in: [moved, duplicate, renamed], pinned: [pinned, onePassword]) == [renamed])

        var named = pinned
        named.favoriteName = "Work email"
        let savedPins = try JSONEncoder().encode([named, onePassword])
        let restoredPins = try JSONDecoder().decode([Login].self, from: savedPins)
        assert(restoredPins[0].favoriteName == "Work email" && restoredPins[0] == pinned && restoredPins[0].title == pinned.title)
        assert(restoredPins[1].favoriteName == nil && onePassword.favoriteName == nil)
    }
}
