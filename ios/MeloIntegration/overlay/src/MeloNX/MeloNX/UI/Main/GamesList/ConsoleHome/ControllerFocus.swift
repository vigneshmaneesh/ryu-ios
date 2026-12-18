//
//  ControllerFocus.swift
//  MeloNX
//
//  MainViewController is a GCEventViewController with controllerUserInteractionEnabled = false:
//  game controller input reaches the app's GameController handlers only while it, or something
//  inside it, is the first responder. Sheets, document pickers and alerts take the first
//  responder away and UIKit does not always hand it back when they close, which left the
//  controller dead on the home screen while touch still worked. This puts it back.
//

import Foundation
import GameController
import UIKit

/// Give the GCEventViewController an actual first-responder subview. The
/// hosting controller can replace its SwiftUI focus views on every transition.
final class ConsoleResponderView: UIView {
    override var canBecomeFirstResponder: Bool { true }
}

extension MainViewController {
    /// The app's controller-capture view controller (set in viewDidLoad).
    static weak var current: MainViewController?

    /// Gives controller input back to the app. Retries briefly, because a closing sheet still
    /// holds the first responder until its dismissal animation ends.
    static func reclaimControllerInput() {
        Task { @MainActor in
            current?.claimControllerInputIfFree()
            try? await Task.sleep(for: .milliseconds(350))
            current?.claimControllerInputIfFree()
            try? await Task.sleep(for: .milliseconds(550))
            current?.claimControllerInputIfFree()
        }
    }

    /// Do not interrupt editing, controller mapping, or a system picker.
    func claimControllerInputIfFree() {
        guard isViewLoaded, view.window?.isKeyWindow == true, presentedViewController == nil,
              UIApplication.shared.applicationState == .active else { return }

        guard !controllerResponder.isFirstResponder,
              !(UIResponder.ryuCurrentFirstResponder() is UITextInput) else { return }
        if !controllerResponder.becomeFirstResponder() { becomeFirstResponder() }
    }

    /// Safety net: once a second, while nothing is presented over the app, make sure controller
    /// input still reaches it (covers UIKit alerts and anything else that steals focus).
    func startControllerFocusWatch() {
        controllerResponder.accessibilityElementsHidden = true
        view.insertSubview(controllerResponder, at: 0)
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                self.claimControllerInputIfFree()
            }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)

        NotificationCenter.default.addObserver(self, selector: #selector(ryuDidBecomeActive(_:)),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func ryuDidBecomeActive(_ notification: Notification) {
        MainViewController.reclaimControllerInput()
    }
}

extension UIResponder {
    private static weak var ryuFoundFirstResponder: UIResponder?

    /// The current first responder, found by sending an action to the nil target.
    static func ryuCurrentFirstResponder() -> UIResponder? {
        ryuFoundFirstResponder = nil
        UIApplication.shared.sendAction(#selector(ryuReportFirstResponder), to: nil, from: nil, for: nil)
        return ryuFoundFirstResponder
    }

    @objc private func ryuReportFirstResponder() {
        UIResponder.ryuFoundFirstResponder = self
    }
}
