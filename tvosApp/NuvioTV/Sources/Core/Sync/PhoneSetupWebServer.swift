import Foundation
import Network

/// Lightweight local-network companion server for phone QR setup:
/// - Download/restore a secret-free JSON settings backup (`LocalSettingsBackup`)
/// - View or add Stremio add-on manifest URLs using the phone keyboard
///
/// Mirrors `SubtitleFontUploadServer`'s security posture: ephemeral random token in the URL path,
/// active only while the QR sheet is open, auto-expires after 30 minutes.
final class PhoneSetupWebServer: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case stopped, starting, ready(URL), failed
    }

    enum Route: Equatable, Sendable {
        case page
        case exportBackup
        case importBackup
        case listAddons
        case addAddon
        case getTemplates
        case saveTemplates
        case notFound
    }

    struct Response: Sendable {
        let status: Int
        let contentType: String
        let body: Data
        var headers: [String: String] = [:]

        static func json(_ object: [String: Any], status: Int = 200) -> Response {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
            return Response(status: status, contentType: "application/json; charset=utf-8", body: data)
        }

        static func text(_ text: String, status: Int) -> Response {
            Response(status: status, contentType: "text/plain; charset=utf-8", body: Data(text.utf8))
        }
    }

    typealias Handler = @Sendable (Route, Data) async -> Response

    static let preferredPort: UInt16 = 47815
    private static let headerLimit = 16_384
    private static let maxBodyBytes = 1_048_576
    private static let connectionLimit = 12
    private static let lifetime: TimeInterval = 30 * 60

    private let queue = DispatchQueue(label: "nuvio.phone-setup-web", qos: .userInitiated)
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var buffers: [UUID: Data] = [:]
    private var generation = UUID()
    private var expiry: DispatchWorkItem?
    private var callback: (@Sendable (State) -> Void)?
    private var token = ""
    private var host = ""
    private var boundPort: UInt16?

    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func route(method: String, path: String, token: String) -> Route {
        let prefix = "/\(token)"
        guard !token.isEmpty, path == prefix || path.hasPrefix(prefix + "/") else { return .notFound }
        let suffix = String(path.dropFirst(prefix.count))
        switch (method.uppercased(), suffix) {
        case ("GET", ""), ("GET", "/"): return .page
        case ("GET", "/backup.json"): return .exportBackup
        case ("POST", "/backup"): return .importBackup
        case ("GET", "/addons"): return .listAddons
        case ("POST", "/addons"): return .addAddon
        case ("GET", "/templates"): return .getTemplates
        case ("POST", "/templates"): return .saveTemplates
        default: return .notFound
        }
    }

    func start(
        token: String = makeToken(),
        handler: @escaping Handler,
        changed: @escaping @Sendable (State) -> Void
    ) {
        queue.async {
            self.stopOnQueue()
            self.token = token
            self.callback = changed
            changed(.starting)
            guard let host = SubtitleFontUploadServer.localIPv4Address() else {
                changed(.failed)
                return
            }
            self.host = host
            self.listen(port: NWEndpoint.Port(rawValue: Self.preferredPort) ?? .any, attempt: 0, handler: handler)
        }
    }

    func stop() {
        queue.async {
            let cb = self.callback
            self.stopOnQueue()
            cb?(.stopped)
        }
    }

    private func stopOnQueue() {
        generation = UUID()
        expiry?.cancel()
        expiry = nil
        listener?.cancel()
        listener = nil
        boundPort = nil
        for conn in connections.values { conn.cancel() }
        connections.removeAll()
        buffers.removeAll()
    }

    private func pageURL(port: UInt16) -> URL? {
        URL(string: "http://\(host):\(port)/\(token)/")
    }

    private func listen(port: NWEndpoint.Port, attempt: Int, handler: @escaping Handler) {
        let currentGen = generation
        guard let listener = try? NWListener(using: .tcp, on: port) else {
            if attempt == 0 {
                self.listen(port: .any, attempt: 1, handler: handler)
            } else {
                callback?(.failed)
            }
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == currentGen else { return }
            switch state {
            case .ready:
                guard let assigned = listener.port?.rawValue,
                      let url = self.pageURL(port: assigned) else {
                    self.callback?(.failed)
                    return
                }
                self.boundPort = assigned
                self.scheduleExpiry(generation: currentGen)
                self.callback?(.ready(url))
            case .failed:
                if attempt == 0 {
                    listener.cancel()
                    self.listen(port: .any, attempt: 1, handler: handler)
                } else {
                    self.stopOnQueue()
                    self.callback?(.failed)
                }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self, self.generation == currentGen else {
                conn.cancel()
                return
            }
            if self.connections.count >= Self.connectionLimit {
                conn.cancel()
                return
            }
            self.accept(conn, generation: currentGen, handler: handler)
        }
        listener.start(queue: queue)
    }

    private func scheduleExpiry(generation currentGen: UUID) {
        expiry?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.generation == currentGen else { return }
            let cb = self.callback
            self.stopOnQueue()
            cb?(.stopped)
        }
        expiry = item
        queue.asyncAfter(deadline: .now() + Self.lifetime, execute: item)
    }

    private func accept(_ conn: NWConnection, generation currentGen: UUID, handler: @escaping Handler) {
        let id = UUID()
        connections[id] = conn
        buffers[id] = Data()
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .failed = state { self.close(id) }
            if case .cancelled = state { self.close(id) }
        }
        conn.start(queue: queue)
        receive(id, conn: conn, generation: currentGen, handler: handler)
    }

    private func receive(_ id: UUID, conn: NWConnection, generation currentGen: UUID, handler: @escaping Handler) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, self.generation == currentGen else {
                conn.cancel()
                return
            }
            if error != nil {
                self.close(id)
                return
            }
            if let data, !data.isEmpty {
                var buffer = self.buffers[id] ?? Data()
                buffer.append(data)
                if buffer.count > Self.headerLimit + Self.maxBodyBytes {
                    self.send(Response.text("Payload too large", status: 413), on: conn, id: id)
                    return
                }
                self.buffers[id] = buffer
                if let sep = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let headData = buffer[..<sep.lowerBound]
                    let bodyStart = sep.upperBound
                    let headString = String(decoding: headData, as: UTF8.self)
                    let lines = headString.components(separatedBy: "\r\n")
                    guard let requestLine = lines.first?.split(separator: " "), requestLine.count >= 2 else {
                        self.send(Response.text("Bad request", status: 400), on: conn, id: id)
                        return
                    }
                    let method = String(requestLine[0])
                    let rawPath = String(requestLine[1]).components(separatedBy: "?").first ?? ""
                    let contentLength = lines.dropFirst().compactMap { line -> Int? in
                        let lower = line.lowercased()
                        guard lower.hasPrefix("content-length:") else { return nil }
                        return Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
                    }.first ?? 0
                    guard buffer.count - bodyStart >= contentLength else {
                        if isComplete { self.close(id); return }
                        self.receive(id, conn: conn, generation: currentGen, handler: handler)
                        return
                    }
                    let body = buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
                    let route = Self.route(method: method, path: rawPath, token: self.token)
                    Task {
                        let response = await handler(route, body)
                        self.queue.async {
                            guard self.generation == currentGen else { conn.cancel(); return }
                            self.send(response, on: conn, id: id)
                        }
                    }
                    return
                }
            }
            if isComplete {
                self.close(id)
            } else {
                self.receive(id, conn: conn, generation: currentGen, handler: handler)
            }
        }
    }

    private func send(_ response: Response, on conn: NWConnection, id: UUID) {
        var header = "HTTP/1.1 \(response.status) \(statusReason(response.status))\r\n"
        header += "Content-Type: \(response.contentType)\r\n"
        header += "Content-Length: \(response.body.count)\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        for (k, v) in response.headers {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var payload = Data(header.utf8)
        payload.append(response.body)
        conn.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.close(id)
        })
    }

    private func close(_ id: UUID) {
        connections.removeValue(forKey: id)?.cancel()
        buffers.removeValue(forKey: id)
    }

    private func statusReason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 413: return "Payload Too Large"
        default: return "OK"
        }
    }

    static func htmlPage(token: String) -> Data {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Nuvio TV Setup</title>
        <style>
          body{font-family:-apple-system,system-ui,sans-serif;background:#0b0c10;color:#f5f5f7;margin:0;padding:24px;max-width:560px;margin-inline:auto}
          h1{font-size:24px;margin:0 0 8px} p{color:#a1a1aa;font-size:14px;line-height:1.4}
          section{background:#16181f;border:1px solid #27272a;border-radius:16px;padding:18px;margin-top:16px}
          button,a.btn{display:inline-block;background:#fff;color:#09090b;border:0;border-radius:10px;padding:10px 16px;font-weight:600;text-decoration:none;font-size:14px;cursor:pointer;margin-top:10px}
          input[type=url]{width:100%;box-sizing:border-box;background:#0b0c10;color:#fff;border:1px solid #3f3f46;border-radius:10px;padding:10px 12px;font-size:14px;margin-top:8px}
          .msg{margin-top:10px;font-size:13px;color:#86efac} .err{color:#fca5a5}
          ul{padding-left:18px;margin:10px 0 0;color:#d4d4d8;font-size:13px;word-break:break-all}
        </style>
        </head>
        <body>
          <h1>Nuvio TV Phone Setup</h1>
          <p>Active only while the QR screen stays open on Apple TV. Backups never include API keys or passwords.</p>
          <section>
            <h2>Settings Backup</h2>
            <a class="btn" href="/\(token)/backup.json" download="nuvio-tvos-settings.json">Download Backup (.json)</a>
            <div style="margin-top:14px">
              <input id="file" type="file" accept="application/json,.json">
              <button onclick="restore()">Restore Backup</button>
            </div>
            <div id="backupMsg" class="msg"></div>
          </section>
          <section>
            <h2>Add Stremio Add-on</h2>
            <input id="addonUrl" type="url" placeholder="https://example.com/manifest.json">
            <button onclick="addAddon()">Add Add-on</button>
            <div id="addonMsg" class="msg"></div>
            <ul id="addons"></ul>
          </section>
          <section>
            <h2>Debrid Stream Templates</h2>
            <p>Leave blank to keep the default <code>[res] [TB/RD/PM] Instant</code> format. Fields: <code>{stream.resolution}</code>, <code>{stream.title::title}</code>, <code>{stream.visualTags::join(" · ")}</code>, <code>{stream.size::bytes}</code>, <code>{service.shortName}</code>, <code>{service.cached[⚡||⏳]}</code>.</p>
            <input id="nameTpl" type="text" placeholder="Name template (e.g. {service.cached[⚡||⏳]} {stream.resolution} {service.shortName})">
            <input id="descTpl" type="text" placeholder="Description template (e.g. {stream.visualTags::join(&quot; · &quot;)} • {stream.size::bytes})">
            <button onclick="saveTemplates()">Save &amp; Preview</button>
            <div id="tplMsg" class="msg"></div>
            <div id="tplPreview" style="margin-top:8px;font-size:13px;color:#d4d4d8;white-space:pre-wrap"></div>
          </section>
        <script>
        async function loadTemplates(){
          const r=await fetch('/\(token)/templates'); const d=await r.json();
          document.getElementById('nameTpl').value=d.nameTemplate||'';
          document.getElementById('descTpl').value=d.descriptionTemplate||'';
          renderPreview(d.previewName,d.previewDescription);
        }
        function renderPreview(n,d){
          const el=document.getElementById('tplPreview');
          el.textContent=(n||d)?`Preview:\n${n||'(default)'}\n${d||''}`:'';
        }
        async function saveTemplates(){
          const msg=document.getElementById('tplMsg'); msg.className='msg';
          const payload={nameTemplate:document.getElementById('nameTpl').value,descriptionTemplate:document.getElementById('descTpl').value};
          const r=await fetch('/\(token)/templates',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(payload)});
          const d=await r.json();
          if(r.ok){msg.textContent='Saved templates.';renderPreview(d.previewName,d.previewDescription);}
          else{msg.textContent=d.error||'Save failed.';msg.className='msg err';}
        }
        async function loadAddons(){
          const r=await fetch('/\(token)/addons'); const d=await r.json();
          const ul=document.getElementById('addons'); ul.innerHTML='';
          (d.addons||[]).forEach(u=>{const li=document.createElement('li');li.textContent=u;ul.appendChild(li);});
        }
        async function addAddon(){
          const msg=document.getElementById('addonMsg'); msg.className='msg';
          const url=document.getElementById('addonUrl').value.trim();
          if(!url){msg.textContent='Enter a manifest URL.';msg.className='msg err';return;}
          const r=await fetch('/\(token)/addons',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({url})});
          const d=await r.json();
          if(r.ok){msg.textContent=d.message||'Added.';document.getElementById('addonUrl').value='';loadAddons();}
          else{msg.textContent=d.error||'Failed.';msg.className='msg err';}
        }
        async function restore(){
          const msg=document.getElementById('backupMsg'); msg.className='msg';
          const f=document.getElementById('file').files[0];
          if(!f){msg.textContent='Choose a JSON backup file first.';msg.className='msg err';return;}
          const text=await f.text();
          const r=await fetch('/\(token)/backup',{method:'POST',headers:{'Content-Type':'application/json'},body:text});
          const d=await r.json();
          if(r.ok){msg.textContent=`Restored ${d.applied||0} settings (${d.skipped||0} skipped).`;}
          else{msg.textContent=d.error||'Restore failed.';msg.className='msg err';}
        }
        loadAddons();
        loadTemplates();
        </script>
        </body>
        </html>
        """
        return Data(html.utf8)
    }
}
