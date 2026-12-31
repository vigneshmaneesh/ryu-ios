import Foundation
import SwiftUI
import UIKit

struct ConsoleGameInfoView: View {
    let game: GameInfo
    let onStart: () -> Void
    let onSettings: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var cursor
    @State private var focus = 0
    @State private var sizeLabel = "—"
    @State private var shaders: ShaderStorage?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var speed: SpeedReport?
    @State private var notice: String?
    @State private var noticeID = 0
    @State private var edge = 0

    private var palette: ConsolePalette { ConsolePalette(scheme) }

    private var actions: [ConsoleAction] {
        var result = [
            ConsoleAction("Start", "play.fill", run: start),
            ConsoleAction("Settings", "gearshape.fill", run: openSettings),
            ConsoleAction("Copy Link", "link") {
                var link = URLComponents()
                link.scheme = "melonx"
                link.host = "game"
                link.queryItems = [URLQueryItem(name: "id", value: game.titleId)]
                if let url = link.url {
                    UIPasteboard.general.url = url
                    ConsoleSounds.play(.select)
                    notify("Launch link copied")
                } else {
                    ConsoleSounds.play(.error)
                }
            }
        ]
        if ConsoleIconCache.image(for: game) != nil {
            result.append(ConsoleAction("Save Icon", "photo.badge.arrow.down") {
                if let icon = ConsoleIconCache.image(for: game) {
                    ConsoleSounds.play(.select)
                    PhotoExporter.save(icon)
                } else {
                    ConsoleSounds.play(.error)
                    notify("Icon unavailable")
                }
            })
        }
        return result
    }

    private var facts: [ConsoleRow] {
        let path = game.fileURL.path
        let location = path.range(of: "/roms/").map { String(path[$0.lowerBound...]) } ?? path
        var rows: [ConsoleRow] = [
            .info("version", "Version", value: game.version),
            .info("titleID", "Title ID", value: game.titleId),
            .info("size", "Size", value: sizeLabel),
            .info("shaders", "Shaders", value: shaders?.summary ?? "—"),
            .info("format", "Format", value: ConsoleRowItem.game(game).badge ?? "—")
        ]
        // Play activity, only once the game has been played.
        let played = ConsolePlayTime.seconds(for: game)
        if played > 0 {
            rows.append(.info("playTime", "Play Time", value: ConsolePlayTime.amountText(seconds: played)))
            if let last = ConsolePlayTime.lastPlayed(for: game) {
                rows.append(.info("lastPlayed", "Last Played", value: ConsolePlayTime.lastPlayedDay(last)))
            }
        }
        rows.append(.info("location", "Location", value: location))
        // Last, so that loading it does not move the row under the cursor.
        if let speed {
            rows.append(.info("speed", "Speed Last Session", value: speed.speedText))
            rows.append(.info("stutters", "Stutters Last Session", value: speed.stuttersText))
            rows.append(.info("slowdowns", "Slowdowns Last Session", value: speed.slowdownsText))
            rows.append(.info("heat", "Heat Last Session", value: speed.heatText))
        }
        return rows
    }

    /// True when `focus` is on the Title ID row (A copies it), wherever that row sits.
    private func isTitleIDFocused(actionCount: Int) -> Bool {
        let rows = facts
        let index = focus - actionCount
        return rows.indices.contains(index) && rows[index].id == "titleID"
    }

    var body: some View {
        ConsolePageChrome(title: "Game Info", symbol: "info.circle.fill",
                          hints: hints, palette: palette, send: navigate) {
            GeometryReader { geometry in
                let wide = geometry.size.width >= 620
                let layout = wide ? AnyLayout(HStackLayout(spacing: 22)) : AnyLayout(VStackLayout(spacing: 12))
                let side = min(wide ? 260 : 175, geometry.size.height * (wide ? 0.74 : 0.27))
                layout {
                    cover(side: side)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(game.titleName)
                            .font(.system(size: wide ? 22 : 19, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.title)
                            .lineLimit(2)
                        Text(game.developer)
                            .foregroundStyle(palette.secondaryInk)
                            .font(.subheadline)
                            .lineLimit(1)
                        actionStrip
                        details
                    }
                }
                // In line with the title bar, which is compact on an iPhone held sideways.
                .padding(.horizontal, wide && verticalSizeClass != .compact ? 28 : 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice).font(.callout.weight(.semibold))
                    .foregroundStyle(palette.ink).padding(.horizontal, 18).padding(.vertical, 9)
                    .background(palette.panel, in: Capsule()).shadow(radius: 4)
                    .padding(.bottom, 62).allowsHitTesting(false)
            }
        }
        .consoleNavigation { navigate($0) }
        .sensoryFeedback(.selection, trigger: focus)
        .sensoryFeedback(.impact(weight: .light), trigger: edge)
        .onChange(of: focus) { _, _ in ConsoleSounds.tick(enabled: ConsoleSounds.isEnabled) }
        .task(id: noticeID) {
            guard notice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            notice = nil
        }
        .task(id: game.fileURL) {
            speed = !SpeedReport.isEnabled ? nil : SpeedReport.load(documents: URL.documentsDirectory.path, titleId: game.titleId)
            let url = game.fileURL
            let size = await Task.detached(priority: .utility) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            }.value
            if let size, !Task.isCancelled {
                sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            }
        }
        .task(id: game.titleId) { shaders = await ShaderStorage.load(titleId: game.titleId) }
    }

    private var hints: [ConsoleHintItem] {
        if focus < actions.count { return [.back(), .ok(actions[focus].title)] }
        return isTitleIDFocused(actionCount: actions.count) ? [.back(), .ok("Copy ID")] : [.back()]
    }

    private func cover(side: CGFloat) -> some View {
        Group {
            if let image = ConsoleIconCache.image(for: game) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "gamecontroller.fill").font(.largeTitle).foregroundStyle(palette.title)
            }
        }
        .frame(width: side, height: side)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.10, style: .continuous))
        .accessibilityHidden(true)
    }

    private var actionStrip: some View {
        HStack(spacing: 8) {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                Button {
                    focus = index
                    action.run()
                } label: {
                    VStack(spacing: 4) {
                        if let symbol = action.symbol {
                            Image(systemName: symbol).font(.body.weight(.semibold))
                        }
                        Text(action.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(index == 0 ? Color.white : palette.ink)
                    .background(index == 0 ? palette.title : palette.surface, in: RoundedRectangle(cornerRadius: 13))
                    .overlay {
                        if focus == index {
                            ConsoleSelectionRing(cornerRadius: 13, width: 3)
                                .matchedGeometryEffect(id: "console-cursor", in: cursor)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 5)
    }

    private var details: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(facts.enumerated()), id: \.element.id) { index, row in
                        let position = actions.count + index
                        ConsoleRowCard(row: row, focused: focus == position, cursorSpace: cursor,
                                       palette: palette, height: 44, dense: true) {
                            focus = position
                            if row.id == "titleID" { copyID() }
                        }
                        .id(position)
                    }
                }
                .padding(5)
            }
            .onChange(of: focus) { _, value in
                proxy.scrollTo(max(value, actions.count))
            }
        }
    }

    private func notify(_ text: String) {
        notice = text
        noticeID += 1
    }

    private func start() {
        ConsoleSounds.play(.launch)
        onStart()
    }

    /// Silent here: the home's openPage plays .select, or .error when the game has no title ID.
    private func openSettings() {
        onSettings()
    }

    private func copyID() {
        ConsoleSounds.play(.select)
        UIPasteboard.general.string = game.titleId
        notify("Title ID copied")
    }

    private func navigate(_ event: MenuNavigation) {
        guard !ConsoleUIKit.isPresenting else { return }
        let buttons = actions
        let count = buttons.count
        var next = focus
        switch event {
        case .cancel:
            ConsoleSounds.play(.back)
            onClose()
            return
        case .confirm:
            if buttons.indices.contains(focus) { buttons[focus].run() }
            else if isTitleIDFocused(actionCount: count) { copyID() }
            else { ConsoleSounds.play(.bump) }
            return
        case .left: if focus < count { next -= 1 }
        case .right: if focus < count - 1 { next += 1 }
        case .up: if focus >= count { next = focus == count ? 0 : focus - 1 }
        case .down: next = focus < count ? count : focus + 1
        case .options: openSettings(); return
        }
        guard next != focus, (0..<(count + facts.count)).contains(next) else {
            edge += 1
            ConsoleSounds.play(.bump)
            return
        }
        withAnimation(ConsoleMotion.cursor(reduceMotion: reduceMotion)) { focus = next }
    }
}
