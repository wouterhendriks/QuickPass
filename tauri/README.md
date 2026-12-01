# SnelWachtwoord Proef (Tauri 2 + React)

A small menu bar app next to the Swift SnelWachtwoord, to prove the daily Apple favorite flow on Tauri 2, React and Rust before any migration. It has its own name, bundle ID (`nl.webwerf.snelwachtwoord.proef`), shortcut (⌃⌥⇧Space, the Swift app keeps ⌃⌥Space), Keychain item (service `nl.webwerf.snelwachtwoord.proef`) and data folder (`~/Library/Application Support/nl.webwerf.snelwachtwoord.proef`). It never reads or changes the Swift app's favorites.

## Commands

```bash
pnpm --dir tauri test                                    # React panel tests (vitest, jsdom)
pnpm --dir tauri test:rust                               # Favorite rules (Rust)
pnpm --dir tauri build                                   # tsc + vite build
tauri/scripts/install.sh                                 # Signed build, installed as an update on /Applications/SnelWachtwoord Proef.app
```

`install.sh` signs every build with the same Apple Development identity and prints the designated requirement, which names the bundle ID and certificate, not the build's hashes. Rust is pinned to 1.99 in `rust-toolchain.toml`, which cargo only finds from inside `tauri/` (Tauri 2.13 needs 1.92 or newer).

## What it does

1. Press ⌃⌥⇧Space in any app, or click the menu bar icon, and the panel shows your favorites. Right-click the menu bar icon for the app window and Stop. The app window (Dock icon, ⌘Tab, or **Open SnelWachtwoord Proef…** in the menu bar icon's right-click menu) offers the same search and favorites and stays open; closing it keeps the app in the menu bar. **Toon Dock-icoon** in the window turns the Dock icon off or on (on by default).
2. **Ververs Apple-zoeklijst** reads titles and usernames from Apple Passwords (it may ask for Touch ID). Typing only searches that saved list and leaves Passwords alone. Like Apple Passwords, every word has to occur in the title or the username, ignoring case and accents.
3. Click the star next to a login. The app reads that one login's password through Passwords' own Reveal Password, saves it in the login Keychain, and only then fills the star and shows a confirmation. The panel comes back with the same search unless you clicked another app meanwhile.
4. Click a favorite to copy its password from the local copy, with Passwords closed. The first copy after starting, locking the screen or sleeping asks for Touch ID or your login password. The clipboard stays on this Mac, is marked concealed, and is cleared after 60 seconds. Right-click a favorite to copy its username instead (no authentication, not cleared).
5. Click a filled star to remove a favorite. The dialog names it and says the login stays in Passwords. Cancel keeps star and copy; removing drops only the star and the local copy.

## Code

- `src-tauri/src/favorites.rs`: the rules (star after save, failed read keeps the old copy, remove touches only local data), with tests
- `src-tauri/src/apple.rs`: Apple Passwords through Accessibility, ported from `Sources/QuickPass/Passwords/PasswordsApp.swift`
- `src-tauri/src/ax.rs`, `mac.rs`: Accessibility, AppKit, LocalAuthentication and clipboard calls
- `src-tauri/src/store.rs`: Keychain item and JSON files
- `src-tauri/src/lib.rs`: panel, app window, Dock icon, shortcut, menu bar icon and commands
- `src-tauri/src/settings.rs`: the Dock icon setting, with tests
- `src/App.tsx`: the panel, with `src/App.test.tsx`

Panel decisions (show, hide, blur, clicks in other apps, action durations; never logins) go to `~/Library/Logs/SnelWachtwoord Proef/panel.log`.

Not ported yet: 1Password, silent background refresh of Apple copies, details view, new logins, the generator and settings. The Swift app remains the daily app.
