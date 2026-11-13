import SwiftUI

/// Feeds `BoardSelectionStore.target` to the services that act on it. A
/// modifier of its own, rather than part of the `App` body, so a test can
/// mount exactly what the app mounts.
struct ControlTargetWiring: ViewModifier {
    let selection: BoardSelectionStore
    let fanOut: GroupControlFanOut
    let autoConnector: GroupAutoConnector
    let autoCycler: GroupAutoCycler
    /// Distinguishes the launch-time restore of `selection.target` (the
    /// `onChange(initial: true)` first call) from every later, genuine
    /// change — see `GroupControlFanOut.setTarget`.
    @State private var hasRestoredControlTarget = false

    func body(content: Content) -> some View {
        content.onChange(of: selection.target, initial: true) { oldTarget, newTarget in
            // The very first call (`initial: true`) is a launch-time
            // restore of the persisted target, not a user choice —
            // `isExplicit: false` so it never force-selects a primary
            // the user didn't pick (F6: only explicit choices switch
            // control). Every later call is a real change to the
            // stored value, i.e. an explicit selection.
            let isExplicitChange = hasRestoredControlTarget
            autoCycler.controlTargetDidChange(from: oldTarget, to: newTarget)
            fanOut.setTarget(newTarget, isExplicit: isExplicitChange)
            hasRestoredControlTarget = true
            // Auto-connect every member of a freshly-targeted group —
            // both an explicit "控制对象" choice and this launch-time
            // restore (requirement: "切换到多板组时自动连接多个板子" and "on
            // app launch/foreground when the persisted target is a
            // group"). Only an explicit change clears user-
            // disconnect blocks and retry caps.
            if !MacHardwareTestLaunch.isActive {
                autoConnector.setTarget(newTarget, isExplicit: isExplicitChange)
            }
            // "target → single" stop condition: leaving group control
            // must not leave the cycler still sending to the old
            // primary underneath the now-single-board UI.
            if newTarget == .single { autoCycler.stop() }
        }
    }
}
