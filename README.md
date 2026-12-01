# SnelWachtwoord

Quick access to favorites from Apple Passwords and 1Password on macOS. This fork is based on [QuickPass by JK Creative Studios](https://github.com/jessekhach/QuickPass).

## Using the menu bar

1. Open the key icon in the menu bar.
2. Search for a login and click its star. Clear the search to see your favorites.
3. SnelWachtwoord stars an Apple login after saving its password in the local Keychain. Apple Passwords may ask you to unlock.
4. Click a favorite to copy its password. Right-click it to copy its username or email address.

Click the pencil next to a favorite to give it a local display name. Leave it blank to use its original title.

Search also picks up matching rows already visible in the unlocked Apple Passwords app. When a search has no Apple result, **Ververs Apple-zoeklijst** reloads the full Apple list. **Synchroniseer Apple-favorieten** updates the saved passwords. Copying a synchronized favorite works with Apple Passwords closed. SnelWachtwoord asks macOS to authenticate the first favorite password copy after starting or locking. In **Instellingen → Privacy**, **Lokale kopieën wissen** clears the Keychain copy while keeping your favorites pinned.

SnelWachtwoord checks for updated Apple passwords when you open favorites, when you hide Apple Passwords, and every minute while SnelWachtwoord is running. The check can update an existing copy when Apple Passwords is already unlocked and hidden and the matching login can be verified in its current All view. When a silent check cannot finish, the previous copy stays available.

Press ⌃⌥Space to open the full search panel. Actions such as editing or opening a login still use Apple Passwords, which handles its own unlocking.

## 1Password

1. Open 1Password from Applications. In **Settings → Developer**, enable **Integrate with other apps** under the 1Password SDKs.
2. Open SnelWachtwoord from Applications. In its **1Password** menu, choose **Koppel 1Password…**, enter the account name shown in the 1Password sidebar, and approve the prompt in 1Password.
3. Search by title, website, item UUID, or the last eight characters of the UUID. Choose **Bewaar via 1Password…** beside a login to store its local copy and add it to favorites in one action. Existing favorites found in the linked account keep their local display names.
4. Copying a favorite uses the stored password and username. Changes in 1Password arrive in the local copies when you choose **Laad inloggegevens en werk favorieten bij** or **Synchroniseer 1Password-favorieten**. These actions can require approval in 1Password. [1Password SDK authorization](https://www.1password.dev/sdks/desktop-app-integrations).

If an Apple favorite's login is absent from the Apple list, **Herstel via 1Password…** appears next to the favorite. Use it to choose a replacement from the linked account. The app verifies the saved username and keeps the local display name when the replacement succeeds.

## Fork changes (2026-11-24)

This fork adds menu bar favorites, removes automatic app updates and website icon downloads, and drops the browser automation permission. The local app has its own bundle identifier and its own cache directory. Building requires Xcode, XcodeGen and Go 1.24 or newer. The build makes a local app bundle without installing or launching it.

See [SECURITY.md](SECURITY.md) for details on local data and the clipboard. A macOS update that changes the Passwords interface may break this integration.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌃⌥Space | Open or close SnelWachtwoord |
| ↑ ↓ | Select a login |
| ⌘C | Copy username |
| ⇧⌘C | Copy password |
| ⌥⌘C | Copy verification code |
| → | Show login details (← to go back) |
| ⌘O | Open the website |
| ⌘↩ | Fill username and password in the previous app |
| ⌥⌘↩ | Fill the verification code in the previous app |
| ⇧⌘O | Open the login in Passwords |
| ⌘⌫ | Delete the login (in details, confirmed with Return) |
| ⌘N | New login |
| ⌘G | Generate a password |
| ⌘, | Settings |
| Esc | Close |

All shortcuts for opening SnelWachtwoord and copying fields can be changed in Settings.

## Building from source

Requires macOS 15 or later, Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an Apple Development signing identity.

```bash
git clone https://github.com/wouterhendriks/QuickPass.git
cd QuickPass
./build.sh
```

The script prints the path to the locally signed app. On first launch, grant it Accessibility access in System Settings and unlock Apple Passwords. Use the same certificate to sign each installed build so macOS can recognize the app's Accessibility grant and local Keychain access across updates. Ad hoc signing ties that identity to one build.

## License

SnelWachtwoord is released under the [GNU General Public License v3.0](LICENSE): you can use, change and share it, and any copy you share has to stay open source under the same license.

The passphrase generator uses [Remko Tronçon’s Dutch Diceware list](https://github.com/remko/password-generator/blob/master/lists/diceware/diceware-wordlist-nl.txt), derived from [Stichting OpenTaal’s word list](https://github.com/OpenTaal/opentaal-wordlist). The app bundles the original words in one-word-per-line format with the attribution and license in [the resource file](Resources/dutch_diceware.txt).
