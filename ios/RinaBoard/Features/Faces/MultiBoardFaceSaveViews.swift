import SwiftUI
import RinaCore

@MainActor
struct FaceSaveDestinationSelection {
    let availableIDs: Set<String>
    private(set) var selectedIDs: Set<String>
    init(destinations: [FrozenFaceSaveDestination], currentID: String?) {
        availableIDs = Set(destinations.map(\.id))
        selectedIDs = []
        if let currentID, availableIDs.contains(currentID) { selectedIDs.insert(currentID) }
    }
    static func requiresPicker(_ destinations: [FrozenFaceSaveDestination], activeConnection: BoardConnection) -> Bool {
        destinations.count > 1 || destinations.first.map { $0.connection !== activeConnection } == true
    }
    var allSelected: Bool { !availableIDs.isEmpty && selectedIDs == availableIDs }
    mutating func setAll(_ selected: Bool) { selectedIDs = selected ? availableIDs : [] }
    mutating func set(_ id: String, selected: Bool) {
        guard availableIDs.contains(id) else { return }
        if selected { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
    }
}
