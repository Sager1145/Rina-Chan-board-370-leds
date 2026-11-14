import SwiftUI

extension View {
    /// Styles a `Section` header as a small secondary heading.
    ///
    /// iOS 26 and later draw grouped-list headers in the rows' own text size,
    /// so in the Settings lists — rows of plain labels with compact section
    /// spacing — a header reads as one more row that cannot be tapped. This
    /// is the header style of iOS 17 and 18, where it changes nothing.
    func smallSectionHeading() -> some View {
        #if targetEnvironment(macCatalyst)
        // A Mac's grouped headings are small and bold, not a smaller row.
        font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).textCase(nil)
        #else
        font(.footnote).foregroundStyle(.secondary)
        #endif
    }
}
