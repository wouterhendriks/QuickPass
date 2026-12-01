import SwiftUI

struct SearchView: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var preferences: Preferences
    /// Runs a detail view row: Return or a double-click.
    let activate: (DetailItem) -> Void
    let synchronize: () -> Void
    let refreshAppleSearch: () -> Void
    let toggleFavorite: (Login) -> Void
    let copyFavorite: (Field, Login) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if model.newLogin != nil {
                NewLoginView(model: model, preferences: preferences)
                statusLine
            } else if model.generatedPassword != nil {
                GeneratorView(model: model, preferences: preferences)
            } else {
                searchField
                statusLine
                if model.detail, let login = model.selectedLogin {
                    DetailView(model: model, preferences: preferences, login: login, activate: activate)
                } else {
                    ResultsList(model: model, preferences: preferences, toggleFavorite: toggleFavorite,
                                copyFavorite: copyFavorite, repairFavorite: repairAppleFavorite)
                }
            }
        }
        .frame(width: 640)
        .modifier(CardBackground())
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .padding(.horizontal, SearchPanel.cardSide)
        .padding(.top, SearchPanel.cardTop)
        .onAppear { focused = true }
        .onChange(of: model.opens) { _, _ in focused = true }
        .onChange(of: model.newLogin == nil) { _, closed in if closed { focused = true } }
        .onChange(of: model.generatedPassword == nil) { _, closed in if closed { focused = true } }
    }

    private var searchField: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Zoek inloggegevens", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 22))
                .focused($focused)
                .help("Zoek op titel, gebruikersnaam, website of UUID.")
            if !model.detail, model.showsFavorites {
                Button("Synchroniseer Apple-favorieten", action: synchronize)
                    .buttonStyle(.bordered)
                    .disabled(model.busy)
            } else if !model.detail, !model.results.contains(where: { $0.source == .apple }) {
                Button("Ververs Apple-zoeklijst", action: refreshAppleSearch)
                    .buttonStyle(.bordered)
                    .disabled(model.busy)
                    .accessibilityIdentifier("refresh-apple-search")
            }
            if !model.detail {
                Menu("1Password") {
                    Button(model.onePasswordAccount == nil ? "Koppel 1Password…" : "Wijzig 1Password-account…") {
                        connectOnePassword()
                    }
                    .accessibilityIdentifier("onepassword-connect")
                    if model.onePasswordAccount != nil || OnePasswordCLI.hasTerminal {
                        Button("Laad inloggegevens en werk favorieten bij") { model.loadOnePasswordLogins() }
                            .accessibilityIdentifier("onepassword-load")
                        Button("Synchroniseer 1Password-favorieten") { model.synchronizeOnePasswordFavorites() }
                            .accessibilityIdentifier("onepassword-sync")
                    }
                }
                .fixedSize()
                .disabled(model.busy)
                .accessibilityIdentifier("onepassword-menu")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
        .overlay(alignment: .bottom) { LoadingBar(active: model.busy) }
    }

    private func connectOnePassword() {
        let alert = NSAlert()
        alert.messageText = "Koppel 1Password"
        alert.informativeText = "Schakel in 1Password bij Settings → Developer de optie Integrate with other apps in. Vul hieronder de accountnaam in die linksboven in 1Password staat."
        alert.addButton(withTitle: "Koppel")
        alert.addButton(withTitle: "Annuleer")
        let input = NSTextField(string: model.onePasswordAccount ?? "")
        input.placeholderString = "Accountnaam"
        input.setAccessibilityLabel("Accountnaam")
        input.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        if alert.runModal() == .alertFirstButtonReturn { model.connectOnePassword(account: input.stringValue) }
    }

    @ViewBuilder private var statusLine: some View {
        if let status = model.status {
            HStack(spacing: 8) {
                Text(status)
                    .foregroundStyle(.secondary)
                if status == SearchModel.accessibilityMessage {
                    Link("Open Toegankelijkheid", destination: PasswordsApp.accessibilitySettingsURL)
                        .accessibilityIdentifier("open-accessibility-settings")
                }
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    private func repairAppleFavorite(_ login: Login) {
        model.onePasswordReplacements(for: login) { choices in
            let alert = NSAlert()
            alert.messageText = "Herstel \(model.favoriteName(for: login) ?? login.title)"
            alert.informativeText = "Kies de bijbehorende login uit 1Password."
            alert.addButton(withTitle: "Herstel favoriet")
            alert.addButton(withTitle: "Annuleer")
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 430, height: 26))
            picker.addItem(withTitle: "Kies een login")
            for choice in choices {
                picker.addItem(withTitle: [choice.title, choice.onePasswordLabel].compactMap { $0 }.joined(separator: " · "))
            }
            if choices.count == 1 { picker.selectItem(at: 1) }
            picker.setAccessibilityLabel("1Password-login")
            alert.accessoryView = picker
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn,
                  choices.indices.contains(picker.indexOfSelectedItem - 1) else { return }
            model.replaceAppleFavorite(login, with: choices[picker.indexOfSelectedItem - 1])
        }
    }
}

/// Liquid Glass needs macOS 26.
private struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 22))
        } else {
            content.background(.regularMaterial, in: .rect(cornerRadius: 22))
        }
    }
}

private struct ResultsList: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var preferences: Preferences
    let toggleFavorite: (Login) -> Void
    let copyFavorite: (Field, Login) -> Void
    let repairFavorite: (Login) -> Void
    private let rowHeight: CGFloat = 50
    private let maxVisibleRows = 7

    private let createRowHeight: CGFloat = 46

    var body: some View {
        let results = model.results
        let showOnlyFavorites = model.showsFavorites
        let hasFooter = !showOnlyFavorites || results.isEmpty
        Divider().padding(.horizontal, 12)
        if showOnlyFavorites {
            Text("Favorieten")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 10)
        }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.offset) { index, login in
                        resultRow(login, at: index)
                            .frame(height: rowHeight)
                            .id(index)
                    }
                    if !results.isEmpty && hasFooter {
                        Divider().padding(.horizontal, 6).padding(.vertical, 4)
                    }
                    if showOnlyFavorites {
                        if results.isEmpty {
                            Text(model.logins.isEmpty
                                 ? "Synchroniseer om je inloggegevens te laden."
                                 : "Zoek inloggegevens en klik op de ster om ze hier toe te voegen.")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .frame(height: createRowHeight)
                        }
                    } else {
                        CreateRow(query: model.query, selected: model.isOnCreateRow)
                            .frame(height: createRowHeight)
                            // Its own kind of id: sharing the rows' numbers made SwiftUI mix it up with a
                            // row whenever the number of results changed.
                            .id(Self.createRowID)
                            .onTapGesture { model.selection = results.count }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.never)
            .frame(height: CGFloat(min(results.count, maxVisibleRows)) * rowHeight
                + (hasFooter ? createRowHeight : 0) + (!results.isEmpty && hasFooter ? 21 : 12))
            .onAppear { proxy.scrollTo(scrollID(model.selection, of: results)) }
            .onChange(of: model.selection) { _, index in proxy.scrollTo(scrollID(index, of: results)) }
            // A shorter list keeps the old scroll position, which can leave the results above the
            // visible area. Back to the top on every new search.
            .onChange(of: model.query) { _, _ in
                DispatchQueue.main.async { proxy.scrollTo(0, anchor: .top) }
            }
            .onChange(of: model.opens) { _, _ in proxy.scrollTo(scrollID(model.selection, of: results)) }
        }
    }

    private func resultRow(_ login: Login, at index: Int) -> some View {
        let row = LoginRow(login: login, selected: index == model.selection,
                           copied: model.copied[login] ?? [], preferences: preferences)
        let pinned = model.favorites.contains(login)
        let pinLabel = pinned ? "Uit favorieten verwijderen" : "Aan favorieten toevoegen"
        return HStack(spacing: 0) {
            if model.showsFavorites {
                FavoriteButton(login: login, index: index, name: model.favoriteName(for: login),
                               copy: { copyFavorite($0, login) }, rename: { editFavoriteName(login) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)
                    .background(RoundedRectangle(cornerRadius: 10)
                        .fill(index == model.selection ? Color.accentColor.opacity(0.22) : .clear))
                if model.canRepairAppleFavorite(login) {
                    Button("Herstel via 1Password…") { repairFavorite(login) }
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .padding(.leading, 6)
                        .disabled(model.busy)
                        .accessibilityIdentifier("favorite-repair-\(index)")
                }
                Button { editFavoriteName(login) } label: {
                    Image(systemName: "pencil")
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(model.busy)
                .help("Naam wijzigen")
                .accessibilityLabel("Naam wijzigen")
                .accessibilityIdentifier("favorite-rename-\(index)")
            } else {
                row.onTapGesture { model.selection = index }
            }
            if !pinned, login.source == .onePassword, model.canFavorite(login) {
                Button("Bewaar via 1Password…") { toggleFavorite(login) }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .disabled(model.busy)
                    .help("Sla dit wachtwoord lokaal op. 1Password kan om toestemming vragen.")
                    .accessibilityIdentifier("favorite-save-onepassword-\(index)")
            } else if pinned || model.canFavorite(login) {
                Button { toggleFavorite(login) } label: {
                    Image(systemName: pinned ? "star.fill" : "star")
                        .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(model.busy)
                .help(pinned ? "Klik om te verwijderen. Rechtsklik om de naam te wijzigen." : pinLabel)
                .accessibilityLabel(pinLabel)
                .accessibilityIdentifier("favorite-toggle-\(index)")
                .contextMenu {
                    if pinned {
                        Button("Naam wijzigen…") { editFavoriteName(login) }
                    }
                }
            }
        }
    }

    private func editFavoriteName(_ login: Login) {
        guard !model.busy, model.favorites.contains(login), NSApp.modalWindow == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Naam van favoriet"
        alert.informativeText = "Laat het veld leeg om de oorspronkelijke titel te gebruiken."
        alert.addButton(withTitle: "Bewaar")
        alert.addButton(withTitle: "Annuleer")
        let input = NSTextField(string: model.favoriteName(for: login) ?? "")
        input.placeholderString = login.title
        input.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        input.setAccessibilityLabel("Eigen naam")
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        if alert.runModal() == .alertFirstButtonReturn {
            model.setFavoriteName(input.stringValue, for: login)
        }
    }

    private static let createRowID = "create"

    private func scrollID(_ index: Int, of results: [Login]) -> AnyHashable {
        index < results.count ? AnyHashable(index) : AnyHashable(Self.createRowID)
    }
}

private struct FavoriteButton: NSViewRepresentable {
    private static let copyHelp = "Klik voor wachtwoord. Rechtsklik voor gebruikersnaam."

    let login: Login
    let index: Int
    let name: String?
    let copy: (Field) -> Void
    let rename: () -> Void

    func makeNSView(context: Context) -> CopyButton {
        let button = CopyButton()
        button.isBordered = false
        button.alignment = .left
        button.cell?.lineBreakMode = .byTruncatingTail
        button.target = button
        button.action = #selector(CopyButton.copyPassword)
        button.setAccessibilityHelp(Self.copyHelp)
        button.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Gebruikersnaam kopiëren") { [weak button] in
                guard let button else { return false }
                button.copy?(.username)
                return true
            },
            NSAccessibilityCustomAction(name: "Naam wijzigen") { [weak button] in
                guard let rename = button?.rename else { return false }
                rename()
                return true
            },
        ])
        return button
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CopyButton, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: proposal.height ?? nsView.intrinsicContentSize.height)
    }

    func updateNSView(_ button: CopyButton, context: Context) {
        let showsUsername = !login.username.isEmpty
            && login.title.caseInsensitiveCompare(login.username) != .orderedSame
            && !login.title.localizedCaseInsensitiveContains("(\(login.username))")
        let originalTitle = showsUsername ? "\(login.title) · \(login.username)" : login.title
        button.title = name ?? originalTitle
        button.toolTip = [originalTitle, login.onePasswordLabel, Self.copyHelp].compactMap { $0 }.joined(separator: "\n")
        button.setAccessibilityIdentifier("favorite-copy-\(index)")
        button.copy = copy
        button.rename = rename
    }

    final class CopyButton: NSButton {
        var copy: ((Field) -> Void)?
        var rename: (() -> Void)?

        @objc func copyPassword() { copy?(.password) }

        override func rightMouseDown(with event: NSEvent) {}

        override func rightMouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { copy?(.username) }
        }
    }
}

/// The last row of every list: start a new login, named after the search when there is one.
private struct CreateRow: View {
    let query: String
    let selected: Bool

    var body: some View {
        let name = query.trimmingCharacters(in: .whitespaces)
        HStack(spacing: 12) {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 30)
            Text(name.isEmpty ? "Nieuwe inloggegevens toevoegen" : "Inloggegevens toevoegen voor “\(name)”")
                .font(.system(size: 14))
                .lineLimit(1)
            Spacer(minLength: 8)
            Chip(icon: "plus", label: "⌘N")
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.22) : .clear))
        .contentShape(Rectangle())
    }
}

private struct LoginRow: View {
    let login: Login
    let selected: Bool
    let copied: Set<Field>
    @ObservedObject var preferences: Preferences

    var body: some View {
        HStack(spacing: 12) {
            Monogram(title: login.title, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(login.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if selected {
                HStack(spacing: 6) {
                    if !login.username.isEmpty { chip(.username) }
                    chip(.password)
                    if login.hasCode { chip(.code) }
                    if login.source == .apple {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.22) : .clear))
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        if let label = login.onePasswordLabel {
            return login.username.isEmpty ? label : "\(login.username) · \(label)"
        }
        return login.username.isEmpty ? "Geen gebruikersnaam" : login.username
    }

    private func chip(_ field: Field) -> some View {
        Chip(icon: field.icon, label: preferences.shortcut(for: field)?.display ?? "", done: copied.contains(field))
    }
}

/// A thin animated bar along the bottom of the search field while QuickPass is waiting on Passwords.
struct LoadingBar: View {
    let active: Bool

    var body: some View {
        // The moving bar is only in the view while loading. Hidden with opacity, its endless
        // animation kept SwiftUI redrawing all the time, about 6% CPU with the panel closed.
        ZStack { if active { MovingBar().transition(.opacity) } }
            .frame(height: 2)
            .animation(.easeOut(duration: 0.2), value: active)
    }
}

private struct MovingBar: View {
    @State private var offset: CGFloat = -1

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(Color.accentColor.opacity(0.8))
                .frame(width: geometry.size.width * 0.3, height: 2)
                .offset(x: offset * geometry.size.width)
        }
        .frame(height: 2)
        .clipped()
        .padding(.horizontal, 14)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { offset = 0.7 }
        }
    }
}
