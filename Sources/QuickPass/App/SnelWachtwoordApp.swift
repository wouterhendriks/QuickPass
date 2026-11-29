import AppKit

@main
enum SnelWachtwoordApp {
    static func main() {
        #if DEBUG
        if CommandLine.arguments.dropFirst().first == "--onepassword-fixture" {
            do {
                FileHandle.standardOutput.write(try Demo.respondAsOnePassword(to: Array(CommandLine.arguments.dropFirst(2))))
            } catch {
                exit(1)
            }
            return
        }
        #endif
        if OnePasswordCLI.terminalModeRequested {
            guard OnePasswordCLI.hasTerminal else {
                FileHandle.standardError.write(Data("Voer dit commando uit in een interactief Terminal-venster.\n".utf8))
                exit(1)
            }
            if let bundleID = Bundle.main.bundleIdentifier,
               NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0.processIdentifier != getpid() }) {
                print("Stop de geopende SnelWachtwoord-app en voer dit commando opnieuw uit.")
                return
            }
            print("SnelWachtwoord draait in deze Terminal-sessie.")
            print("Open SnelWachtwoord via het Dock en kies 1Password. De prompt komt terug zodra je SnelWachtwoord stopt.")
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(OnePasswordCLI.hasTerminal ? .regular : .accessory)
        app.run()
    }
}
