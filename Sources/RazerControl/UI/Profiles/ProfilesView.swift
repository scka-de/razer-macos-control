import SwiftUI

// MARK: - Profiles View
//
// Profiles are snapshots of what the app drives: lighting, DPI, key and mouse
// mappings, and the learned device chords. They are stored per device PID, so
// only the profiles of the selected device are listed.

struct ProfilesView: View {
    @EnvironmentObject var deviceManager: DeviceManager

    @State private var newName = ""
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var status: String?

    private var device: ConnectedDevice? { deviceManager.selectedDevice }

    private var profiles: [DeviceProfile] {
        guard let device else { return [] }
        return deviceManager.profileManager.profiles(for: device)
            .sorted { $0.createdAt < $1.createdAt }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                if device == nil {
                    RazerStatusBadge(status: .disconnected, label: "No device selected")
                        .padding(.horizontal, 24)
                } else {
                    saveCurrentCard
                    profileListCard
                }
            }
            .padding(.vertical, 20)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Profiles")
                    .font(RazerFont.title(20))
                    .foregroundColor(.razerTextPrimary)
                Text(device.map { "Saved setups for \($0.name)" }
                     ?? "Connect a device to manage profiles")
                    .font(RazerFont.body())
                    .foregroundColor(.razerTextSecondary)
            }
            Spacer()
            if let status {
                Text(status)
                    .font(RazerFont.caption(11))
                    .foregroundColor(.razerSuccess)
            }
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Save Current

    private var saveCurrentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            RazerSectionHeader("Save current setup", subtitle: "Lighting, DPI, mappings")

            HStack(spacing: 10) {
                TextField("Profile name", text: $newName)
                    .textFieldStyle(.plain)
                    .font(RazerFont.body(13))
                    .foregroundColor(.razerTextPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.razerBg)
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.razerBorder, lineWidth: 1))
                    )
                    .onSubmit(saveCurrent)

                Button("Save", action: saveCurrent)
                    .buttonStyle(.razerPrimary)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .razerCard()
        .padding(.horizontal, 24)
    }

    // MARK: - Profile List

    private var profileListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            RazerSectionHeader("Saved profiles", subtitle: "\(profiles.count) for this device")

            if profiles.isEmpty {
                Text("No profiles yet — save the current setup above.")
                    .font(RazerFont.body(12))
                    .foregroundColor(.razerTextTertiary)
                    .padding(.vertical, 6)
            } else {
                ForEach(profiles) { profile in
                    profileRow(profile)
                }
            }
        }
        .razerCard()
        .padding(.horizontal, 24)
    }

    private func profileRow(_ profile: DeviceProfile) -> some View {
        let isActive = deviceManager.profileManager.activeProfileId == profile.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle()
                    .fill(isActive ? Color.razerGreen : Color.razerBorder)
                    .frame(width: 6, height: 6)

                if renaming == profile.id {
                    TextField("Name", text: $renameText)
                        .textFieldStyle(.plain)
                        .font(RazerFont.body(13))
                        .foregroundColor(.razerTextPrimary)
                        .onSubmit { commitRename(profile) }
                } else {
                    Text(profile.name)
                        .font(RazerFont.body(13))
                        .foregroundColor(.razerTextPrimary)
                }

                Spacer()

                if renaming == profile.id {
                    Button("Done") { commitRename(profile) }
                        .buttonStyle(.razerSecondary)
                } else {
                    Button("Apply") { apply(profile) }
                        .buttonStyle(.razerPrimary)
                    Button("Rename") {
                        renaming = profile.id
                        renameText = profile.name
                    }
                    .buttonStyle(.razerSecondary)
                    Button("Duplicate") {
                        _ = deviceManager.profileManager.duplicateProfile(profile)
                        flash("Duplicated")
                    }
                    .buttonStyle(.razerSecondary)
                    Button("Delete") {
                        deviceManager.profileManager.deleteProfile(profile)
                        flash("Deleted")
                    }
                    .buttonStyle(.razerSecondary)
                }
            }

            Text(summary(profile))
                .font(RazerFont.mono(10))
                .foregroundColor(.razerTextTertiary)
                .padding(.leading, 16)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isActive ? Color.razerGreenSubtle : Color.clear)
        )
    }

    private func summary(_ profile: DeviceProfile) -> String {
        var parts = [profile.lighting.effect]
        if let dpi = profile.dpi { parts.append("\(dpi) DPI") }
        let mouseCount = profile.mouseMappings?.count ?? 0
        if mouseCount > 0 { parts.append("\(mouseCount) mouse") }
        if !profile.keyMappings.isEmpty { parts.append("\(profile.keyMappings.count) keys") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Actions

    private func saveCurrent() {
        guard let device else { return }
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        _ = deviceManager.captureProfile(named: name, for: device)
        newName = ""
        flash("Saved")
    }

    private func apply(_ profile: DeviceProfile) {
        guard let device else { return }
        deviceManager.applyProfile(profile, to: device)
        flash("Applied \(profile.name)")
    }

    private func commitRename(_ profile: DeviceProfile) {
        var updated = profile
        updated.name = renameText.trimmingCharacters(in: .whitespaces)
        if !updated.name.isEmpty { deviceManager.profileManager.updateProfile(updated) }
        renaming = nil
    }

    private func flash(_ message: String) {
        status = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if status == message { status = nil }
        }
    }
}
