import SwiftUI

struct SettingsView: View {
    @Environment(ControlCenterStore.self) private var store
    @AppStorage("KM16.overlayFloating") private var overlayFloating = false
    @State private var bundleIDs = ""
    @State private var summary = ""
    @State private var applyError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Settings").font(.system(size: 28, weight: .semibold, design: .rounded))
                    Text("Profile matching, the overlay, and local storage.").foregroundStyle(.secondary)
                }
                matching
                overlay
                storage
            }
            .padding(32)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .onAppear(perform: syncFields)
        // Undo, redo and import can change these without switching profiles; binding edits must not
        // overwrite text typed here.
        .onChange(of: store.document.activeProfileID) { _, _ in syncFields() }
        .onChange(of: store.activeProfile.summary) { _, _ in syncFields() }
        .onChange(of: store.activeProfile.matchingBundleIDs) { _, _ in syncFields() }
        .onChange(of: bundleIDs) { _, _ in applyError = nil }
    }

    private var matching: some View {
        StudioSection("Profile matching", subtitle: "Switch profiles when the foreground app changes.") {
            Toggle("Match the foreground app automatically", isOn: Bindable(store).automaticProfileMatchingEnabled)
            if let override = store.manualProfileOverrideID,
               let profile = store.document.profiles.first(where: { $0.id == override }) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Manual selection")
                        Text(profile.name).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Resume automatic matching") { store.clearManualOverride() }.controlSize(.small)
                }
            }
            HStack {
                Text("Current foreground app").foregroundStyle(.secondary)
                Spacer()
                Text(store.lastForegroundBundleID ?? "Not checked").textSelection(.enabled)
            }
            .font(.caption)
            Button("Match foreground app now") { store.matchForegroundApplication() }.controlSize(.small)
            Divider()
            TextField("Profile summary", text: $summary, axis: .vertical).lineLimit(2...4)
            TextField("Bundle identifiers", text: $bundleIDs, axis: .vertical).lineLimit(2...5)
            HStack {
                Text("Separate identifiers with commas or new lines.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Apply") {
                    let applied = store.updateActiveProfile(
                        summary: summary,
                        matchingBundleIDs: bundleIDs.split(whereSeparator: { $0 == "," || $0 == "\n" })
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    )
                    applyError = applied ? nil : store.statusMessage
                }
                .buttonStyle(.borderedProminent).tint(StudioStyle.accent)
            }
            if let applyError {
                Label(applyError, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var overlay: some View {
        StudioSection("Overlay", subtitle: "A compact reference window for the active profile.") {
            Toggle("Keep overlay above normal windows", isOn: $overlayFloating)
        }
    }

    private var storage: some View {
        StudioSection("Storage", subtitle: "Save changes to your local profile library.") {
            Text(store.persistence.url.path)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioSurface(cornerRadius: 10)
            if let recovery = store.recoveryMessage {
                Label(recovery, systemImage: "arrow.counterclockwise.circle").font(.caption).foregroundStyle(.secondary)
            }
            Button("Show recovery files") { store.revealRecoveryFiles() }.controlSize(.small)
        }
    }

    private func syncFields() {
        applyError = nil
        summary = store.activeProfile.summary
        bundleIDs = store.activeProfile.matchingBundleIDs.joined(separator: ", ")
    }
}
