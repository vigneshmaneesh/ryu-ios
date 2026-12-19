//
//  ConsoleLoadingView.swift
//  MeloNX
//
//  Ryu integration: the console-style launch screen. It continues the home screen's fade to
//  black with the game's cover, its title, a thin shader/PTC progress bar and a small spinner.
//  Shown by EmulationView while Settings > Console Home is on, in place of LoadingOverlayView.
//
//  Mounted during emulation, so it is visual only: no controller listener, no gestures and no
//  UIKit presentations. Progress comes from the same LoadingOverlayViewModel (and so the same
//  "ProgressWithPTCorShaderCache" callback) as the classic overlay; only one of the two is
//  ever on screen, so the callback has a single owner.
//

import SwiftUI
import UIKit
import Combine
import Foundation

struct ConsoleLoadingView: View {
    let game: GameInfo?

    @StateObject private var vm = LoadingOverlayViewModel()
    @State private var contentVisible = false
    @State private var registered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The same light blue as the console palette's title colour.
    private static let fillColor = Color(red: 0.47, green: 0.68, blue: 1.0)

    init(game: GameInfo?) {
        self.game = game
    }

    var body: some View {
        if vm.isLoading {
            ZStack {
                Color.black
                    .ignoresSafeArea()

                GeometryReader { geo in
                    layout(in: geo.size)
                }
            }
            .fontDesign(.rounded)
            .statusBarHidden(true)
            .onAppear(perform: start)
        }
    }

    // MARK: Layout

    private func layout(in size: CGSize) -> some View {
        let side = coverSide(for: size)
        let barWidth = progressWidth(side: side, size: size)
        let visible = contentVisible
        let still = reduceMotion

        return ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                cover(side: side)

                Text(titleText)
                    .font(.system(size: titleSize(side: side), weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: max(barWidth, side * 1.6))
                    .padding(.top, max(12, side * 0.12))
                    .accessibilityLabel("Loading \(titleText)")

                progress(width: barWidth)
                    .padding(.top, 18)
            }
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible || still ? 1 : 0.96)
            .frame(width: size.width, height: size.height)

            spinner
                .padding(.trailing, 24)
                .padding(.bottom, 20)
        }
        .frame(width: size.width, height: size.height)
    }

    private func coverSide(for size: CGSize) -> CGFloat {
        let raw = min(size.width, size.height) * 0.32
        return min(max(raw, 96), 320)
    }

    private func progressWidth(side: CGFloat, size: CGSize) -> CGFloat {
        let wanted = max(side * 1.5, 180)
        let available = max(size.width - 64, 120)
        return min(wanted, available)
    }

    private func titleSize(side: CGFloat) -> CGFloat {
        min(max(side * 0.13, 17), 28)
    }

    private var titleText: String {
        guard let game, !game.titleName.isEmpty else { return "Game" }
        return game.titleName
    }

    // MARK: Cover

    private func cover(side: CGFloat) -> some View {
        let radius = side * 0.10
        return coverArt(side: side)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func coverArt(side: CGFloat) -> some View {
        if let image = coverImage {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            ZStack {
                Color(white: 0.16)
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: side * 0.24))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
    }

    private var coverImage: UIImage? {
        guard let game else { return nil }
        return ConsoleIconCache.image(for: game) ?? game.icon
    }

    // MARK: Progress

    /// Shader or PTC progress, as the engine reports it. The space stays reserved while it is hidden,
    /// so the cover and title do not jump when the bar appears.
    private func progress(width: CGFloat) -> some View {
        let showing = vm.isShaderOrPTC
        let ratio = progressRatio

        return VStack(spacing: 8) {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.15))
                Capsule()
                    .fill(Self.fillColor)
                    .frame(width: width * ratio)
            }
            .frame(width: width, height: 4)
            .animation(.linear(duration: 0.12), value: ratio)

            Text(progressText)
                .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(1)
        }
        .opacity(showing ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: showing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progressText)
        .accessibilityHidden(!showing)
    }

    private var progressRatio: CGFloat {
        let total = CGFloat(max(vm.totalProgress, 1))
        let ratio = CGFloat(vm.currentProgress) / total
        return min(max(ratio, 0), 1)
    }

    /// e.g. "Shaders 123 / 456" or "PTC 12 / 3400".
    private var progressText: String {
        "\(vm.loadingType) \(vm.currentProgress) / \(vm.totalProgress)"
    }

    // MARK: Spinner

    private var spinner: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .controlSize(.regular)
            .tint(Color.white.opacity(0.85))
            .accessibilityLabel("Loading")
    }

    // MARK: Lifecycle

    private func start() {
        if !registered {
            registered = true
            vm.setupLoading()
            vm.isAnimating = true
        }
        let animation: Animation = reduceMotion
            ? .easeOut(duration: 0.2)
            : .spring(response: 0.45, dampingFraction: 0.9).delay(0.05)
        withAnimation(animation) {
            contentVisible = true
        }
    }
}
