import AppKit
import SwiftUI

enum AppearancePreference: String, CaseIterable {
    case auto, light, dark, custom

    static let storageKey = "appearancePreference"
    static let greyKey = "customAppearanceGrey"
    static let defaultGrey = 0.35
    static let greyRange = 0.1...0.94

    var title: String {
        switch self {
        case .auto: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        case .custom: "Custom Grey"
        }
    }

    static var storedGrey: Double {
        let saved = UserDefaults.standard.object(forKey: Self.greyKey) as? Double ?? defaultGrey
        return min(max(saved, Self.greyRange.lowerBound), Self.greyRange.upperBound)
    }

    static var stored: Self {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .dark
    }

    @MainActor func apply(grey: Double) {
        let name: NSAppearance.Name?
        switch self {
        case .auto: name = nil
        case .light: name = .aqua
        case .dark: name = .darkAqua
        case .custom: name = Theme.usesDarkText(grey) ? .aqua : .darkAqua
        }
        if NSApp.appearance?.name != name {
            NSApp.appearance = name.flatMap(NSAppearance.init(named:))
        }
    }
}

struct AppearanceCommands: Commands {
    @AppStorage(AppearancePreference.storageKey) private var appearance: AppearancePreference = .dark

    var body: some Commands {
        CommandMenu("Appearance") {
            Picker(selection: Binding(
                get: { appearance },
                set: { choice in
                    appearance = choice
                    choice.apply(grey: AppearancePreference.storedGrey)
                }
            )) {
                ForEach(AppearancePreference.allCases, id: \.self) { choice in
                    Text(choice.title).tag(choice)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)

            // The SwiftUI scene owns this menu. AppKit supplies its interactive row.
            Button(GreyMenuSlider.itemTitle) {
                appearance = .custom
                appearance.apply(grey: AppearancePreference.storedGrey)
            }
        }
    }
}

@MainActor
final class GreyMenuSlider: NSObject {
    static let itemTitle = "Adjust Custom Grey"

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(menuTracking(_:)),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    @objc private func menuTracking(_ note: Notification) {
        guard let menu = note.object as? NSMenu, menu.title == "Appearance" else { return }
        install(in: menu)
    }

    func install(in menu: NSMenu?) {
        guard let item = menu?.item(withTitle: Self.itemTitle), item.view == nil else { return }
        let slider = NSSlider(value: AppearancePreference.storedGrey,
                              minValue: AppearancePreference.greyRange.lowerBound,
                              maxValue: AppearancePreference.greyRange.upperBound,
                              target: self, action: #selector(changeGrey))
        slider.isContinuous = true
        slider.setAccessibilityLabel("Custom Grey")
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 184, height: 28))
        slider.frame = NSRect(x: 18, y: 5, width: 148, height: 18)
        slider.autoresizingMask = [.width]
        row.addSubview(slider)
        item.view = row
    }

    @objc private func changeGrey(_ sender: NSSlider) {
        UserDefaults.standard.set(sender.doubleValue, forKey: AppearancePreference.greyKey)
        if AppearancePreference.stored != .custom {
            UserDefaults.standard.set(AppearancePreference.custom.rawValue, forKey: AppearancePreference.storageKey)
        }
        AppearancePreference.custom.apply(grey: sender.doubleValue)
    }
}
