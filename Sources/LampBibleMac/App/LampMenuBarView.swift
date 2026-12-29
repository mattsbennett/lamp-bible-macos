import LampCore
import SwiftUI

/// The day and its readings in the chosen plans, from the menu bar. A reading
/// opens as Go’s Today’s Readings opens it.
struct LampMenuBarView: View {
    var windows = CommandPaletteWindows.registry
    var comeForward: @MainActor () -> Void = Self.bringLampForward
    @Environment(\.openWindow) private var openWindow
    /// Closes the extra, which would otherwise lie over what it opened.
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: LibraryModel

    var body: some View {
        let shelf = windows.shelf
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lamp Bible").font(.headline)
                    Text(shelf.today.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Lamp Bible", systemImage: "arrow.up.forward.app") {
                    dismiss()
                    comeForward()
                    windows.showLibrary { openWindow(id: "reader") }
                }
                .labelStyle(.iconOnly)
            }

            Divider()
            if !shelf.readings.isEmpty {
                ForEach(shelf.readings, id: \.planID) { plan in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(plan.planName).font(.subheadline.weight(.semibold))
                        ForEach(plan.readings) { reading in
                            Button(reading.displayDescription) { open(reading, in: plan) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            } else if !model.hasReadLibrary || shelf.isLoadingReadings {
                ProgressView("Loading readings…")
            } else {
                Text("No reading-plan assignments for today.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 330)
        // With no window open, nothing else has the library read.
        .task { model.start() }
    }

    private func open(_ reading: LampPlanReading, in plan: PlanReadingMode) {
        var mode = plan
        mode.activeReadingID = reading.id
        dismiss()
        comeForward()
        windows.send(.route(.planReading(mode))) { openWindow(id: "reader") }
    }

    /// Another app is in front as a rule while this shows. Lamp may be hidden
    /// too: none of its windows then counts as visible, so another would be
    /// opened.
    private static func bringLampForward() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        NSApp.activate()
    }
}
