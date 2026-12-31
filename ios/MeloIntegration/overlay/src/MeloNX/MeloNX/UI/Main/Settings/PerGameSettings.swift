//
//  PerGameSettings.swift
//  MeloNX
//
//  Ryu integration: a game's own settings in the classic layout. Replaces MeloNX's page, which repeated
//  almost all of Settings. It has the same options as the console page; see GameOptions.swift.
//

import SwiftUI

struct PerGameSettingsView: View {
    @EnvironmentObject var ryujinxController: RyujinxController
    @StateObject private var nativeSettingsManager: NativeSettingsManager
    @Environment(\.dismiss) private var dismiss
    @State private var shaders: ShaderStorage?
    @State private var confirmsReset = false
    let titleId: String

    init(_ titleId: String) {
        self._nativeSettingsManager = StateObject(wrappedValue: NativeSettingsManager(titleId, true))
        self.titleId = titleId
    }

    private var game: GameInfo? { ryujinxController.games.first { $0.titleId == titleId } }

    private var config: Binding<Options> {
        Binding(
            get: { ryujinxController.perSettings[titleId] ?? ryujinxController.settings },
            set: {
                ryujinxController.editGameSettings(titleId, to: $0)
            }
        )
    }

    private var currentResolution: String {
        let base: Float = config.wrappedValue.disableDockedMode ? 720 : 1080
        return (base * config.wrappedValue.effectiveRenderScale).toOneDecimalString() + "p"
    }

    private let memoryManagerModes: [(MemoryManagerMode, String)] = [
        (.hostMapped, "Host (fast)"),
        (.hostMappedUnsafe, "Host Unchecked (fast, unstable / unsafe)"),
        (.softwarePageTable, "Software (slow)"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                summarySection
                pictureSection
                speedSection
                regionSection
                fixesSection
                shadersSection
            }
            .tint(.orange)
            .navigationTitle("Only for This Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reset") { confirmsReset = true }
                        .disabled(!ryujinxController.hasPerGameConfig(titleId))
                }
            }
            .alert("Use Normal Settings?", isPresented: $confirmsReset) {
                Button("Cancel", role: .cancel) {}
                Button("Use Normal Settings", role: .destructive) {
                    if ryujinxController.removePerGameConfig(titleId) {
                        nativeSettingsManager.reset()
                        dismiss()
                    }
                }
            } message: {
                Text("Everything you changed for this game only is removed. This cannot be undone.")
            }
        }
        .onAppear { ryujinxController.loadPerGameConfig(titleId) }
        .onDisappear { ryujinxController.finishPerGameEditing(titleId) }
        .task { shaders = await ShaderStorage.load(titleId: titleId) }
    }

    private var summarySection: some View {
        let changed = ryujinxController.gameChanges(titleId).count
        return Section {
            HStack(spacing: 12) {
                if let icon = game?.icon {
                    Image(uiImage: icon)
                        .resizable()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(game?.titleName ?? titleId).font(.headline)
                    Text(changed == 0 ? "Follows your normal settings" : "\(changed) set for this game")
                        .font(.subheadline)
                        .foregroundStyle(changed == 0 ? Color.secondary : Color.orange)
                }
            }
        } footer: {
            Text("Anything you don't change here follows Settings.")
        }
    }

    private var pictureSection: some View {
        Section("Picture") {
            if config.wrappedValue.usesUpscalePreset {
                let scale = config.wrappedValue.effectiveRenderScale
                LabeledContent("Render Resolution", value: "\u{2248}\(currentResolution) \u{00B7} \(String(format: "%.2f", scale))x")
            } else {
                SliderRow("Resolution Scale", value: config.resScale, range: 0.1...4.0, step: 0.05,
                          minLabel: "0.1x", maxLabel: "4.0x", extended: "(\(currentResolution))")
            }
            NativeToggleRow("Docked Mode", icon: "dock.rectangle",
                            isOn: config.disableDockedMode.reversed,
                            info: "Docked mode emulates the console connected to a TV, improving graphics. Disabling emulates handheld mode. Leave OFF if unsure.")

            Picker("Scaling Filter", selection: config.scalingFilter) {
                ForEach(ScalingFilter.allCases.filter {
                    config.wrappedValue.graphicsBackend == .vulkan || $0 != .metalFx
                }, id: \.self) { filter in
                    Text(filter.displayName).tag(filter)
                }
            }
            if config.wrappedValue.scalingFilter == .fsr || config.wrappedValue.scalingFilter == .metalFx {
                UpscalePresetControl(preset: config.upscalePreset)
            }
            if config.wrappedValue.scalingFilter == .fsr && config.wrappedValue.upscalePreset != .native {
                let level = Binding<Float>(
                    get: { Float(config.wrappedValue.scalingFilterLevel) },
                    set: { config.wrappedValue.scalingFilterLevel = Int32($0) }
                )
                SliderRow("Filter Sharpness", value: level, range: 0...100.0, step: 1.0,
                          minLabel: "0%", maxLabel: "100%", format: "%.0f")
            }
            if config.wrappedValue.scalingFilter == .metalFx && config.wrappedValue.upscalePreset == .manual {
                MetalFxScaleControl(value: config.metalFxUpscaleFactor)
            }

            Picker("Anti-Aliasing", selection: config.antiAliasing) {
                ForEach(AntiAliasing.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            SliderRow("Max Anisotropic Filtering", value: config.maxAnisotropy, range: -1...16.0, step: 0.1,
                      minLabel: "Auto", maxLabel: "16x", format: "%.1f")
            Picker("Aspect Ratio", selection: config.aspectRatio) {
                ForEach(AspectRatio.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
        }
    }

    private var speedSection: some View {
        Section("Speed") {
            let mode = Binding<VSyncMode>(
                get: { config.wrappedValue.vSyncMode },
                set: {
                    config.wrappedValue.vSyncMode = $0
                    config.wrappedValue.disableVSync = $0 == .unbounded
                }
            )
            Picker("VSync Mode", selection: mode) {
                ForEach(VSyncMode.allCases) { Text($0.displayName).tag($0) }
            }
            if config.wrappedValue.vSyncMode == .switchMode {
                NativeToggleRow("Limit to 60 FPS", icon: "speedometer",
                                isOn: config.limitSwitchVSyncTo60,
                                info: "Prevents catch-up bursts while using Standard VSync. Relaunch the game to apply.")
            }
            if config.wrappedValue.vSyncMode == .custom {
                let frames = Binding<Float>(
                    get: { Float(config.wrappedValue.customVSyncInterval / 2) },
                    set: { config.wrappedValue.customVSyncInterval = max(1, Int32($0.rounded() * 2)) }
                )
                SliderRow("Custom VSync FPS", value: frames, range: 1...360, step: 1,
                          minLabel: "1", maxLabel: "360", format: "%.0f", suffix: "")
            }
            NativeToggleRow("Async Shader Compilation (EXPERIMENTAL)", icon: "bolt.horizontal.circle",
                            isOn: config.enableAsyncShaderCompilation,
                            info: "Compiles Vulkan shader pipelines in the background to reduce stalls. Newly seen effects may appear after compilation finishes. May break graphics or cause crashes in some games.")
            NativeToggleRow("Macro HLE", icon: "gearshape",
                            isOn: config.disableMacroHLE.reversed,
                            info: "High-level emulation of GPU Macro code. Improves performance but may cause graphical glitches. Leave OFF if unsure.")
        }
    }

    private var regionSection: some View {
        Section("Language & Online") {
            Picker("System Language", selection: config.systemLanguage) {
                ForEach(Array(SystemLanguage.allCases), id: \.self) { Text($0.displayName).tag($0) }
            }
            Picker("Region", selection: config.systemRegion) {
                ForEach(Array(NativeRegionCode.allCases), id: \.self) { Text($0.displayName).tag($0) }
            }
            NativeToggleRow("Guest Internet Access / LAN Mode", icon: "wifi.router.fill",
                            isOn: config.enableInternetAccess,
                            info: "Allows the emulated app to connect to the Internet. LAN mode games can connect across devices on the same network, including real consoles. Does NOT connect to official online services. May cause crashes in some games. Leave OFF if unsure.")
            NativeToggleRow("ldn_mitm", icon: "ipad.sizes",
                            isOn: config.ldnMitm,
                            info: "Modifies local wireless to function as LAN, allowing same-network connections with other Ryujinx instances and modded consoles with ldn_mitm installed. All players must be on the same game version. Leave OFF if unsure.")
        }
    }

    private var fixesSection: some View {
        // Kept as in Settings (a byte count compared with 5723), so behaviour does not change.
        let lowMemory = ProcessInfo.processInfo.physicalMemory < 5723
        return Section {
            Picker("Memory Manager Mode", selection: config.memoryManagerMode) {
                ForEach(memoryManagerModes, id: \.0.rawValue) { mode, name in
                    Text(name).tag(mode)
                }
            }
            NativeToggleRow("Host Memory Budget Tracking", icon: "memorychip",
                            isOn: config.enableHostMemoryBudgetTracking,
                            info: "Sizes the texture and buffer caches from how much memory this app may actually use, and shrinks them when the system asks for memory back. Turn OFF if this game renders a blank or white screen, or loses geometry after a few seconds.")
            NativeToggleRow("Texture Recompression", icon: "arrow.down.and.line.horizontal.and.arrow.up",
                            isOn: config.enableTextureRecompression,
                            info: "Re-compresses textures that your GPU can't use directly instead of storing them uncompressed. Uses much less memory at a small cost in quality and texture loading time. Leave ON if unsure.")
            NativeToggleRow("Ignore Missing Services", icon: "waveform.path",
                            isOn: config.ignoreMissingServices,
                            info: "Ignores unimplemented system services. May help bypass crashes on certain games. Leave OFF if unsure.")
            NativeToggleRow("Expand Guest RAM", icon: "memorychip.fill",
                            isOn: config.expandRAM,
                            info: "Uses an alternative memory mode with 8 GiB DRAM to mimic a development unit. Only useful for high-res texture packs or 4K mods. Does NOT improve performance. Leave OFF if unsure.")
                .disabled(lowMemory)
        } header: {
            Text("Fixes")
        } footer: {
            Text("Try these if the game has problems.")
        }
    }

    private var shadersSection: some View {
        Section("Shaders") {
            LabeledContent("Space Used", value: shaders?.sizeText ?? "\u{2014}")
            LabeledContent("Saved Shaders", value: shaders.map { $0.count.formatted() } ?? "\u{2014}")
        }
    }
}
