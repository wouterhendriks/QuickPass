# Security Policy

## Reporting a vulnerability

Report security problems privately through the GitHub **Security** tab.

## Data handling

| Data | Where it lives |
| --- | --- |
| Apple login titles and usernames | Local list at `~/Library/Application Support/nl.webwerf.snelwachtwoord/logins.json`, read when you choose **Ververs Apple-zoeklijst** |
| Favorite logins (title and username) | `favorites.json` in the same folder |
| Favorite passwords | One item in the local login Keychain (service `nl.webwerf.snelwachtwoord`, account `favorites`), not synced through iCloud |
| Settings | `settings.json` in the same folder |
| Panel diagnostics | `~/Library/Logs/SnelWachtwoord/panel.log`: event names and app bundle IDs, never logins |

Starring an Apple login reads that one password through Passwords' own Reveal Password action and saves it locally before the star appears. A failed read keeps the previous copy. Removing a favorite deletes only its star and local copy; the login stays in Passwords.

Copying a favorite uses the local copy, with Passwords closed. The first copy after starting, locking the screen or sleeping requires Touch ID or the login password. Copied passwords stay on this Mac, are marked as concealed for compatible clipboard managers, and are cleared after 60 seconds if the clipboard still holds that copy. Other apps with clipboard access can read it while it is there.

## Network access

SnelWachtwoord has no network integration. Apple Passwords handles its own synchronization.
