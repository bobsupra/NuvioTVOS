import SwiftUI

/// QR sheet hosting `PhoneSetupWebServer` so users can export/restore local JSON settings backups
/// and add Stremio add-on manifest URLs using their phone keyboard.
struct PhoneSetupSheet: View {
    @SettingsDismiss private var dismiss
    let accentColor: Color

    @State private var server = PhoneSetupWebServer()
    @State private var serverState: PhoneSetupWebServer.State = .stopped
    @State private var token = PhoneSetupWebServer.makeToken()
    @State private var statusMessage: String?

    var body: some View {
        ZStack {
            Color.black.opacity(0.32)
                .ignoresSafeArea()

            VStack(spacing: 28) {
                Text(L10n.string("phone_setup_sheet_title", fallback: "Set Up From Phone"))
                    .phoneSettingsHead(L10n.string("phone_setup_sheet_title", fallback: "Set Up From Phone"))
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(.white)

                Text(L10n.string("phone_setup_sheet_subtitle", fallback: "Scan on the same Wi-Fi to back up or restore settings (.json), add Stremio add-ons, and edit Debrid templates."))
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 720)

                switch serverState {
                case .ready(let url):
                    SettingsQRCodeCard(
                        title: L10n.string("phone_setup_qr_caption", fallback: "Open on your phone — active while this screen stays open"),
                        link: url.absoluteString
                    )
                    .padding(.vertical, 6)
                case .starting, .stopped:
                    ProgressView()
                        .scaleEffect(1.4)
                        .padding(40)
                case .failed:
                    Text(L10n.string("phone_setup_server_failed", fallback: "Could not start the local setup server. Check Wi-Fi or Ethernet."))
                        .phoneSettingsNote(L10n.string("phone_setup_server_failed", fallback: "Could not start the local setup server. Check Wi-Fi or Ethernet."))
                        .font(.system(size: 22))
                        .foregroundStyle(.red.opacity(0.9))
                }

                if let statusMessage {
                    Text(statusMessage)
                        .phoneSettingsNote(statusMessage)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(accentColor)
                }

                Button(L10n.string("common_done", fallback: "Done")) {
                    dismiss()
                }
                    .notForPhone()
                .buttonStyle(.borderedProminent)
                .tint(accentColor)
            }
            .padding(.horizontal, 56)
            .padding(.vertical, 44)
            .frame(maxWidth: 880)
            .modifier(LiquidGlassSurface(cornerRadius: AppPanelStyle.outerCornerRadius, prominent: true))
            .shadow(color: .black.opacity(0.42), radius: 36, y: 18)
            .padding(48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            startServer()
        }
        .onDisappear {
            server.stop()
        }
    }

    private func startServer() {
        let activeToken = token
        server.start(token: activeToken, handler: { route, body in
            await handle(route: route, body: body, token: activeToken)
        }, changed: { state in
            DispatchQueue.main.async {
                serverState = state
            }
        })
    }

    private func handle(
        route: PhoneSetupWebServer.Route,
        body: Data,
        token: String
    ) async -> PhoneSetupWebServer.Response {
        switch route {
        case .page:
            return PhoneSetupWebServer.Response(
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: PhoneSetupWebServer.htmlPage(token: token)
            )

        case .exportBackup:
            do {
                let data = try await MainActor.run { try LocalSettingsBackup.encode() }
                return PhoneSetupWebServer.Response(
                    status: 200,
                    contentType: "application/json; charset=utf-8",
                    body: data,
                    headers: ["Content-Disposition": "attachment; filename=\"nuvio-tvos-settings.json\""]
                )
            } catch {
                return .json(["error": error.localizedDescription], status: 400)
            }

        case .importBackup:
            do {
                let backup = try LocalSettingsBackup.decode(from: body)
                let result = await MainActor.run {
                    let applied = backup.apply()
                    statusMessage = "Restored \(applied.appliedCount) settings from phone."
                    return applied
                }
                return .json(["applied": result.appliedCount, "skipped": result.skippedCount])
            } catch {
                return .json(["error": error.localizedDescription], status: 400)
            }

        case .listAddons:
            let addons = await MainActor.run { Self.currentAddonURLs() }
            return .json(["addons": addons])

        case .addAddon:
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let rawURL = (json["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: rawURL),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else {
                return .json(["error": "Enter a valid http(s) manifest URL."], status: 400)
            }
            let message = await MainActor.run { () -> String in
                var urls = Self.currentAddonURLs()
                if urls.contains(where: { $0.caseInsensitiveCompare(rawURL) == .orderedSame }) {
                    return "Add-on is already installed."
                }
                urls.append(rawURL)
                ProfileSettings.current.set(urls.joined(separator: "\n"), forKey: SettingsKey.streamAddonManifestURLs)
                statusMessage = "Added add-on from phone."
                return "Added! Return to Apple TV."
            }
            return .json(["message": message])

        case .getTemplates:
            let payload = await MainActor.run { Self.templatePayload() }
            return .json(payload)

        case .saveTemplates:
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                return .json(["error": "Invalid JSON body."], status: 400)
            }
            let nameTemplate = (json["nameTemplate"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let descTemplate = (json["descriptionTemplate"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let payload = await MainActor.run { () -> [String: Any] in
                ProfileSettings.current.set(nameTemplate, forKey: SettingsKey.debridNameTemplate)
                ProfileSettings.current.set(descTemplate, forKey: SettingsKey.debridDescriptionTemplate)
                statusMessage = "Updated debrid stream templates from phone."
                return Self.templatePayload()
            }
            return .json(payload)

        case .notFound:
            return .text("Not found", status: 404)
        }
    }

    @MainActor
    private static func templatePayload() -> [String: Any] {
        let nameTemplate = ProfileSettings.current.string(forKey: SettingsKey.debridNameTemplate) ?? ""
        let descTemplate = ProfileSettings.current.string(forKey: SettingsKey.debridDescriptionTemplate) ?? ""
        let sampleValues: [String: Any?] = [
            "stream.title": "Dune Part Two",
            "stream.name": "4K RD Instant",
            "stream.resolution": "4K",
            "stream.visualTags": ["DV", "HDR10+"],
            "stream.audioTags": ["Atmos"],
            "stream.size": Int64(21_474_836_480),
            "stream.filename": "Dune.Part.Two.2024.2160p.REMUX.mkv",
            "stream.type": "Debrid",
            "service.cached": true,
            "service.shortName": "RD",
            "service.name": "Real-Debrid",
            "addon.name": "Torrentio",
        ]
        let preview = DebridStreamTemplateEngine.renderNameAndDescription(
            nameTemplate: nameTemplate,
            descriptionTemplate: descTemplate,
            values: sampleValues
        )
        return [
            "nameTemplate": nameTemplate,
            "descriptionTemplate": descTemplate,
            "previewName": preview.name,
            "previewDescription": preview.description,
        ]
    }

    @MainActor
    private static func currentAddonURLs() -> [String] {
        let raw = ProfileSettings.current.string(forKey: SettingsKey.streamAddonManifestURLs) ?? ""
        return raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
