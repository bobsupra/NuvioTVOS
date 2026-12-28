import Foundation

/// The JSON API behind the "Set Up from a Computer" page. Everything goes
/// through the same `PluginStore` as the TV screens, so a change on the web
/// shows on the TV at once (and repository changes sync to the account).
@MainActor
enum PluginWebAPI {
    typealias Request = PluginHTTPServerCore.Request
    typealias Response = PluginHTTPServerCore.Response

    /// The CloudStream log as a page that reloads itself every 5 s.
    static func cs3Page() -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let activity = CS3Runtime.shared.activity.map { "\($0.title) — \($0.detail)" } ?? ""
        let lines = CS3Log.shared.recent(1_500).reversed().joined(separator: "\n")
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="refresh" content="5">
        <title>Nuvio · CloudStream log</title>
        <style>body{background:#111;color:#ddd;font:14px/1.45 -apple-system,Segoe UI,sans-serif;margin:24px}
        h1{font-size:20px;margin:0 0 6px}pre{white-space:pre-wrap;font:12px/1.5 ui-monospace,Consolas,monospace}
        .muted{color:#999}a{color:#8ab4ff}</style></head><body>
        <h1>CloudStream (CS3Bridge)</h1>
        <div class="muted">\(escaped(CS3Runtime.shared.statusText)) · \(CS3MemoryUsedMB()) MB used by Nuvio\(activity.isEmpty ? "" : " · " + escaped(activity))</div>
        <p><a href="cs3/log.txt">log.txt</a> · newest first, reloads every 5 s</p>
        <pre>\(escaped(lines))</pre></body></html>
        """
    }

    static func handle(_ request: Request) async -> Response {
        // A provider's own configuration page ("Configure").
        if request.path.hasPrefix("/plugin/") {
            return await PluginRoutes.handleSetupPage(request)
        }
        // Only the setup page sends this header; a page elsewhere (a plugin's
        // sandboxed page included) can't, without a CORS answer it never gets.
        if request.method == "POST", request.headers["x-nuvio"] != "1" {
            return .error("Forbidden", status: 403)
        }
        let store = PluginStore.shared
        store.ensureLoaded()
        let body = request.json
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            return Response(status: 200, contentType: "text/html; charset=utf-8", body: Data(PluginWebPage.html.utf8))

        case ("GET", "/api/state"):
            return .json(state())

        // CS3Bridge (CloudStream extensions): the runtime's state and the log.
        case ("GET", "/cs3"), ("GET", "/cs3/"):
            return Response(status: 200, contentType: "text/html; charset=utf-8", body: Data(cs3Page().utf8))

        case ("GET", "/cs3/log.txt"):
            return Response(status: 200, contentType: "text/plain; charset=utf-8", body: Data(CS3Log.shared.text.utf8))

        case ("POST", "/api/plugins-enabled"):
            store.setPluginsEnabled((body["enabled"] as? Bool) ?? true)
            return .json(state())

        case ("POST", "/api/auto-update"):
            store.setAutoUpdates((body["enabled"] as? Bool) ?? true)
            return .json(state())

        case ("POST", "/api/scrapers/code"):
            guard let id = body["id"] as? String, let code = body["code"] as? String else {
                return .error("Missing provider or code")
            }
            do {
                try store.uploadCode(code, scraperID: id)
                return .json(state())
            } catch {
                return .error(error.localizedDescription)
            }

        case ("POST", "/api/scrapers/code/revert"):
            guard let id = body["id"] as? String else { return .error("Missing provider") }
            store.revertUploadedCode(id)
            return .json(state())

        case ("POST", "/api/repositories/add"):
            guard let url = body["url"] as? String, !url.trimmingCharacters(in: .whitespaces).isEmpty else {
                return .error("Enter the address of a plugin manifest.json.")
            }
            do {
                let repository = try await store.addRepository(url)
                var result = state()
                result["added"] = repository.name
                return .json(result)
            } catch {
                return .error(error.localizedDescription)
            }

        case ("POST", "/api/repositories/update"):
            guard let url = body["url"] as? String else { return .error("Missing repository") }
            await store.refreshRepository(url)
            return .json(state())

        case ("POST", "/api/repositories/remove"):
            guard let url = body["url"] as? String else { return .error("Missing repository") }
            store.removeRepository(url)
            return .json(state())

        case ("POST", "/api/repositories/move"):
            guard let url = body["url"] as? String else { return .error("Missing repository") }
            store.moveRepository(url, up: (body["up"] as? Bool) ?? true)
            return .json(state())

        case ("POST", "/api/repositories/developer"):
            guard let url = body["url"] as? String else { return .error("Missing repository") }
            store.setAlwaysReload(url, enabled: (body["enabled"] as? Bool) ?? false)
            return .json(state())

        case ("POST", "/api/scrapers/enabled"):
            guard let id = body["id"] as? String else { return .error("Missing provider") }
            store.setScraperEnabled(id, enabled: (body["enabled"] as? Bool) ?? true)
            return .json(state())

        case ("GET", "/api/scrapers/settings"):
            guard let scraper = store.scraper(id: request.query["id"] ?? "") else { return .error("Unknown provider", status: 404) }
            do {
                let fields = try await PluginSettingsService.layout(for: scraper)
                let saved = PluginSettingsVault.settings(scraperID: scraper.id)
                let code = await store.code(for: scraper) ?? ""
                return .json([
                    "ok": true,
                    "fields": fields.map(fieldJSON),
                    "values": PluginSettingsService.formValues(fields: fields, saved: saved),
                    "saved": PluginSettingsService.passwordHints(fields: fields, saved: saved),
                    "canVerify": PluginSettingsService.hasVerify(code: code)
                ])
            } catch {
                return .error(error.localizedDescription)
            }

        // The form again, for the values typed so far (a field with `refreshOnChange` changed).
        case ("POST", "/api/scrapers/layout"):
            guard let id = body["id"] as? String, let scraper = store.scraper(id: id) else {
                return .error("Unknown provider", status: 404)
            }
            let input = (body["values"] as? [String: Any]) ?? [:]
            let saved = PluginSettingsVault.settings(scraperID: scraper.id)
            do {
                let form = try await PluginSettingsService.layout(input: input, saved: saved) {
                    try await PluginSettingsService.layout(for: scraper, settings: $0)
                }
                return .json([
                    "ok": true,
                    "fields": form.fields.map(fieldJSON),
                    "values": PluginSettingsService.formValues(fields: form.fields, saved: form.values),
                    "saved": PluginSettingsService.passwordHints(fields: form.fields, saved: saved)
                ])
            } catch {
                return .error(error.localizedDescription)
            }

        case ("POST", "/api/scrapers/settings"), ("POST", "/api/scrapers/verify"):
            guard let id = body["id"] as? String, let scraper = store.scraper(id: id) else {
                return .error("Unknown provider", status: 404)
            }
            let input = (body["values"] as? [String: Any]) ?? [:]
            let saved = PluginSettingsVault.settings(scraperID: scraper.id)
            // The form as the page last drew it, so fields that showed up after a change are kept.
            let form = (try? await PluginSettingsService.layout(input: input, saved: saved) {
                try await PluginSettingsService.layout(for: scraper, settings: $0)
            }) ?? (fields: [], values: saved)
            let fields = form.fields
            let merged = form.values
            if request.path.hasSuffix("/verify") {
                guard let result = await PluginSettingsService.verify(scraper: scraper, settings: merged) else {
                    return .json(["ok": false, "message": "This provider cannot check its settings."])
                }
                return .json(["ok": result.ok, "message": result.message])
            }
            guard PluginSettingsVault.save(merged, scraperID: scraper.id) else {
                return .error("The settings could not be saved.")
            }
            return .json([
                "ok": true,
                "values": PluginSettingsService.formValues(fields: fields, saved: merged),
                "saved": PluginSettingsService.passwordHints(fields: fields, saved: merged)
            ])

        // A CloudStream extension's own settings screen, as the gear opens it on the TV.
        case ("POST", "/api/cs3/settings/open"):
            guard let id = body["id"] as? String, let scraper = store.scraper(id: id), scraper.cs3 != nil else {
                return .error("Unknown provider", status: 404)
            }
            return .json(CS3WebSettings.json(CS3WebSettings.open(scraper), since: nil))

        case ("GET", "/api/cs3/settings"):
            return .json(CS3WebSettings.json(request.query["token"] ?? "", since: request.query["version"].flatMap { Int($0) }))

        case ("POST", "/api/cs3/settings/action"):
            let token = body["token"] as? String ?? ""
            if let problem = CS3WebSettings.act(
                token,
                node: (body["node"] as? NSNumber)?.intValue,
                action: body["action"] as? String ?? "",
                value: body["value"]
            ) {
                return .error(problem)
            }
            return .json(["ok": true])

        case ("POST", "/api/cs3/settings/leave"):
            CS3WebSettings.leave(body["token"] as? String ?? "")
            return .json(["ok": true])

        case ("GET", "/api/scrapers/logs"):
            let id = request.query["id"] ?? ""
            let formatter = ISO8601DateFormatter()
            let entries = PluginLogStore.shared.entries(for: id).map { entry in
                ["time": formatter.string(from: entry.date), "level": entry.level.rawValue, "message": entry.message]
            }
            return .json(["ok": true, "entries": entries])

        case ("POST", "/api/scrapers/logs/clear"):
            PluginLogStore.shared.clear((body["id"] as? String) ?? "")
            return .json(["ok": true])

        case ("POST", "/api/scrapers/test"):
            guard let id = body["id"] as? String, let scraper = store.scraper(id: id) else {
                return .error("Unknown provider", status: 404)
            }
            let type = (body["type"] as? String) == "movie" ? "movie" : "series"
            var sample = type == "movie" ? PluginTester.Sample.movie : PluginTester.Sample.episode
            if let imdb = (body["imdbId"] as? String)?.trimmingCharacters(in: .whitespaces), imdb.hasPrefix("tt") {
                sample.imdbID = imdb
            }
            if type != "movie" {
                sample.season = (body["season"] as? Int) ?? sample.season
                sample.episode = (body["episode"] as? Int) ?? sample.episode
            }
            let report = await PluginTester.run(scraper, sample: sample)
            return .json([
                "ok": !report.failed,
                "summary": report.summary,
                "sample": report.sample.label,
                "error": report.error.map { $0 as Any } ?? NSNull(),
                "streams": report.streams.prefix(50).map { stream in
                    [
                        "name": stream.name ?? "",
                        "description": stream.description ?? "",
                        "kind": streamKind(stream)
                    ]
                },
                "sections": report.sections.map { section -> [String: Any] in
                    [
                        "title": section.title,
                        "summary": section.summary,
                        "lines": section.lines,
                        "error": section.error.map { $0 as Any } ?? NSNull()
                    ]
                },
                "subtitles": report.subtitles.prefix(100).map { subtitle in
                    [
                        "language": subtitle.language,
                        "label": subtitle.label ?? "",
                        "url": subtitle.url
                    ]
                },
                "log": report.log.map { ["level": $0.level.rawValue, "message": $0.message] }
            ])

        default:
            return Response(status: 404, contentType: "application/json; charset=utf-8", body: Data(#"{"ok":false,"error":"Not found"}"#.utf8))
        }
    }

    private static func state() -> [String: Any] {
        let store = PluginStore.shared
        let formatter = ISO8601DateFormatter()
        return [
            "ok": true,
            "pluginsEnabled": store.state.pluginsEnabled,
            "autoUpdate": store.autoUpdates,
            "repositories": store.state.repositories.map { repository -> [String: Any] in
                [
                    "url": repository.manifestURL,
                    "name": repository.name,
                    "version": repository.version ?? "",
                    "author": repository.author ?? "",
                    "description": repository.description ?? "",
                    "error": repository.errorMessage ?? "",
                    "updated": repository.lastUpdated.map { formatter.string(from: $0) } ?? "",
                    "developer": repository.alwaysReload == true,
                    "updating": store.refreshing.contains(repository.manifestURL),
                    "scrapers": store.state.scrapers.filter { $0.repositoryURL == repository.manifestURL }.map { scraper -> [String: Any] in
                        [
                            "id": scraper.id,
                            "name": scraper.name,
                            "version": scraper.version,
                            "description": scraper.description,
                            "types": scraper.supportedTypes,
                            "languages": scraper.contentLanguage,
                            "enabled": scraper.enabled,
                            "manifestEnabled": scraper.manifestEnabled,
                            "hasSettings": scraper.hasSettings,
                            "cs3": scraper.cs3 != nil,
                            // A CloudStream extension's own screen: known once the engine has loaded it.
                            "cs3Settings": scraper.cs3.map { $0.hasSettings ?? scraper.enabled } ?? false,
                            "resources": scraper.resources ?? [PluginResources.stream],
                            "logo": scraper.logo ?? "",
                            "configPage": scraper.configPage == true ? "plugin/\(PluginAddonRegistry.key(for: scraper.id))/" : "",
                            "uploadedCode": scraper.uploadedCode == true,
                            "keepAlive": scraper.keepAlive == true
                        ]
                    }
                ]
            }
        ]
    }

    private static func fieldJSON(_ field: PluginSettingField) -> [String: Any] {
        var object: [String: Any] = ["key": field.key, "label": field.label, "description": field.description ?? ""]
        switch field.kind {
        case .text(let isPassword, let placeholder):
            object["type"] = isPassword ? "password" : "text"
            object["placeholder"] = placeholder ?? ""
        case .select(let options):
            object["type"] = "select"
            object["options"] = options.map { ["label": $0.label, "value": $0.value] }
        case .toggle:
            object["type"] = "toggle"
        case .info:
            object["type"] = "info"
        }
        if field.refreshOnChange { object["refreshOnChange"] = true }
        return object
    }

    private static func streamKind(_ stream: NuvioStream) -> String {
        guard let url = stream.url else { return stream.infoHash == nil ? "other" : "torrent" }
        if url.hasPrefix(UsenetStreamSpec.scheme + ":") { return "usenet" }
        if url.hasPrefix("magnet:") || stream.infoHash != nil { return "torrent" }
        return "http"
    }
}

extension PluginSettingsService {
    /// Values to show in a settings form: saved ones (or defaults), with
    /// passwords left empty — they never leave the Apple TV in full.
    static func formValues(fields: [PluginSettingField], saved: [String: Any]) -> [String: Any] {
        var values: [String: Any] = [:]
        for field in fields where !field.key.isEmpty {
            switch field.kind {
            case .text(let isPassword, _):
                values[field.key] = isPassword ? "" : (saved[field.key].flatMap(PluginJSON.text) ?? field.defaultText ?? "")
            case .select(let options):
                values[field.key] = saved[field.key].flatMap(PluginJSON.text) ?? field.defaultText ?? options.first?.value ?? ""
            case .toggle:
                if let value = saved[field.key], PluginJSON.isBoolean(value) {
                    values[field.key] = (value as? Bool) ?? false
                } else {
                    values[field.key] = field.defaultBool ?? false
                }
            case .info:
                break
            }
        }
        return values
    }

    /// `••••` plus the last four characters of each saved password.
    static func passwordHints(fields: [PluginSettingField], saved: [String: Any]) -> [String: String] {
        var hints: [String: String] = [:]
        for field in fields {
            guard case .text(true, _) = field.kind,
                  let value = saved[field.key].flatMap(PluginJSON.text), !value.isEmpty else { continue }
            hints[field.key] = "••••" + String(value.suffix(4))
        }
        return hints
    }

    /// The form for `input` typed over `saved`, and the values it would save. A form with a
    /// `refreshOnChange` field can depend on its own values, so it is asked for again with the
    /// merged values until its keys stop changing (three times at most); a field that showed up
    /// only after a change keeps what was typed in it. Other forms are asked for once, as before.
    static func layout(
        input: [String: Any],
        saved: [String: Any],
        layout makeLayout: ([String: Any]) async throws -> [PluginSettingField]
    ) async throws -> (fields: [PluginSettingField], values: [String: Any]) {
        var fields = try await makeLayout(saved)
        var values = merged(fields: fields, input: input, saved: saved)
        guard fields.contains(where: \.refreshOnChange) else { return (fields, values) }
        for _ in 0..<2 {
            guard let next = try? await makeLayout(values) else { break }
            let settled = Set(next.map(\.key)) == Set(fields.map(\.key))
            fields = next
            values = merged(fields: next, input: input, saved: saved)
            if settled { break }
        }
        return (fields, values)
    }

    /// The saved settings updated with form input. An empty password keeps
    /// the saved one; `"__clear__"` removes it. Keys the form doesn't know
    /// are left as they were.
    static func merged(fields: [PluginSettingField], input: [String: Any], saved: [String: Any]) -> [String: Any] {
        var result = saved
        for field in fields where !field.key.isEmpty {
            guard let value = input[field.key] else { continue }
            switch field.kind {
            case .text(let isPassword, _):
                let text = (PluginJSON.text(value) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if isPassword {
                    if text == "__clear__" { result[field.key] = nil } else if !text.isEmpty { result[field.key] = text }
                } else {
                    result[field.key] = text
                }
            case .select:
                result[field.key] = PluginJSON.text(value) ?? ""
            case .toggle:
                result[field.key] = PluginJSON.isBoolean(value) ? ((value as? Bool) ?? false) : (PluginJSON.text(value) == "true")
            case .info:
                break
            }
        }
        return result
    }
}
