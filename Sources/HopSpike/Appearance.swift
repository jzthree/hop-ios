import SwiftUI
import UIKit

// The app's appearance, chosen in ONE place: the wall's ⋯ menu → Appearance
// (Jian, 2026-12-05: "make a dark theme" — the dark theme was there all
// along, but its only switch was a toggle deep in a terminal's menu, and his
// phone had been left on Light). Dark is the default; Light and Match iPhone
// are the other two.
//
// `termLight` stays the one bool every surface reads (terminal palette,
// chrome, math sheet — see HopApp). The app root derives it from this
// choice, and from the iPhone's own setting under Match iPhone.
enum AppAppearance: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    static let key = "appearance"

    var title: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "Match iPhone"
        }
    }
    var icon: String {
        switch self {
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    /// Whether the app draws light, given the iPhone's own setting.
    func isLight(systemLight: Bool) -> Bool {
        switch self {
        case .dark: return false
        case .light: return true
        case .system: return systemLight
        }
    }
}

/// Reports the iPhone's OWN light/dark setting, at once and on every change.
/// The window scene's trait, not a view's: the app's preferredColorScheme
/// overrides the window and everything in it, so a view only ever reports
/// the app's choice back.
struct SystemStyleProbe: UIViewRepresentable {
    var onChange: (Bool) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.onChange = onChange
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: ProbeView, context: Context) { v.onChange = onChange }

    final class ProbeView: UIView {
        var onChange: ((Bool) -> Void)?
        private weak var observed: UIWindowScene?
        private var registration: UITraitChangeRegistration?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene, scene !== observed else { return }
            if let registration, let observed { observed.unregisterForTraitChanges(registration) }
            observed = scene
            report(scene)
            registration = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                [weak self] (scene: UIWindowScene, _: UITraitCollection) in
                self?.report(scene)
            }
        }

        private func report(_ scene: UIWindowScene) {
            let light = scene.traitCollection.userInterfaceStyle == .light
            DispatchQueue.main.async { [weak self] in self?.onChange?(light) }
        }
    }
}
