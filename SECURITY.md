# Security Policy

## Reporting a vulnerability

Report security problems privately through the GitHub **Security** tab.

## Data handling

| Data | Where it lives |
| --- | --- |
| Apple login titles and usernames | Local cache at `~/Library/Application Support/nl.webwerf.snelwachtwoord/logins.json` |
| 1Password login titles, website hosts and vault labels | App memory and, for pinned items, local preferences alongside their synced usernames |
| Favorite login references and usage counts | Local preferences |
| Synchronized favorite passwords | One local macOS Keychain item named SnelWachtwoord, accessible to the creating app through the keychain's access controls |
| Other retrieved passwords and verification codes | App memory and the clipboard when copied |
| New logins | Saved to Apple Passwords when requested |

Explicit Apple synchronization first tries to read the password directly from Passwords. On a failed reveal, it can use Apple's Copy Password command and restore the previous clipboard contents immediately after reading the result. Other processes may see that temporary clipboard content. Starring an Apple login reads just that login. Background refresh requires an already unlocked and hidden Passwords window. It uses only direct reveal for uniquely matched favorites with an existing local copy and disables Keychain prompts. A failed read of a matching Apple login preserves its previous local copy. The shared Keychain item does not sync through iCloud. Unpinning a favorite removes its local password, and **Lokale kopieën wissen** deletes the item. The first local password copy after app launch, manual lock, or screen lock requires macOS authentication.

For 1Password, the normal app uses a bundled signed helper with the official 1Password Go SDK and desktop app authorization. Connecting, loading the list, explicitly synchronizing, saving via 1Password and repairing via 1Password can contact 1Password. A new favorite gets its star after saving the password locally. Copying a favorite uses the stored credentials. The integration resolves only the two selected fields, username and password, by vault and item UUID in the linked account. It exchanges data over private pipes with a deadline. Closing SnelWachtwoord, locking it, or leaving the helper idle ends the helper process. 1Password handles authorization and can ask again after its session expires.

The SDK loads the library from the signed 1Password app in Applications. SnelWachtwoord verifies the library's developer signature before starting the helper, with a restricted environment that excludes alternate library search paths. The helper has a library-validation exception for this separately signed SDK library. The main app retains library validation. The legacy Terminal mode invokes the signed CLI with caching disabled, also through a restricted environment.

Copied login fields stay on the current Mac. Copied passwords and codes are marked as concealed for compatible clipboard managers, and clear from the clipboard after 60 seconds by default if the clipboard still contains that copy. Other apps with clipboard access can read it while it is there.

SnelWachtwoord can fill a login into the previous app when requested with a keyboard shortcut. Saving a new login uses Apple Passwords' New Password form. The app uses the macOS clipboard to fill its password field and then restores the earlier clipboard contents.

## Network access

SnelWachtwoord has no direct network integration. Opening a login's website opens the site in the default browser. Apple Passwords and 1Password handle their own synchronization separately.

### Service-account experiment

An isolated test on 2026-11-29 used the official 1Password Go SDK with a temporary read-only service account scoped to a single vault containing one fictional login. After the 1Password desktop process exited, copying the favorite still returned the original local value. The first scheduled request fetched the new value, and the next copy returned it from the separate test keychain without a 1Password prompt. The desktop integration in the app remains the path for the built-in Employee, Private, and Personal vaults. [1Password service-account limits](https://www.1password.dev/service-accounts/get-started).
