import Foundation

/// Temporary local-network HTTP server allowing users to scan a QR code on
/// Apple TV and paste M3U / Xtream / Stalker / Custom EPG details from a phone.
@MainActor
final class IPTVPhoneSetupServer: ObservableObject {
    static let idleTimeout: TimeInterval = 15 * 60
    static let preferredPort: UInt16 = 8766

    @Published private(set) var phase: PluginWebServer.Phase = .stopped
    @Published private(set) var lastActivity: Date?
    @Published private(set) var receivedSource: IPTVSource?

    private var core: PluginHTTPServerCore?

    func start() {
        guard core == nil else { return }
        phase = .starting
        lastActivity = nil
        receivedSource = nil
        let token = PluginWebServer.makeToken()
        let onImported: @MainActor @Sendable (IPTVSource) -> Void = { [weak self] source in
            self?.receivedSource = source
        }
        let core = PluginHTTPServerCore(
            token: token,
            idleTimeout: Self.idleTimeout,
            handler: { request in
                Self.handleRequest(request) { source in
                    Task { @MainActor in
                        onImported(source)
                    }
                }
            }
        )
        self.core = core
        core.start(
            preferredPort: Self.preferredPort,
            onState: { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.core === core else { return }
                    switch state {
                    case .ready(let url):
                        self.phase = .ready(url)
                    case .failed(let message):
                        self.phase = .failed(message)
                        self.core = nil
                    case .stopped:
                        self.phase = .stopped
                        self.core = nil
                    }
                }
            },
            onActivity: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.lastActivity = Date()
                }
            }
        )
    }

    func stop() {
        core?.stop()
        core = nil
        phase = .stopped
    }

    nonisolated static func handleRequest(
        _ request: PluginHTTPServerCore.Request,
        onValidSource: @escaping @Sendable (IPTVSource) -> Void
    ) -> PluginHTTPServerCore.Response {
        if request.method == "GET" && (request.path == "/" || request.path.isEmpty) {
            return PluginHTTPServerCore.Response(
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: Data(setupHTML(basePath: request.basePath).utf8)
            )
        }

        if request.method == "POST" && request.path == "/api/source" {
            let json = request.json
            let kindRaw = (json["kind"] as? String ?? "xtream").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let kind = IPTVSource.Kind(rawValue: kindRaw), kind != .addon else {
                return .error("Unsupported source type.")
            }

            let name = (json["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                return .error("Enter a source name.")
            }

            let rawURL = (json["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsedURL = URL(string: rawURL),
                  let scheme = parsedURL.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = parsedURL.host, !host.isEmpty else {
                return .error("Enter a valid HTTP or HTTPS URL.")
            }

            let username = (json["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let password = (json["password"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let mac = (json["mac"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

            if kind == .xtream {
                guard let username, !username.isEmpty, let password, !password.isEmpty,
                      IPTVXtreamClient.apiURL(credentials: IPTVXtreamCredentials(server: parsedURL, username: username, password: password), action: nil) != nil else {
                    return .error("Xtream requires server URL, username, and password.")
                }
            } else if kind == .stalker {
                guard let mac, IPTVStalkerProtocol.normalizedMAC(mac) != nil,
                      IPTVStalkerProtocol.requestURL(portal: parsedURL, type: "stb", action: "handshake") != nil else {
                    return .error("Stalker requires a valid portal URL and MAC address.")
                }
            }

            let rawEPG = (json["customEPGURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let customEPGURL: String?
            if rawEPG.isEmpty {
                customEPGURL = nil
            } else {
                guard let epgParsed = URL(string: rawEPG),
                      let epgScheme = epgParsed.scheme?.lowercased(), ["http", "https"].contains(epgScheme),
                      let epgHost = epgParsed.host, !epgHost.isEmpty else {
                    return .error("Custom EPG URL must be a valid HTTP or HTTPS URL.")
                }
                customEPGURL = rawEPG
            }

            let rawUA = (json["customUserAgent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let customUserAgent = rawUA.isEmpty ? nil : rawUA

            let transportRaw = (json["transport"] as? String ?? "auto").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let transport = IPTVTransportPreference(rawValue: transportRaw) ?? .automatic

            let offsetValue: Double?
            if let num = json["epgTimeOffsetHours"] as? Double, num.isFinite, abs(num) >= 0.01 {
                offsetValue = min(12.0, max(-12.0, num))
            } else if let str = json["epgTimeOffsetHours"] as? String,
                      let parsedOffset = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)),
                      parsedOffset.isFinite, abs(parsedOffset) >= 0.01 {
                offsetValue = min(12.0, max(-12.0, parsedOffset))
            } else {
                offsetValue = nil
            }

            let source = IPTVSource(
                id: UUID(),
                name: name,
                playlistURL: rawURL,
                kind: kind,
                username: kind == .xtream ? username : nil,
                password: kind == .xtream ? password : nil,
                mac: kind == .stalker ? mac : nil,
                xtreamOutput: transport.xtreamOutput,
                transportPreference: transport,
                isEnabled: true,
                customEPGURL: customEPGURL,
                epgTimeOffsetHours: offsetValue,
                customUserAgent: customUserAgent,
                epgNameMatchingEnabled: true
            )
            onValidSource(source)
            return .json(["ok": true, "name": source.name])
        }

        return .error("Not found.", status: 404)
    }

    private nonisolated static func setupHTML(basePath: String) -> String {
        let escapedBase = basePath.replacingOccurrences(of: "\"", with: "")
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Nuvio Live TV Setup</title>
        <style>
        body{margin:0;background:#111116;color:#f5f5f7;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;padding:24px 16px 48px;}
        .card{max-width:480px;margin:0 auto;background:#1c1c24;border:1px solid rgba(255,255,255,.1);border-radius:18px;padding:22px;}
        h1{margin:0 0 6px;font-size:22px;}
        p.sub{margin:0 0 18px;font-size:14px;color:rgba(255,255,255,.62);}
        label{display:block;font-size:13px;font-weight:600;color:rgba(255,255,255,.78);margin:14px 0 6px;}
        input,select{width:100%;box-sizing:border-box;padding:12px 14px;border-radius:10px;border:1px solid rgba(255,255,255,.16);background:#121218;color:#fff;font-size:16px;}
        button{width:100%;margin-top:20px;padding:14px;border:0;border-radius:12px;background:#9a5cf7;color:#fff;font-size:16px;font-weight:700;cursor:pointer;}
        button:disabled{opacity:.55;}
        .msg{margin-top:14px;padding:12px;border-radius:10px;font-size:14px;display:none;}
        .ok{background:rgba(46,204,113,.16);color:#6ef0a5;display:block;}
        .err{background:rgba(231,76,60,.18);color:#ff8f85;display:block;}
        </style>
        </head>
        <body>
        <div class="card">
        <h1>Add Live TV Source</h1>
        <p class="sub">Sent straight to your Apple TV over your local network.</p>
        <form id="f">
        <label>Source Type</label>
        <select id="kind" onchange="toggleFields()">
          <option value="xtream">Xtream Codes</option>
          <option value="m3u">M3U Playlist</option>
          <option value="stalker">Stalker Portal</option>
        </select>
        <label>Source Name</label>
        <input id="name" placeholder="My IPTV" required>
        <label id="urlLabel">Server URL</label>
        <input id="url" type="url" placeholder="https://example.com:8080" required>
        <div id="xtreamFields">
          <label>Username</label>
          <input id="username" autocapitalize="none" autocorrect="off">
          <label>Password</label>
          <input id="password" type="password">
        </div>
        <div id="stalkerFields" style="display:none">
          <label>MAC Address</label>
          <input id="mac" placeholder="00:1A:79:00:00:01" autocapitalize="none">
        </div>
        <label>Stream Transport</label>
        <select id="transport">
          <option value="auto">Automatic</option>
          <option value="hls">HLS</option>
          <option value="ts">MPEG-TS</option>
        </select>
        <label>Custom EPG URL (Optional)</label>
        <input id="epg" type="url" placeholder="https://.../epg.xml.gz">
        <label>EPG Time Offset (Hours)</label>
        <input id="offset" type="number" min="-12" max="12" step="1" value="0">
        <label>Custom User-Agent (Optional)</label>
        <input id="ua" placeholder="TiviMate/4.7">
        <button id="submitBtn" type="submit">Send to Apple TV</button>
        <div id="msg" class="msg"></div>
        </form>
        </div>
        <script>
        function toggleFields(){
          var k=document.getElementById('kind').value;
          document.getElementById('xtreamFields').style.display=(k==='xtream')?'block':'none';
          document.getElementById('stalkerFields').style.display=(k==='stalker')?'block':'none';
          document.getElementById('urlLabel').textContent=(k==='m3u')?'Playlist URL':(k==='stalker'?'Portal Endpoint URL':'Server URL');
        }
        document.getElementById('f').addEventListener('submit',async function(e){
          e.preventDefault();
          var btn=document.getElementById('submitBtn');
          var msg=document.getElementById('msg');
          btn.disabled=true;
          msg.className='msg';
          try{
            var res=await fetch('\(escapedBase)/api/source',{
              method:'POST',
              headers:{'Content-Type':'application/json'},
              body:JSON.stringify({
                kind:document.getElementById('kind').value,
                name:document.getElementById('name').value,
                url:document.getElementById('url').value,
                username:document.getElementById('username').value,
                password:document.getElementById('password').value,
                mac:document.getElementById('mac').value,
                transport:document.getElementById('transport').value,
                customEPGURL:document.getElementById('epg').value,
                epgTimeOffsetHours:parseFloat(document.getElementById('offset').value||'0'),
                customUserAgent:document.getElementById('ua').value
              })
            });
            var data=await res.json();
            if(res.ok&&data.ok){
              msg.className='msg ok';
              msg.textContent='Added "'+data.name+'" on Apple TV!';
            }else{
              msg.className='msg err';
              msg.textContent=data.error||'Failed to save source.';
            }
          }catch(err){
            msg.className='msg err';
            msg.textContent='Connection lost. Keep the QR screen open on Apple TV.';
          }finally{
            btn.disabled=false;
          }
        });
        </script>
        </body>
        </html>
        """
    }
}
