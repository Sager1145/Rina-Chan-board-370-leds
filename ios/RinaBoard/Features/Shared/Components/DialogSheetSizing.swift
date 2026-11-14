import SwiftUI

extension View {
    /// Sizes a dialog hosted in a sheet to its content, so a short question
    /// is a small box and not a tall form sheet with the text in the middle.
    /// Mac Catalyst hosts its confirmations and error notices this way (a
    /// system alert can paint blank there); other platforms use real alerts.
    func dialogSheetSizing() -> some View {
        modifier(DialogSheetSizing())
    }
}

private struct DialogSheetSizing: ViewModifier {
    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .modifier(FittedSheetSizing())
    }
}

private struct FittedSheetSizing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.fitted)
        } else {
            content
        }
    }
}
