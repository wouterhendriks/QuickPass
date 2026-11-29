import CryptoKit
import Foundation
import Security

final class OnePasswordDesktop {
    struct Request: Encodable {
        let operation: String
        let account: String
        var vault: String? = nil
        var item: String? = nil
    }

    struct Credentials: Decodable {
        let username: String
        let password: String
    }

    private struct Response<Value: Decodable>: Decodable {
        let data: Value?
        let error: String?
    }

    private struct Session {
        let account: String
        let process: Process
        let input: FileHandle
        let output: FileHandle
    }

    private let fixtureExchange: ((Request) throws -> Data)?
    private let lock = NSLock()
    private var session: Session?
    private var idleToken: UUID?

    init(exchange: ((Request) throws -> Data)? = nil) {
        fixtureExchange = exchange
    }

    func loadLogins(account: String) throws -> [Login] {
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        let items: [OnePasswordCLI.Item] = try send(Request(operation: "list", account: account))
        return try OnePasswordCLI.labelDuplicates(OnePasswordCLI.logins(from: items, accountID: digest, location: account))
    }

    func credentials(account: String, id: OnePasswordID) throws -> Credentials {
        try send(Request(operation: "get", account: account, vault: id.vault, item: id.item))
    }

    func stop() {
        lock.withLock { stopSession() }
    }

    private func send<Value: Decodable>(_ request: Request) throws -> Value {
        let decoder = JSONDecoder()
        if let fixtureExchange { return try decoder.decode(Value.self, from: fixtureExchange(request)) }
        let running = try lock.withLock {
            idleToken = nil
            if let session, session.account == request.account, session.process.isRunning { return session }
            stopSession()
            let opened = try start(account: request.account)
            session = opened
            return opened
        }
        let timeout = DispatchWorkItem { [weak self] in self?.stop(process: running.process) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }

        let answer: Response<Value>
        do {
            var line = try JSONEncoder().encode(request)
            line.append(10)
            try running.input.write(contentsOf: line)
            var received = Data()
            // Each request has exactly one JSON line and keeps the pipe open for the next request.
            while received.last != 10 {
                let chunk = running.output.availableData
                guard !chunk.isEmpty else { throw OnePasswordError.desktopAccess }
                received.append(chunk)
                guard received.count <= 16 * 1024 * 1024 else { throw OnePasswordError.invalidResponse }
            }
            answer = try decoder.decode(Response<Value>.self, from: received)
        } catch {
            stop(process: running.process)
            throw (error as? OnePasswordError) ?? OnePasswordError.invalidResponse
        }
        keepUntilIdle(process: running.process)
        if let data = answer.data, answer.error == nil { return data }
        switch answer.error {
        case "missingPassword": throw OnePasswordError.missingPassword
        case "authorization", "requestFailed":
            stop(process: running.process)
            throw OnePasswordError.desktopAccess
        default: throw OnePasswordError.invalidResponse
        }
    }

    private func keepUntilIdle(process: Process) {
        let token = UUID()
        lock.withLock { if session?.process === process { idleToken = token } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 9 * 60) { [weak self] in
            guard let self else { return }
            self.lock.withLock { if self.idleToken == token { self.stopSession() } }
        }
    }

    private func stop(process: Process) {
        lock.withLock { if session?.process === process { stopSession() } }
    }

    private func stopSession() {
        if let process = session?.process, process.isRunning { process.terminate() }
        session = nil
        idleToken = nil
    }

    private func start(account: String) throws -> Session {
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "SnelWachtwoord 1Password") else {
            throw OnePasswordError.missingDesktopHelper
        }
        let library = URL(fileURLWithPath: "/Applications/1Password.app/Contents/Frameworks/libop_sdk_ipc_client.dylib")
        var requirement: SecRequirement?
        var code: SecStaticCode?
        let signature = #"identifier "libop_sdk_ipc_client" and anchor apple generic and certificate leaf[subject.OU] = "2BUA8C4S2C""#
        guard SecRequirementCreateWithString(signature as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(library as CFURL, [], &code) == errSecSuccess,
              let requirement, let code, SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else {
            throw OnePasswordError.untrustedDesktop
        }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw OnePasswordError.missingDesktopHelper
        }
        process.executableURL = helper
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Select only the verified system-wide installation, even if it disappears before dlopen.
        process.environment = ["HOME": "/var/empty"]
        do { try process.run() }
        catch { throw OnePasswordError.missingDesktopHelper }
        return Session(account: account, process: process, input: input.fileHandleForWriting, output: output.fileHandleForReading)
    }
}
