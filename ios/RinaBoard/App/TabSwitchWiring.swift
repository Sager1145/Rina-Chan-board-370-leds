import SwiftUI

/// What the app does when the selected tab changes. A modifier of its own,
/// rather than part of `RootTabView`, so a test can mount exactly what the
/// app mounts.
///
/// Switching tabs shows another page. It starts, stops and changes no board's
/// output, so lip sync, a performance or a scroll keeps going over the tab
/// the person walked away from: the only reaction is remembering the tab.
struct TabSwitchWiring: ViewModifier {
    let tab: AppTab
    let restoreLastTab: Bool

    func body(content: Content) -> some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        content.onChange(of: tab) { _, tab in
            guard restoreLastTab else { return }
            UserDefaults.standard.set(tab.rawValue, forKey: AppSettingsKey.lastSelectedTab)
        }
    }
}
