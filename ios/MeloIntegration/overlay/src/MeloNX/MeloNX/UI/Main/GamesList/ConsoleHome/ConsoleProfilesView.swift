//
//  ConsoleProfilesView.swift
//  MeloNX
//
//  Ryu integration: the console-style user picker that replaces AccountManagerView while
//  Console Home is on. One centred row of large round avatars with the current user marked,
//  then "Add User". A picks a user (same Ryujinx.openUser call as AccountManagerView) and
//  closes; + opens Edit / Remove in a panel; B closes.
//
//  Creating and editing happen on an in-page editor (no sheets): a large avatar that opens an
//  in-page icon grid over the firmware's own icons with preset background colours, a name row
//  that hands over to the system keyboard, and Save / Cancel rows. Photos is the only UIKit
//  sheet (the system photo picker); the page's controller listener is off while it is up.
//
//  + then Play Activity shows a read-only list of that user's played games (ConsolePlayTime),
//  most recent first; B returns to the picker.
//

import SwiftUI
import UIKit
import Foundation

struct ConsoleProfilesView: View {
    let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Picker
    @State private var profiles: Profiles?
    @State private var avatarImages: [String: UIImage] = [:]
    @State private var loadError: String?
    @State private var mode: ConsoleProfilesMode = .picker
    @State private var pickerFocus = 0
    @State private var didPlaceCursor = false

    // Editor (editing == nil while creating a new user)
    @State private var editing: Account?
    @State private var draftName = ""
    @State private var draftImage: UIImage?
    /// The firmware icon behind `draftImage`, kept so a new background colour can be applied to it.
    @State private var draftIcon: UIImage?
    @State private var editorFocus = 0
    @FocusState private var nameFieldFocused: Bool

    // Icon grid
    @State private var firmwareIcons: [Avatar] = []
    @State private var iconsLoaded = false
    private static var iconCache: (version: String, icons: [Avatar])?
    @State private var avatarZone: ConsoleProfilesAvatarZone = .grid
    @State private var iconFocus = 0
    @State private var swatchFocus = 0
    @State private var swatchIndex = 0
    @State private var gridColumns = 1

    // Play activity (one user's played games, read-only)
    @State private var activityAccount: Account?
    @State private var activityEntries: [ConsoleProfilesActivityEntry] = []
    @State private var activityFocus = 0

    // Shared
    @State private var panel: ConsolePanelRequest?
    @State private var showingPhotos = false
    @State private var cursorMoves = 0
    @State private var bumpCount = 0
    @State private var bumpDirection: CGFloat = 1
    @Namespace private var cursorSpace

    /// Mirrors AccountManagerView: this user can never be removed.
    private static let defaultUserID = "00000000000000010000000000000000"
    private static let addItemID = "console-profiles.add-user"

    private static var profilePath: URL {
        URL.documentsDirectory.appendingPathComponent("system").appendingPathComponent("Profiles.json")
    }

    private var palette: ConsolePalette { ConsolePalette(colorScheme) }

    private var cursorSpring: Animation { ConsoleMotion.cursor(reduceMotion: reduceMotion) }

    private var swatches: [ConsoleProfilesSwatch] { ConsoleProfilesSwatch.all }

    /// Off while a panel, the photo picker or the keyboard is up.
    private var listening: Bool {
        panel == nil && !showingPhotos && !nameFieldFocused
    }

    // MARK: Body

    var body: some View {
        ConsolePageChrome(title: pageTitle, symbol: pageSymbol, hints: hints, palette: palette, send: handle) {
            content
        }
        .consolePanel($panel, palette: palette, cursorSpring: cursorSpring, reduceMotion: reduceMotion)
        .sensoryFeedback(.selection, trigger: cursorMoves)
        .sensoryFeedback(.impact(weight: .light), trigger: bumpCount)
        .onChange(of: cursorMoves) { _, _ in ConsoleSounds.tick(enabled: ConsoleSounds.isEnabled) }
        .consoleNavigation(isActive: listening) { event in handle(event) }
        .onChange(of: nameFieldFocused) { _, focused in
            // The text field held the first responder; give controller input back to the app.
            if !focused { MainViewController.reclaimControllerInput() }
        }
        .sheet(isPresented: $showingPhotos, onDismiss: { MainViewController.reclaimControllerInput() }) {
            PhotoPicker(selectedImage: photoSelection)
        }
        .onAppear(perform: loadProfiles)
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .picker:
            pickerContent
        case .editor:
            editorContent
        case .avatars:
            avatarContent
        case .activity:
            activityContent
        }
    }

    private var pageTitle: String {
        switch mode {
        case .picker: return "Users"
        case .editor: return editing == nil ? "New User" : "Edit User"
        case .avatars: return "Choose an Icon"
        case .activity: return "Play Activity"
        }
    }

    private var pageSymbol: String {
        switch mode {
        case .picker: return "person.2.fill"
        case .editor: return editing == nil ? "person.crop.circle.badge.plus" : "person.crop.circle"
        case .avatars: return "face.smiling"
        case .activity: return "clock.fill"
        }
    }

    private var hints: [ConsoleHintItem] {
        switch mode {
        case .picker:
            guard profiles != nil else { return [.back(), .ok("Retry")] }
            if focusedAccount != nil { return [.back(), .options(), .ok("Select")] }
            return [.back(), .ok("Add User")]
        case .editor:
            if nameFieldFocused { return [.ok("Done")] }
            return [.back("Cancel"), .ok(editorOkTitle)]
        case .avatars:
            return [.back(), .ok(avatarZone == .swatches ? "Set Color" : "Choose")]
        case .activity:
            return [.back()]
        }
    }

    private var editorOkTitle: String {
        switch editorFocus {
        case 0: return "Change Icon"
        case 1: return "Edit Name"
        case 2: return editing == nil ? "Create" : "Save"
        default: return "OK"
        }
    }

    // MARK: Picker

    private var focusedAccount: Account? {
        guard let accounts = profiles?.profiles, accounts.indices.contains(pickerFocus) else { return nil }
        return accounts[pickerFocus]
    }

    private static func pickerSide(for size: CGSize) -> CGFloat {
        min(max(size.height * 0.3, 72), 160)
    }

    private var pickerContent: some View {
        GeometryReader { geo in
            let side = Self.pickerSide(for: geo.size)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if let profiles {
                    Text("Choose a user")
                        .font(.system(size: 17, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.secondaryInk)
                    pickerRow(profiles: profiles, side: side, width: geo.size.width)
                } else {
                    pickerError
                }
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func pickerRow(profiles: Profiles, side: CGFloat, width: CGFloat) -> some View {
        let accounts = profiles.profiles
        let current = profiles.last_opened
        let focus = pickerFocus
        // keyframeAnimator's content closure is @Sendable: only plain values go in.
        let direction = bumpDirection
        let nudges = !reduceMotion

        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: side * 0.3) {
                    ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                        userItem(account, index: index, side: side, isCurrent: account.id == current,
                                 focused: index == focus)
                            .id(account.id)
                    }
                    addItem(index: accounts.count, side: side, focused: focus == accounts.count)
                        .id(Self.addItemID)
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(minWidth: width)
                // The row nudges and springs back at either end, like the home row.
                .keyframeAnimator(initialValue: CGFloat(0), trigger: bumpCount) { view, x in
                    view.offset(x: nudges ? x * direction : 0)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(6, duration: 0.06)
                        SpringKeyframe(0, duration: 0.2, spring: .smooth)
                    }
                }
            }
            .scrollClipDisabled()
            .onAppear { scrollPicker(proxy, accounts: accounts, animated: false) }
            .onChange(of: pickerFocus) { _, _ in scrollPicker(proxy, accounts: accounts, animated: true) }
        }
    }

    private func scrollPicker(_ proxy: ScrollViewProxy, accounts: [Account], animated: Bool) {
        let target: String = accounts.indices.contains(pickerFocus) ? accounts[pickerFocus].id : Self.addItemID
        if animated {
            withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(target, anchor: .center) }
        } else {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    private func nameFont(_ side: CGFloat) -> CGFloat {
        min(max(side * 0.13, 14), 20)
    }

    private func userItem(_ account: Account, index: Int, side: CGFloat, isCurrent: Bool, focused: Bool) -> some View {
        VStack(spacing: 12) {
            ConsoleAvatar(image: avatarImages[account.id], side: side, palette: palette)
                .overlay(alignment: .bottomTrailing) {
                    if isCurrent {
                        currentBadge(side: side)
                    }
                }
                .overlay {
                    if focused {
                        ConsoleSelectionRing(cornerRadius: side / 2)
                            .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                    }
                }
                .scaleEffect(focused ? 1.05 : 1)
            Text(account.name)
                .font(.system(size: nameFont(side), weight: focused ? .semibold : .medium, design: .rounded))
                .foregroundStyle(focused ? palette.title : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: side + 24)
        }
        .contentShape(Rectangle())
        .onTapGesture { tapPicker(index) }
        .onLongPressGesture(minimumDuration: 0.4) {
            moveCursor { pickerFocus = index }
            openOptions(for: account)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isCurrent ? "\(account.name), current user" : account.name)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Switches to this user")
        .accessibilityAction(named: "Options") { openOptions(for: account) }
    }

    private func currentBadge(side: CGFloat) -> some View {
        let badge = max(20, side * 0.22)
        return Image(systemName: "checkmark.circle.fill")
            .font(.system(size: badge, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color.white, palette.title)
            .background(Circle().fill(palette.background).padding(-2))
            .offset(x: badge * 0.08, y: badge * 0.08)
            .accessibilityHidden(true)
    }

    private func addItem(index: Int, side: CGFloat, focused: Bool) -> some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(palette.button.opacity(0.6))
                Circle()
                    .strokeBorder(palette.ink.opacity(0.25), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                Image(systemName: "plus")
                    .font(.system(size: side * 0.3, weight: .semibold))
                    .foregroundStyle(palette.ink.opacity(0.6))
            }
            .frame(width: side, height: side)
            .overlay {
                if focused {
                    ConsoleSelectionRing(cornerRadius: side / 2)
                        .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                }
            }
            .scaleEffect(focused ? 1.05 : 1)
            Text("Add User")
                .font(.system(size: nameFont(side), weight: focused ? .semibold : .medium, design: .rounded))
                .foregroundStyle(focused ? palette.title : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: side + 24)
        }
        .contentShape(Rectangle())
        .onTapGesture { tapPicker(index) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Add User")
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
    }

    private var pickerError: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
            Text(loadError ?? "Could not read the user list.")
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button {
                retryLoad()
            } label: {
                ConsoleHint(symbol: "a.circle.fill", text: "Retry", size: 15)
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(palette.surface))
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }

    private func tapPicker(_ index: Int) {
        if index == pickerFocus {
            activatePicker(index)
        } else {
            moveCursor { pickerFocus = index }
        }
    }

    private func movePicker(by step: Int, count: Int) {
        let next = pickerFocus + step
        guard next >= 0, next < count else {
            bump(CGFloat(step))
            return
        }
        moveCursor { pickerFocus = next }
    }

    private func activatePicker(_ index: Int) {
        guard let profiles else { return }
        if profiles.profiles.indices.contains(index) {
            select(profiles.profiles[index], current: profiles.last_opened)
        } else {
            openEditor(for: nil)
        }
    }

    /// Same rule as AccountManagerView.select: only switch when it is a different user.
    private func select(_ account: Account, current: String) {
        if account.id != current {
            guard Ryujinx.openUser(userId: account.id) else {
                showError("Could not switch to \(account.name).")
                return
            }
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        ConsoleSounds.play(.select)
        onClose()
    }

    private func canRemove(_ account: Account, in profiles: Profiles) -> Bool {
        account.id != Self.defaultUserID && profiles.profiles.count > 1
    }

    private func openOptions(for account: Account) {
        guard let profiles else { return }
        let removable = canRemove(account, in: profiles)
        var actions: [ConsoleAction] = [
            ConsoleAction("Edit Profile", "pencil", id: "profiles.edit") { openEditor(for: account) },
            ConsoleAction("Play Activity", "clock", id: "profiles.activity") { openActivity(for: account) },
        ]
        if removable {
            actions.append(ConsoleAction("Remove Profile", "trash", id: "profiles.remove", destructive: true,
                                         keepsPanel: true) { confirmRemove(account) })
        }
        var subtitle: String? = nil
        if account.id == profiles.last_opened { subtitle = "Current user" }
        if !removable {
            subtitle = account.id == Self.defaultUserID
                ? "The default user can't be removed."
                : "The only user can't be removed."
        }
        presentPanel(ConsolePanelRequest(title: account.name, subtitle: subtitle, actions: actions))
    }

    private func confirmRemove(_ account: Account) {
        let actions: [ConsoleAction] = [
            ConsoleAction("Cancel", "xmark", id: "profiles.remove.cancel") { ConsoleSounds.play(.close) },
            ConsoleAction("Remove \(account.name)", "trash.fill", id: "profiles.remove.confirm",
                          destructive: true) { remove(account) },
        ]
        presentPanel(ConsolePanelRequest(
            title: "Remove \(account.name)?",
            subtitle: "The user is removed from this list. Its save data stays on this device.",
            actions: actions))
    }

    /// AccountManagerView.remove, unchanged: edit Profiles.json in place (keeping fields only the
    /// engine uses), move last_opened to the default user if needed, then refresh the engine.
    private func remove(_ account: Account) {
        guard account.id != Self.defaultUserID else {
            ConsoleSounds.play(.error)
            return
        }
        do {
            let data = try Data(contentsOf: Self.profilePath)
            guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var entries = root["profiles"] as? [[String: Any]] else {
                showError("Could not read the user list.")
                return
            }
            entries.removeAll { ($0["user_id"] as? String) == account.id }
            guard !entries.isEmpty else {
                ConsoleSounds.play(.error)
                return
            }
            if (root["last_opened"] as? String) == account.id {
                root["last_opened"] = entries.first(where: { ($0["user_id"] as? String) == Self.defaultUserID })?["user_id"]
                    ?? entries.first?["user_id"]
            }
            root["profiles"] = entries
            try JSONSerialization.data(withJSONObject: root).write(to: Self.profilePath, options: .atomic)
            Ryujinx.refreshAccountManager()
            ConsoleSounds.play(.select)
            loadProfiles()
        } catch {
            showError("Could not remove \(account.name). \(error.localizedDescription)")
        }
    }

    /// Retry on the error screen: A or the Retry button.
    private func retryLoad() {
        loadProfiles()
        ConsoleSounds.play(profiles == nil ? .error : .select)
    }

    private func loadProfiles() {
        do {
            let data = try Data(contentsOf: Self.profilePath)
            let decoded = try JSONDecoder().decode(Profiles.self, from: data)
            var images: [String: UIImage] = [:]
            for account in decoded.profiles {
                if let base64 = account.image, let imageData = Data(base64Encoded: base64),
                   let image = UIImage(data: imageData) {
                    images[account.id] = image
                }
            }
            profiles = decoded
            avatarImages = images
            loadError = nil
            if didPlaceCursor {
                pickerFocus = min(max(pickerFocus, 0), decoded.profiles.count)
            } else {
                // Start on the current user.
                pickerFocus = decoded.profiles.firstIndex { $0.id == decoded.last_opened } ?? 0
                didPlaceCursor = true
            }
        } catch {
            profiles = nil
            avatarImages = [:]
            loadError = "Could not read the user list. \(error.localizedDescription)"
        }
    }

    // MARK: Editor

    private var draftPreview: UIImage? {
        if let draftImage { return draftImage }
        guard let editing else { return nil }
        return avatarImages[editing.id]
    }

    private var trimmedName: String {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// CreateAccount needs a name and a picture; EditAccount only a name.
    private var canSave: Bool {
        !trimmedName.isEmpty && (editing != nil || draftImage != nil)
    }

    private var editorNote: String? {
        if trimmedName.isEmpty { return "Enter a name to continue." }
        if editing == nil && draftImage == nil { return "Choose an icon to create the user." }
        return nil
    }

    private var saveRow: ConsoleRow {
        ConsoleRow.button("profiles.editor.save", editing == nil ? "Create User" : "Save Changes",
                          symbol: "checkmark.circle", enabled: canSave) { saveDraft() }
    }

    private var cancelRow: ConsoleRow {
        ConsoleRow.button("profiles.editor.cancel", "Cancel", symbol: "xmark") { cancelEditor() }
    }

    private static func editorAvatarSide(for size: CGSize, wide: Bool) -> CGFloat {
        if wide { return min(max(size.height * 0.5, 96), 220) }
        return min(max(size.width * 0.4, 96), 200, max(size.height * 0.32, 96))
    }

    private var editorContent: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height * 1.15
            let side = Self.editorAvatarSide(for: geo.size, wide: wide)
            ScrollViewReader { proxy in
                ScrollView {
                    editorLayout(wide: wide, side: side)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: editorFocus) { _, index in
                    withAnimation(cursorSpring) { proxy.scrollTo(index) }
                }
            }
        }
    }

    @ViewBuilder
    private func editorLayout(wide: Bool, side: CGFloat) -> some View {
        if wide {
            HStack(alignment: .center, spacing: 40) {
                editorAvatar(side: side)
                editorRows
                    .frame(maxWidth: 460)
            }
        } else {
            VStack(spacing: 28) {
                editorAvatar(side: side)
                editorRows
                    .frame(maxWidth: 520)
            }
        }
    }

    private func editorAvatar(side: CGFloat) -> some View {
        let focused = editorFocus == 0
        return VStack(spacing: 16) {
            ConsoleAvatar(image: draftPreview, side: side, palette: palette)
                .overlay {
                    if focused {
                        ConsoleSelectionRing(cornerRadius: side / 2)
                            .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                    }
                }
                .scaleEffect(focused ? 1.04 : 1)
                .contentShape(Circle())
                .onTapGesture { tapEditor(0) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Icon")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Choose an icon")
                .id(0)
            HStack(spacing: 10) {
                capsuleButton("Icons", symbol: "face.smiling") { tapEditor(0) }
                capsuleButton("Photos", symbol: "photo") { openPhotos() }
            }
        }
    }

    /// A small touch button (Photos is touch-only: the system picker cannot be driven by a controller).
    private func capsuleButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(palette.surface))
            .overlay(Capsule().strokeBorder(palette.separator, lineWidth: 1))
        }
        .buttonStyle(ConsolePressStyle())
    }

    private var editorRows: some View {
        VStack(spacing: 8) {
            nameCard.id(1)
            ConsoleRowCard(row: saveRow, focused: editorFocus == 2, cursorSpace: cursorSpace,
                           palette: palette) { tapEditor(2) }
                .id(2)
            ConsoleRowCard(row: cancelRow, focused: editorFocus == 3, cursorSpace: cursorSpace,
                           palette: palette) { tapEditor(3) }
                .id(3)
            if let note = editorNote {
                Text(note)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
        }
    }

    private var nameCard: some View {
        let focused = editorFocus == 1
        return HStack(spacing: 14) {
            Image(systemName: "character.cursor.ibeam")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 26)
            Text("Name")
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(palette.ink)
            Spacer(minLength: 8)
            TextField("Name", text: $draftName)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.title)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($nameFieldFocused)
                .onSubmit { nameFieldFocused = false }
            if !nameFieldFocused {
                Image(systemName: "pencil")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(focused ? palette.surfaceFocused : palette.surface)
        )
        .overlay {
            if focused {
                ConsoleSelectionRing(cornerRadius: 14, width: 3)
                    .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { tapEditor(1) }
    }

    private func suggestedName() -> String {
        let names = Set(profiles?.profiles.map(\.name) ?? [])
        var number = (profiles?.profiles.count ?? 0) + 1
        while names.contains("Player \(number)") { number += 1 }
        return "Player \(number)"
    }

    private func openEditor(for account: Account?) {
        nameFieldFocused = false
        editing = account
        draftName = account?.name ?? suggestedName()
        draftImage = nil
        draftIcon = nil
        if account == nil {
            // A new user starts with a firmware icon so a controller can create one straight away.
            loadIconsIfNeeded()
            // Without readable firmware icons, start from a plain silhouette so Create still works;
            // the colour swatches recolour it and Photos can replace it.
            let icon = firmwareIcons.randomElement()?.icon ?? Self.placeholderIcon
            draftIcon = icon
            draftImage = composed(icon, swatch: swatchIndex)
        }
        editorFocus = account == nil ? 1 : 0
        mode = .editor
        ConsoleSounds.play(.select)
    }

    /// B, or Cancel chosen: leave the editor without saving.
    private func cancelEditor() {
        ConsoleSounds.play(.back)
        closeEditor()
    }

    private func closeEditor() {
        nameFieldFocused = false
        draftImage = nil
        draftIcon = nil
        mode = .picker
    }

    private func tapEditor(_ index: Int) {
        if editorFocus != index {
            moveCursor { editorFocus = index }
        }
        activateEditor(index)
    }

    private func activateEditor(_ index: Int) {
        switch index {
        case 0:
            openAvatars()
        case 1:
            // The system keyboard comes up.
            ConsoleSounds.play(.open)
            nameFieldFocused = true
        case 2:
            if !saveRow.activate() { bump(1) }
        default:
            cancelEditor()
        }
    }

    private func stepEditor(_ step: Int) {
        let next = editorFocus + step
        guard next >= 0, next <= 3 else {
            bump(CGFloat(step))
            return
        }
        moveCursor { editorFocus = next }
    }

    /// CreateAccount.createAccount / EditAccount.saveChanges, with errors shown as a panel.
    private func saveDraft() {
        nameFieldFocused = false
        let name = trimmedName
        guard !name.isEmpty else {
            showError("Enter a name for the user.")
            return
        }
        if let account = editing {
            let avatar = draftImage?.jpgData()
            guard draftImage == nil || avatar != nil,
                  Ryujinx.updateUser(userId: account.id, name: name, image: avatar) else {
                showError("Could not save the user.")
                return
            }
            ConsoleSounds.play(.select)
            finishEditing(focusing: account.id)
        } else {
            guard let image = draftImage, let data = image.jpgData(), !data.isEmpty else {
                showError("Choose an icon for the new user first.")
                return
            }
            let before: Set<String> = Set(profiles?.profiles.map(\.user_id) ?? [])
            Ryujinx.createAccount(name: name, image: data)
            loadProfiles()
            guard let accounts = profiles?.profiles,
                  let index = accounts.firstIndex(where: { !before.contains($0.user_id) }) else {
                showError("Could not confirm the new user was saved. Check the user list before trying again.")
                return
            }
            ConsoleSounds.play(.select)
            pickerFocus = index
            closeEditor()
        }
    }

    private func finishEditing(focusing id: String) {
        mode = .picker
        draftImage = nil
        draftIcon = nil
        loadProfiles()
        if let index = profiles?.profiles.firstIndex(where: { $0.id == id }) {
            pickerFocus = index
        }
    }

    /// Sets the picture from the system photo picker (same PhotoPicker as CreateAccount/EditAccount).
    private var photoSelection: Binding<UIImage?> {
        Binding(
            get: { draftImage },
            set: { image in
                guard let image else { return }
                // Arrives after the picker has gone, so this is the press's one sound.
                ConsoleSounds.play(.select)
                draftIcon = nil
                draftImage = image
                if mode == .avatars {
                    mode = .editor
                    editorFocus = 0
                }
            }
        )
    }

    /// Touch only. Cancelling the picker is silent: its choice arrives asynchronously, after dismissal.
    private func openPhotos() {
        ConsoleSounds.play(.open)
        showingPhotos = true
    }

    // MARK: Icon grid

    private func loadIconsIfNeeded() {
        guard !iconsLoaded else { return }
        iconsLoaded = true
        // Without firmware there are no icons to read; the grid shows its install-firmware message.
        // Each firmware version read rescans the installed firmware, so read it once.
        let version = RyujinxController.shared.firmwareVersion
        guard !version.isEmpty else {
            firmwareIcons = []
            return
        }
        // Decoding the full icon set is slow, so it is kept for the app session per firmware version.
        if let cached = Self.iconCache, cached.version == version {
            firmwareIcons = cached.icons
            return
        }
        let icons = Ryujinx.getFirmwareIcons()
        firmwareIcons = icons
        if !icons.isEmpty { Self.iconCache = (version, icons) }
    }

    /// A grey silhouette on a clear 256-point square, the size of a firmware icon.
    private static let placeholderIcon: UIImage = {
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let config = UIImage.SymbolConfiguration(pointSize: 150, weight: .regular)
            guard let symbol = UIImage(systemName: "person.fill", withConfiguration: config)?
                .withTintColor(UIColor(white: 0.38, alpha: 1), renderingMode: .alwaysOriginal) else { return }
            let origin = CGPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2 + 12)
            symbol.draw(in: CGRect(origin: origin, size: symbol.size))
        }
    }()

    /// AvatarGridView's composition: the firmware icon drawn over the chosen background colour.
    private func composed(_ icon: UIImage, swatch index: Int) -> UIImage {
        let list = swatches
        guard list.indices.contains(index), icon.size.width > 0, icon.size.height > 0 else { return icon }
        return icon.withBackground(color: list[index].color) ?? icon
    }

    private func openAvatars() {
        nameFieldFocused = false
        loadIconsIfNeeded()
        avatarZone = firmwareIcons.isEmpty ? .swatches : .grid
        iconFocus = min(max(iconFocus, 0), max(firmwareIcons.count - 1, 0))
        swatchFocus = swatchIndex
        mode = .avatars
        ConsoleSounds.play(.select)
    }

    private func backToEditor() {
        mode = .editor
        editorFocus = 0
    }

    private static func iconCell(for size: CGSize) -> CGFloat {
        min(max(min(size.width, size.height) * 0.16, 60), 96)
    }

    private static func iconColumns(for size: CGSize) -> Int {
        let cell = iconCell(for: size)
        let spacing = cell * 0.22
        return max(1, Int((size.width - 48 + spacing) / (cell + spacing)))
    }

    private var avatarContent: some View {
        GeometryReader { geo in
            let cell = Self.iconCell(for: geo.size)
            let columns = Self.iconColumns(for: geo.size)
            VStack(spacing: 0) {
                swatchBar
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: 1)
                if firmwareIcons.isEmpty {
                    emptyIcons
                } else {
                    iconGrid(cell: cell, columns: columns)
                }
            }
            .onAppear { gridColumns = columns }
            .onChange(of: geo.size) { _, size in gridColumns = Self.iconColumns(for: size) }
        }
    }

    private var swatchBar: some View {
        HStack(spacing: 12) {
            Text("Background")
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .fixedSize()
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(0..<swatches.count, id: \.self) { index in
                            swatchView(index).id(index)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                }
                .onAppear { proxy.scrollTo(swatchFocus, anchor: .center) }
                .onChange(of: swatchFocus) { _, index in
                    withAnimation(cursorSpring) { proxy.scrollTo(index, anchor: .center) }
                }
            }
            capsuleButton("Photos", symbol: "photo") { openPhotos() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 4)
    }

    private func swatchView(_ index: Int) -> some View {
        let swatch = swatches[index]
        let focused = avatarZone == .swatches && swatchFocus == index
        let side: CGFloat = 36
        return Circle()
            .fill(Color(uiColor: swatch.color))
            .frame(width: side, height: side)
            .overlay(Circle().strokeBorder(palette.ink.opacity(0.18), lineWidth: 1))
            .overlay {
                if swatchIndex == index {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(swatch.isLight ? Color.black.opacity(0.75) : Color.white)
                }
            }
            .overlay {
                if focused {
                    ConsoleSelectionRing(cornerRadius: side / 2, width: 3)
                        .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                }
            }
            .scaleEffect(focused ? 1.1 : 1)
            .contentShape(Circle())
            .onTapGesture {
                if swatchFocus != index || avatarZone != .swatches {
                    moveCursor {
                        avatarZone = .swatches
                        swatchFocus = index
                    }
                }
                chooseSwatch(index)
            }
            .accessibilityLabel(swatch.name)
            .accessibilityAddTraits(swatchIndex == index ? [.isButton, .isSelected] : .isButton)
    }

    private var emptyIcons: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            Image(systemName: "face.dashed")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
            Text("No icons found. Install firmware to use its icons, or choose a picture from Photos.")
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func iconGrid(cell: CGFloat, columns: Int) -> some View {
        let spacing = cell * 0.22
        let items = Array(repeating: GridItem(.fixed(cell), spacing: spacing), count: columns)
        let list = swatches
        let background: Color = list.indices.contains(swatchIndex) ? Color(uiColor: list[swatchIndex].color) : Color.white

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: items, spacing: spacing) {
                    ForEach(0..<firmwareIcons.count, id: \.self) { index in
                        iconView(index: index, cell: cell, background: background)
                            .id(index)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { proxy.scrollTo(iconFocus, anchor: .center) }
            .onChange(of: iconFocus) { _, index in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(index) }
            }
        }
    }

    private func iconView(index: Int, cell: CGFloat, background: Color) -> some View {
        let focused = avatarZone == .grid && iconFocus == index
        return Image(uiImage: firmwareIcons[index].icon)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: cell, height: cell)
            .background(Circle().fill(background))
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(palette.ink.opacity(0.12), lineWidth: 1))
            .overlay {
                if focused {
                    ConsoleSelectionRing(cornerRadius: cell / 2, width: 3)
                        .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                }
            }
            .scaleEffect(focused ? 1.08 : 1)
            .contentShape(Circle())
            .onTapGesture { chooseIcon(index) }
            .accessibilityLabel("Icon \(index + 1)")
            .accessibilityAddTraits(.isButton)
    }

    private func chooseSwatch(_ index: Int) {
        guard swatches.indices.contains(index) else { return }
        ConsoleSounds.play(.select)
        withAnimation(.easeOut(duration: 0.15)) { swatchIndex = index }
        // Recolour the icon already chosen, so the editor's preview follows.
        if let icon = draftIcon {
            draftImage = composed(icon, swatch: index)
        }
    }

    private func chooseIcon(_ index: Int) {
        guard firmwareIcons.indices.contains(index) else { return }
        ConsoleSounds.play(.select)
        let icon = firmwareIcons[index].icon
        iconFocus = index
        draftIcon = icon
        draftImage = composed(icon, swatch: swatchIndex)
        backToEditor()
    }

    // MARK: Controller

    private func handle(_ event: MenuNavigation) {
        if nameFieldFocused {
            // Only a tapped hint can arrive while typing: it ends editing.
            ConsoleSounds.play(.close)
            nameFieldFocused = false
            return
        }
        guard panel == nil, !showingPhotos, !ConsoleUIKit.isPresenting else { return }
        switch mode {
        case .picker:
            handlePicker(event)
        case .editor:
            handleEditor(event)
        case .avatars:
            handleAvatars(event)
        case .activity:
            handleActivity(event)
        }
    }

    private func handlePicker(_ event: MenuNavigation) {
        guard let profiles else {
            switch event {
            case .cancel:
                ConsoleSounds.play(.back)
                onClose()
            case .confirm: retryLoad()
            default: break
            }
            return
        }
        let count = profiles.profiles.count + 1
        switch event {
        case .left:
            movePicker(by: -1, count: count)
        case .right:
            movePicker(by: 1, count: count)
        case .confirm:
            activatePicker(pickerFocus)
        case .options:
            if let account = focusedAccount { openOptions(for: account) } else { ConsoleSounds.play(.bump) }
        case .cancel:
            ConsoleSounds.play(.back)
            onClose()
        case .up, .down:
            // One row: up and down are its edges.
            ConsoleSounds.play(.bump)
        }
    }

    private func handleEditor(_ event: MenuNavigation) {
        switch event {
        case .up:
            stepEditor(-1)
        case .down:
            stepEditor(1)
        case .left:
            if editorFocus > 0 { moveCursor { editorFocus = 0 } } else { bump(-1) }
        case .right:
            if editorFocus == 0 { moveCursor { editorFocus = 1 } } else { bump(1) }
        case .confirm:
            activateEditor(editorFocus)
        case .cancel:
            cancelEditor()
        case .options:
            break
        }
    }

    private func handleAvatars(_ event: MenuNavigation) {
        switch avatarZone {
        case .swatches:
            handleSwatches(event)
        case .grid:
            handleGrid(event)
        }
    }

    private func handleSwatches(_ event: MenuNavigation) {
        let count = swatches.count
        switch event {
        case .left:
            if swatchFocus > 0 { moveCursor { swatchFocus -= 1 } } else { bump(-1) }
        case .right:
            if swatchFocus < count - 1 { moveCursor { swatchFocus += 1 } } else { bump(1) }
        case .down:
            if firmwareIcons.isEmpty { bump(1) } else { moveCursor { avatarZone = .grid } }
        case .up:
            bump(-1)
        case .confirm:
            chooseSwatch(swatchFocus)
        case .cancel:
            ConsoleSounds.play(.back)
            backToEditor()
        case .options:
            break
        }
    }

    private func handleGrid(_ event: MenuNavigation) {
        let count = firmwareIcons.count
        let columns = max(gridColumns, 1)
        guard count > 0 else {
            if case .cancel = event {
                ConsoleSounds.play(.back)
                backToEditor()
            }
            return
        }
        switch event {
        case .left:
            if iconFocus > 0 { moveCursor { iconFocus -= 1 } } else { bump(-1) }
        case .right:
            if iconFocus < count - 1 { moveCursor { iconFocus += 1 } } else { bump(1) }
        case .up:
            if iconFocus - columns >= 0 {
                moveCursor { iconFocus -= columns }
            } else {
                moveCursor { avatarZone = .swatches }
            }
        case .down:
            if iconFocus + columns < count {
                moveCursor { iconFocus += columns }
            } else if iconFocus / columns < (count - 1) / columns {
                // A short last row: land on its final icon.
                moveCursor { iconFocus = count - 1 }
            } else {
                bump(1)
            }
        case .confirm:
            chooseIcon(iconFocus)
        case .cancel:
            ConsoleSounds.play(.back)
            backToEditor()
        case .options:
            break
        }
    }

    // MARK: Play activity

    /// Bounds the list; far more games than anyone keeps installed.
    private static let activityLimit = 100

    private func openActivity(for account: Account) {
        nameFieldFocused = false
        let games = RyujinxController.shared.games
        var titles: [String: String] = [:]
        for game in games {
            titles[ConsoleRecents.key(for: game)] = game.titleName
        }
        activityEntries = ConsolePlayTime.history(forUser: account.id)
            .prefix(Self.activityLimit)
            .map { entry in
                ConsoleProfilesActivityEntry(
                    id: entry.key,
                    title: titles[entry.key] ?? Self.fallbackTitle(for: entry.key),
                    amount: ConsolePlayTime.amountText(seconds: entry.seconds),
                    lastPlayed: entry.lastPlayed.map { ConsolePlayTime.lastPlayedText($0) })
            }
        activityAccount = account
        activityFocus = 0
        mode = .activity
        ConsoleSounds.play(.open)
    }

    /// A removed game still lists under its file name (the key is "titleID|file name").
    private static func fallbackTitle(for key: String) -> String {
        let file = key.components(separatedBy: "|").dropFirst().joined(separator: "|")
        let name = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        return file.isEmpty || name.isEmpty ? "Unknown game" : name
    }

    private func closeActivity() {
        ConsoleSounds.play(.back)
        mode = .picker
        activityAccount = nil
        activityEntries = []
    }

    private func activityRow(_ entry: ConsoleProfilesActivityEntry) -> ConsoleRow {
        .info("profiles.activity.\(entry.id)", entry.title, value: entry.amount, symbol: "gamecontroller.fill")
    }

    private var activityContent: some View {
        VStack(spacing: 0) {
            if let account = activityAccount {
                activityHeader(account)
            }
            if activityEntries.isEmpty {
                activityEmpty
            } else {
                activityList
            }
        }
        .fontDesign(.rounded)
    }

    private func activityHeader(_ account: Account) -> some View {
        HStack(spacing: 12) {
            ConsoleAvatar(image: avatarImages[account.id], side: 40, palette: palette)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Text(activityEntries.isEmpty ? "Games this user has played show up here."
                                             : "Most recently played first")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var activityEmpty: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            Image(systemName: "clock")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
            Text("No play activity yet.")
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var activityList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(activityEntries.enumerated()), id: \.element.id) { index, entry in
                        ConsoleRowCard(row: activityRow(entry), focused: index == activityFocus,
                                       cursorSpace: cursorSpace, palette: palette, height: 56,
                                       detail: entry.lastPlayed) {
                            tapActivity(index)
                        }
                        .id(index)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: activityFocus) { _, index in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(index) }
            }
        }
    }

    private func tapActivity(_ index: Int) {
        guard activityEntries.indices.contains(index), index != activityFocus else { return }
        moveCursor { activityFocus = index }
    }

    private func handleActivity(_ event: MenuNavigation) {
        let count = activityEntries.count
        switch event {
        case .up:
            if activityFocus > 0 { moveCursor { activityFocus -= 1 } } else { bump(-1) }
        case .down:
            if activityFocus < count - 1 { moveCursor { activityFocus += 1 } } else { bump(1) }
        case .left:
            bump(-1)
        case .right:
            bump(1)
        case .confirm:
            // Read-only rows.
            ConsoleSounds.play(.bump)
        case .cancel:
            closeActivity()
        case .options:
            break
        }
    }

    // MARK: Helpers

    /// Every cursor move goes through here: the glide, one selection tick and one sound.
    private func moveCursor(_ change: () -> Void) {
        withAnimation(cursorSpring) { change() }
        cursorMoves += 1
    }

    private func bump(_ direction: CGFloat) {
        bumpDirection = direction < 0 ? -1 : 1
        bumpCount += 1
        ConsoleSounds.play(.bump)
    }

    /// Error panels pass `.error` instead of `.open`.
    private func presentPanel(_ request: ConsolePanelRequest, sound: ConsoleSound = .open) {
        ConsoleSounds.play(sound)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { panel = request }
    }

    private func showError(_ message: String) {
        presentPanel(ConsolePanelRequest(title: "Users", subtitle: message,
                                         actions: [ConsoleAction("OK", "checkmark", id: "profiles.error.ok") {
                                             ConsoleSounds.play(.close)
                                         }]),
                     sound: .error)
    }
}

// MARK: - Model

private enum ConsoleProfilesMode: Equatable {
    case picker
    case editor
    case avatars
    case activity
}

/// One row of a user's play activity, prepared when the page opens.
private struct ConsoleProfilesActivityEntry: Identifiable {
    let id: String
    let title: String
    let amount: String
    let lastPlayed: String?
}

private enum ConsoleProfilesAvatarZone: Equatable {
    case swatches
    case grid
}

/// Preset icon backgrounds (replaces AvatarGridView's ColorPicker so a controller can reach them).
private struct ConsoleProfilesSwatch {
    let name: String
    let color: UIColor
    /// Light colours get a dark checkmark.
    let isLight: Bool

    static var all: [ConsoleProfilesSwatch] {
        [
            ConsoleProfilesSwatch(name: "White", color: UIColor(white: 1.0, alpha: 1), isLight: true),
            ConsoleProfilesSwatch(name: "Red", color: UIColor(red: 0.93, green: 0.30, blue: 0.30, alpha: 1), isLight: false),
            ConsoleProfilesSwatch(name: "Orange", color: UIColor(red: 0.98, green: 0.60, blue: 0.25, alpha: 1), isLight: false),
            ConsoleProfilesSwatch(name: "Yellow", color: UIColor(red: 0.98, green: 0.85, blue: 0.32, alpha: 1), isLight: true),
            ConsoleProfilesSwatch(name: "Green", color: UIColor(red: 0.36, green: 0.76, blue: 0.45, alpha: 1), isLight: false),
            ConsoleProfilesSwatch(name: "Blue", color: UIColor(red: 0.33, green: 0.57, blue: 0.95, alpha: 1), isLight: false),
            ConsoleProfilesSwatch(name: "Purple", color: UIColor(red: 0.63, green: 0.45, blue: 0.90, alpha: 1), isLight: false),
            ConsoleProfilesSwatch(name: "Charcoal", color: UIColor(red: 0.25, green: 0.26, blue: 0.28, alpha: 1), isLight: false),
        ]
    }
}
