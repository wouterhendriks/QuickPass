import Foundation
import Security

struct OnePasswordCLI {
    var run: ([String]) throws -> Data = Self.runFromTerminal

    private struct Account: Decodable {
        let userID: String
        let url: String

        enum CodingKeys: String, CodingKey {
            case userID = "user_uuid"
            case url
        }
    }

    struct Item: Decodable {
        struct Vault: Decodable {
            let id: String
            let name: String
        }

        struct Website: Decodable {
            let href: String?
            let primary: Bool?

            var host: String? {
                guard let address = href?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty,
                      let url = URLComponents(string: address.contains("://") ? address : "https://\(address)"),
                      let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                      let host = url.host, !host.isEmpty else { return nil }
                return host.lowercased()
            }
        }

        let id: String
        let title: String
        let vault: Vault
        let category: String
        let urls: [Website]?

        var websiteHost: String? {
            let websites = urls ?? []
            return websites.first { $0.primary == true }?.host ?? websites.lazy.compactMap(\.host).first
        }
    }

    private struct ItemField: Decodable {
        let id: String
        let type: String
        let value: String?
    }

    private struct ItemFields: Decodable {
        let fields: [ItemField]
    }

    func loadLogins() throws -> [Login] {
        let accounts = try decode([Account].self, from: run(["account", "list", "--format=json"]))
        guard !accounts.isEmpty else { throw OnePasswordError.noAccounts }
        let logins = try accounts.flatMap { account in
            try Self.checkIDs([account.userID])
            let items = try decode([Item].self, from: run([
                "item", "list", "--categories=Login", "--account=\(account.userID)", "--format=json",
            ]))
            return try Self.logins(from: items, accountID: account.userID, location: account.url)
        }
        var seen = Set<Login>()
        return Self.labelDuplicates(logins.filter { seen.insert($0).inserted })
    }

    static func logins(from items: [Item], accountID: String, location: String) throws -> [Login] {
        var seen = Set<OnePasswordID>()
        return try items.filter { $0.category == "LOGIN" }.compactMap { item -> Login? in
            try checkIDs([item.id, item.vault.id])
            let id = OnePasswordID(account: accountID, vault: item.vault.id, item: item.id)
            guard seen.insert(id).inserted else { return nil }
            return Login(title: item.title, username: "", index: 0, hasCode: false,
                         onePassword: id, onePasswordLocation: "\(item.vault.name) · \(location)",
                         onePasswordWebsiteHost: item.websiteHost)
        }
    }

    static func labelDuplicates(_ logins: [Login]) -> [Login] {
        let groups = Dictionary(grouping: logins, by: { [$0.title, $0.onePasswordLocation ?? ""] })
        return logins.map { login in
            guard let id = login.onePassword, let location = login.onePasswordLocation,
                  (groups[[login.title, location]]?.count ?? 0) > 1 else { return login }
            var labeled = login
            labeled.onePasswordLocation = "\(location) · \(id.itemSuffix)"
            return labeled
        }
    }

    func credentials(for id: OnePasswordID) throws -> (username: String, password: String) {
        try Self.checkIDs([id.account, id.vault, id.item])
        let data = try run([
            "item", "get", id.item, "--vault=\(id.vault)", "--account=\(id.account)",
            "--fields=username,password", "--reveal", "--format=json",
        ])
        let fields = try (try? JSONDecoder().decode([ItemField].self, from: data))
            ?? decode(ItemFields.self, from: data).fields
        let passwords = fields.filter { $0.id == "password" && $0.type == "CONCEALED" }
        guard passwords.count == 1, let password = passwords.first?.value, !password.isEmpty else {
            throw OnePasswordError.missingPassword
        }
        let username = fields.first { $0.id == "username" && ($0.type == "STRING" || $0.type == "EMAIL") }?.value ?? ""
        return (username, password)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw OnePasswordError.invalidResponse }
    }

    private static func checkIDs(_ ids: [String]) throws {
        guard ids.allSatisfy({ id in
            !id.isEmpty && id.utf8.count <= 64 && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }
        }) else { throw OnePasswordError.invalidResponse }
    }

    static var terminalModeRequested: Bool { CommandLine.arguments.contains("--1password") }
    static var hasTerminal: Bool { terminalModeRequested && isatty(STDIN_FILENO) == 1 }

    static var terminalCommand: String? {
        Bundle.main.executableURL.map { "'\($0.path.replacingOccurrences(of: "'", with: "'\\''"))' --1password" }
    }

    private static func runFromTerminal(_ arguments: [String]) throws -> Data {
        let paths = ["/opt/homebrew/bin/op", "/usr/local/bin/op"]
        guard paths.contains(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw OnePasswordError.missingCLI
        }
        guard hasTerminal else { throw OnePasswordError.terminalRequired }
        guard let path = paths.first(where: isSignedCLI) else { throw OnePasswordError.untrustedCLI }
        return try run(executable: URL(fileURLWithPath: path).resolvingSymlinksInPath(), arguments: arguments)
    }

    private static func isSignedCLI(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let requirementText = #"identifier "com.1password.op" and anchor apple generic and certificate leaf[subject.OU] = "2BUA8C4S2C""#
        var requirement: SecRequirement?
        var code: SecStaticCode?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let requirement, let code else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func run(executable: URL, arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments + ["--cache=false"]
        // Keep the Terminal tty for desktop approval and allow only the desktop integration.
        process.standardInput = FileHandle.standardInput
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "OP_BIOMETRIC_UNLOCK_ENABLED": "true",
        ]
        do { try process.run() }
        catch { throw OnePasswordError.requestFailed }

        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer {
            timeout.cancel()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let reader = output.fileHandleForReading
        var data = Data()
        do {
            while let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= 16 * 1024 * 1024 else { throw OnePasswordError.invalidResponse }
            }
        } catch let error as OnePasswordError {
            throw error
        } catch {
            throw OnePasswordError.requestFailed
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw OnePasswordError.requestFailed
        }
        return data
    }
}

enum OnePasswordError: LocalizedError {
    case missingCLI, untrustedCLI, terminalRequired, noAccounts, requestFailed, invalidResponse, missingPassword
    case desktopAccess, missingDesktopHelper, untrustedDesktop, usernameMismatch

    var errorDescription: String? {
        switch self {
        case .missingCLI: "Installeer de 1Password CLI om 1Password te gebruiken."
        case .untrustedCLI: "De handtekening van de 1Password CLI kon niet worden gecontroleerd."
        case .terminalRequired: "Stop SnelWachtwoord en start het via Terminal. Het startcommando staat in het 1Password-menu."
        case .noAccounts: "Open 1Password, voeg een account toe en schakel Integrate with 1Password CLI in."
        case .requestFailed: "De aanvraag aan 1Password is geannuleerd of mislukt. Controleer in 1Password onder Settings → Developer of Integrate with 1Password CLI aanstaat."
        case .invalidResponse: "SnelWachtwoord kon het antwoord van 1Password niet lezen."
        case .missingPassword: "Een geselecteerd 1Password-item heeft geen wachtwoord. Controleer je favorieten."
        case .desktopAccess: "1Password gaf geen toegang. Controleer je accountnaam en Integrate with other apps in 1Password."
        case .missingDesktopHelper: "De 1Password-koppeling ontbreekt in deze versie van SnelWachtwoord."
        case .untrustedDesktop: "SnelWachtwoord kan de 1Password-installatie in Applications niet verifiëren."
        case .usernameMismatch: "Deze 1Password-login heeft een andere gebruikersnaam. De favoriet is niet gewijzigd."
        }
    }
}
