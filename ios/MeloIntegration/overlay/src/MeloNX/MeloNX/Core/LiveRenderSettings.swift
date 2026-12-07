//
//  LiveRenderSettings.swift
//  MeloNX
//
//  iOS integration: change render resolution and upscaler while a game runs.
//  Values use the same mapping as game launch (Options.effective*), and the
//  engine applies them between guest frames.
//

import SwiftUI
import Combine

final class LiveRenderSettings: ObservableObject {
    static let shared = LiveRenderSettings()

    struct ResolutionChoice: Identifiable, Hashable {
        let id: String
        let scale: Float
        /// nil for a custom Manual scale the session launched with.
        let preset: UpscalePreset?
    }

    enum SaveTarget {
        case game
        case global
    }

    static let presets: [UpscalePreset] = [.native, .ultraQuality, .quality, .balanced, .performance, .ultraPerformance]
    private static let customId = "custom"

    /// The settings the running session is using, including live changes.
    @Published private(set) var options: Options?
    private(set) var titleId: String?

    private init() {}

    func begin(_ options: Options, titleId: String) {
        self.options = options
        self.titleId = titleId
    }

    var isActive: Bool { options != nil }

    var filter: ScalingFilter { options?.scalingFilter ?? .bilinear }

    private var usesUpscaler: Bool { filter == .metalFx || filter == .fsr }

    var choices: [ResolutionChoice] {
        var list = Self.presets.map { ResolutionChoice(id: $0.rawValue, scale: $0.renderScale, preset: $0) }
        if let options, !options.usesUpscalePreset, Self.matchingPreset(options.resScale) == nil {
            list.append(ResolutionChoice(id: Self.customId, scale: options.resScale, preset: nil))
            list.sort { $0.scale > $1.scale }
        }
        return list
    }

    var selectedChoiceId: String {
        guard let options else { return UpscalePreset.native.rawValue }
        if options.usesUpscalePreset { return options.upscalePreset.rawValue }
        return Self.matchingPreset(options.resScale)?.rawValue ?? Self.customId
    }

    func label(for choice: ResolutionChoice, docked: Bool) -> String {
        let base: Float = docked ? 1080 : 720
        let lines = Int((base * choice.scale).rounded())
        let scale = String(format: "%.2fx", choice.scale)
        switch choice.preset {
        case .native?:
            return usesUpscaler ? "Native · 1.00x · no upscaling" : "Native · 1.00x · \(lines)p"
        case let preset?:
            return "\(preset.name) · \(scale) · ≈\(lines)p"
        case nil:
            return "Custom · \(scale) · ≈\(lines)p"
        }
    }

    @discardableResult
    func select(choiceId: String) -> Bool {
        guard let options, let choice = choices.first(where: { $0.id == choiceId }) else { return false }
        return apply(Self.settings(options, choice: choice))
    }

    @discardableResult
    func select(filter: ScalingFilter) -> Bool {
        guard var next = options,
              let choice = choices.first(where: { $0.id == selectedChoiceId }) else { return false }
        next.scalingFilter = filter
        return apply(Self.settings(next, choice: choice))
    }

    func saveTarget(_ controller: RyujinxController) -> SaveTarget {
        guard let titleId, controller.perSettings[titleId] != nil else { return .global }
        return .game
    }

    /// Writes the current choice to the settings this game launched from.
    func save(to controller: RyujinxController) {
        guard let options, let titleId else { return }
        if var gameSettings = controller.perSettings[titleId] {
            Self.copyRenderSettings(from: options, to: &gameSettings)
            controller.perSettings[titleId] = gameSettings
            controller.savePerGameConfig(titleId)
        } else {
            var globalSettings = controller.settings
            Self.copyRenderSettings(from: options, to: &globalSettings)
            controller.settings = globalSettings
            controller.saveConfig()
        }
    }

    private func apply(_ next: Options) -> Bool {
        let accepted = request_render_settings(next.effectiveRenderScale,
                                               Int32(next.effectiveScalingFilter.rawValue),
                                               next.effectiveMetalFxUpscaleFactor) != 0
        if accepted {
            options = next
        }
        return accepted
    }

    /// Presets apply to MetalFX and FSR, the same as in Settings. Other
    /// filters, and custom scales, use the Manual resolution scale.
    private static func settings(_ options: Options, choice: ResolutionChoice) -> Options {
        var next = options
        let upscaler = next.scalingFilter == .metalFx || next.scalingFilter == .fsr
        if upscaler, let preset = choice.preset {
            next.upscalePreset = preset
        } else {
            if upscaler {
                next.upscalePreset = .manual
            }
            next.resScale = choice.scale
        }
        return next
    }

    private static func copyRenderSettings(from source: Options, to target: inout Options) {
        target.resScale = source.resScale
        target.scalingFilter = source.scalingFilter
        target.upscalePreset = source.upscalePreset
    }

    private static func matchingPreset(_ scale: Float) -> UpscalePreset? {
        presets.first { abs($0.renderScale - scale) < 0.001 }
    }
}
