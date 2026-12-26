import SwiftUI

/// Settings of the NAS downloads can be saved to (`NASFolder`).
struct NASFolderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue
    @State private var folder = NASFolder.saved ?? NASFolder()
    @State private var password = NASFolder.password
    @State private var isTesting = false
    @State private var problem: String?
    @State private var check = NASFolderCheck()

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(L10n.string("nas_title", fallback: "Save Downloads to a NAS"))
                        .font(.system(size: 36, weight: .bold))
                        .foregroundColor(.white)
                    SettingsGroup(
                        title: "WebDAV",
                        subtitle: L10n.string("nas_subtitle", fallback: "Turn on WebDAV on the NAS. A film is downloaded to the Apple TV first, then sent on, also while the Apple TV sleeps.")
                    ) {
                        SettingsNativeTextFieldRow(
                            title: L10n.string("nas_address", fallback: "Folder Address"),
                            subtitle: L10n.string("nas_address_subtitle", fallback: "Address, port and a folder that exists"),
                            placeholder: "192.168.1.10:5005/video", text: $folder.address, fieldWidth: 560
                        )
                        SettingsNativeTextFieldRow(
                            title: L10n.string("smb_username", fallback: "Username"), subtitle: "",
                            placeholder: L10n.string("debrid_not_set", fallback: "Not set"), text: $folder.username
                        )
                        SettingsNativeTextFieldRow(
                            title: L10n.string("smb_password", fallback: "Password"),
                            subtitle: L10n.string("tvos_settings_stored_locally_on_this_apple_tv", fallback: "Stored locally on this Apple TV"),
                            placeholder: L10n.string("debrid_not_set", fallback: "Not set"), text: $password, isSecure: true
                        )
                        SettingsNativeTextFieldRow(
                            title: L10n.string("smb_display_name", fallback: "Name"),
                            subtitle: L10n.string("nas_name_subtitle", fallback: "Shown in the menus"),
                            placeholder: "NAS", text: $folder.name
                        )
                        SettingsToggleRow(
                            title: L10n.string("nas_deletes", fallback: "Delete From the Apple TV Afterwards"),
                            subtitle: L10n.string("nas_deletes_subtitle", fallback: "Only once the NAS has the whole file"),
                            isOn: $folder.deletesHere, accentColor: SettingsAccent.color(for: theme)
                        )
                    }
                    if let problem {
                        Text(problem).font(.system(size: 24, weight: .semibold)).foregroundColor(.orange)
                    }
                    HStack(spacing: 24) {
                        SMBDialogButton(title: L10n.string("action_cancel", fallback: "Cancel"), isPrimary: false, action: cancel)
                        if DownloadManager.shared.nas != nil {
                            SMBDialogButton(title: L10n.string("nas_remove", fallback: "Remove"), isPrimary: false) {
                                check.remove { DownloadManager.shared.setNAS(nil) }
                                dismiss()
                            }
                        }
                        Spacer()
                        SMBDialogButton(
                            title: isTesting ? L10n.string("nas_testing", fallback: "Checking…") : L10n.string("nas_save", fallback: "Check and Save"),
                            isPrimary: true, enabled: !isTesting && !folder.address.isEmpty, action: checkAndSave
                        )
                    }
                    .focusSection()
                }
                .padding(40)
            }
        }
        .onExitCommand(perform: cancel)
    }

    private func cancel() {
        check.cancel()
        dismiss()
    }

    private func checkAndSave() {
        isTesting = true
        problem = nil
        Task {
            problem = await check.run {
                await folder.problem(password: password)
            } save: {
                DownloadManager.shared.setNAS(folder, password: password)
                dismiss()
            }
            isTesting = false
        }
    }
}

/// The check of one sheet. Cancelling it drops the answer, not the requests: the check still
/// has to delete its small file from the NAS.
@MainActor
final class NASFolderCheck {
    private var isCancelled = false

    func cancel() { isCancelled = true }

    /// Forgets the NAS. A check still running would save it back.
    func remove(_ forget: () -> Void) {
        cancel()
        forget()
    }

    /// Why the folder was not saved. nil when it was, or when nobody waits for it anymore.
    func run(_ problem: () async -> String?, save: () -> Void) async -> String? {
        if let problem = await problem() { return problem }
        if !isCancelled { save() }
        return nil
    }
}
