import Foundation

/// The page served by `PluginWebServer` ("Set Up from a Computer"). One
/// self-contained HTML file with no external resources; it talks to
/// `PluginWebAPI` through relative `api/…` URLs under the token path.
enum PluginWebPage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>Nuvio Plugins</title>
<style>
:root {
  --bg: #f4f4f6; --card: #ffffff; --text: #16161a; --muted: #6b6b76; --line: #e3e3e8;
  --accent: #2f6fed; --accent-text: #ffffff; --danger: #c93a3a; --ok: #1f8a4c; --field: #ffffff;
}
@media (prefers-color-scheme: dark) {
  :root { --bg: #111114; --card: #1b1b20; --text: #ececf1; --muted: #9a9aa6; --line: #2d2d35;
    --accent: #5b8cff; --accent-text: #0b0b0d; --danger: #ff7a7a; --ok: #5fd08d; --field: #141418; }
}
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 15px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
main { max-width: 860px; margin: 0 auto; padding: 24px 16px 64px; }
header h1 { margin: 0; font-size: 24px; }
header p { margin: 4px 0 20px; color: var(--muted); }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 14px; padding: 16px; margin-bottom: 16px; }
.row { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
.grow { flex: 1 1 240px; min-width: 0; }
h2 { font-size: 18px; margin: 0; }
h3 { font-size: 16px; margin: 0; }
.muted { color: var(--muted); font-size: 13px; overflow-wrap: anywhere; }
.error { color: var(--danger); }
.okText { color: var(--ok); }
input[type=text], input[type=password], input[type=number], input[type=email], input[type=url], textarea, select {
  width: 100%; padding: 9px 11px; border: 1px solid var(--line); border-radius: 9px; background: var(--field); color: var(--text); font: inherit;
}
button { padding: 8px 13px; border-radius: 9px; border: 1px solid var(--line); background: var(--card); color: var(--text); font: inherit; cursor: pointer; }
button.primary { background: var(--accent); border-color: var(--accent); color: var(--accent-text); }
button.danger { color: var(--danger); }
button:disabled { opacity: .5; cursor: default; }
.switch { display: inline-flex; gap: 8px; align-items: center; cursor: pointer; user-select: none; }
.scraper { border-top: 1px solid var(--line); padding-top: 12px; margin-top: 12px; }
.panel { margin-top: 12px; padding: 12px; border-radius: 10px; background: var(--bg); }
.field { margin-bottom: 12px; }
.field label { display: block; font-weight: 600; margin-bottom: 4px; }
.log { font: 12px/1.4 ui-monospace, SFMono-Regular, Menlo, monospace; white-space: pre-wrap; overflow-wrap: anywhere; max-height: 360px; overflow: auto; }
.log .error { color: var(--danger); } .log .warn { color: #c98a1a; } .log .net { color: #3f7fc4; }
a.button { display: inline-block; padding: 8px 13px; border-radius: 9px; border: 1px solid var(--line); background: var(--card); color: var(--text); text-decoration: none; }
.switches { display: flex; flex-direction: column; gap: 6px; }
.devrow { margin-top: 8px; }
.stream { padding: 8px 0; border-bottom: 1px solid var(--line); }
.stream:last-child { border-bottom: 0; }
.stream b { white-space: pre-wrap; }
.stream div { white-space: pre-wrap; color: var(--muted); font-size: 13px; }
.badge { display: inline-block; font-size: 11px; padding: 1px 6px; border-radius: 6px; border: 1px solid var(--line); color: var(--muted); margin-left: 6px; }
.hidden { display: none; }
input.small { width: 72px; }
select.auto { width: auto; }
h3.section { margin: 14px 0 4px; font-size: 14px; color: var(--muted); }
.cs3win { border: 1px solid var(--line); border-radius: 12px; padding: 12px; margin-top: 10px; background: var(--card); }
.cs3dialog { border-color: var(--accent); box-shadow: 0 6px 24px rgba(0,0,0,.22); }
.cs3inactive { opacity: .45; pointer-events: none; }
.cs3col > * + * { margin-top: 8px; }
.cs3row { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
.cs3text { white-space: pre-wrap; overflow-wrap: anywhere; }
.cs3tile { display: block; width: 100%; text-align: left; }
.cs3off { opacity: .5; }
.cs3slider { display: flex; gap: 10px; align-items: center; }
.cs3slider input { flex: 1; }
</style>
</head>
<body>
<main>
  <header>
    <h1>Nuvio Plugins</h1>
    <p id="status">Connected to your Apple TV. Changes apply there right away.</p>
    <p class="muted"><a href="cs3">CloudStream log</a></p>
  </header>

  <section class="card">
    <h2>Add a repository</h2>
    <p class="muted">The link to a plugin manifest.json (a GitHub link works too), a CloudStream repository (repo.json, plugins.json) or a short code. The repository list syncs with your Nuvio account.</p>
    <div class="row">
      <input class="grow" id="repoUrl" type="text" placeholder="https://…/manifest.json" autocomplete="off" spellcheck="false">
      <button class="primary" id="addRepo">Add</button>
    </div>
    <p class="muted" id="addStatus"></p>
    <div class="switches">
      <label class="switch"><input type="checkbox" id="pluginsEnabled"> Use plugins (streams and subtitles next to your add-ons)</label>
      <label class="switch"><input type="checkbox" id="autoUpdate"> Update repositories automatically (at most once a day, when Nuvio starts)</label>
    </div>
  </section>

  <div id="repos"></div>
  <p class="muted" id="empty"></p>
</main>

<script>
(function () {
  'use strict';
  var state = null;
  var open = {};
  var logTimers = {};
  // CloudStream settings screens open on this page, by provider.
  var cs3Sessions = {};

  function api(path, body) {
    var options = body === undefined ? {} : { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Nuvio': '1' }, body: JSON.stringify(body) };
    return fetch('api/' + path, options).then(function (res) {
      return res.json().catch(function () { return { ok: false, error: 'HTTP ' + res.status }; });
    }, function () {
      document.getElementById('status').textContent = 'The Apple TV is not answering. Open Settings → Plugins → Set Up from a Computer on it again.';
      document.getElementById('status').className = 'error';
      return { ok: false, error: 'Not connected' };
    });
  }

  function el(tag, attrs, children) {
    var node = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (key) {
      if (key === 'text') node.textContent = attrs[key];
      else if (key === 'class') node.className = attrs[key];
      else if (key.indexOf('on') === 0) node.addEventListener(key.slice(2), attrs[key]);
      else node.setAttribute(key, attrs[key]);
    });
    (children || []).forEach(function (child) { if (child) node.appendChild(child); });
    return node;
  }

  function button(label, onClick, cls) { return el('button', { text: label, onclick: onClick, class: cls || '' }); }

  function load() {
    return api('state').then(function (result) {
      if (!result.ok) return;
      state = result;
      render();
    });
  }

  function apply(result, statusNode) {
    if (result && result.ok && result.repositories) { state = result; render(); }
    else if (statusNode) { statusNode.textContent = (result && result.error) || 'Failed'; statusNode.className = 'muted error'; }
  }

  function render() {
    document.getElementById('pluginsEnabled').checked = !!state.pluginsEnabled;
    document.getElementById('autoUpdate').checked = state.autoUpdate !== false;
    var container = document.getElementById('repos');
    container.textContent = '';
    var empty = document.getElementById('empty');
    empty.textContent = state.repositories.length ? '' : 'No repositories yet.';
    state.repositories.forEach(function (repo, index) { container.appendChild(renderRepo(repo, index)); });
  }

  function renderRepo(repo, index) {
    var status = el('p', { class: 'muted' });
    var meta = [repo.version ? 'v' + repo.version : '', repo.author, repo.scrapers.length + ' provider' + (repo.scrapers.length === 1 ? '' : 's')].filter(Boolean).join(' · ');
    var card = el('section', { class: 'card' }, [
      el('div', { class: 'row' }, [
        el('div', { class: 'grow' }, [el('h2', { text: repo.name }), el('div', { class: 'muted', text: meta })]),
        button(repo.updating ? 'Updating…' : 'Update', function (e) {
          e.target.disabled = true; e.target.textContent = 'Updating…';
          api('repositories/update', { url: repo.url }).then(function (r) { apply(r, status); });
        }),
        button('↑', function () { api('repositories/move', { url: repo.url, up: true }).then(function (r) { apply(r, status); }); }),
        button('↓', function () { api('repositories/move', { url: repo.url, up: false }).then(function (r) { apply(r, status); }); }),
        button('Remove', function () {
          if (!confirm('Remove ' + repo.name + ' and its providers?')) return;
          api('repositories/remove', { url: repo.url }).then(function (r) { apply(r, status); });
        }, 'danger')
      ]),
      el('div', { class: 'muted', text: repo.url }),
      repo.description ? el('p', { class: 'muted', text: repo.description }) : null,
      repo.error ? el('p', { class: 'muted error', text: '⚠︎ ' + repo.error }) : null,
      el('label', { class: 'switch muted' }, [
        el('input', { type: 'checkbox', onchange: function (e) {
          api('repositories/developer', { url: repo.url, enabled: e.target.checked }).then(function (r) { apply(r, status); });
        } }),
        document.createTextNode('Developer mode: download the code again before every search, or upload it from this computer')
      ]),
      status
    ]);
    card.querySelector('input[type=checkbox]').checked = !!repo.developer;
    // The providers that are on first: one turned on or off moves there, or back, at once.
    var first = repo.scrapers.filter(function (scraper) { return scraper.enabled; });
    var rest = repo.scrapers.filter(function (scraper) { return !scraper.enabled; });
    first.concat(rest).forEach(function (scraper) { card.appendChild(renderScraper(scraper, repo)); });
    return card;
  }

  function uploadCode(scraper, status) {
    var picker = el('input', { type: 'file', accept: '.js,.mjs,.cjs,text/javascript' });
    picker.onchange = function () {
      var file = picker.files && picker.files[0];
      if (!file) return;
      if (file.size > 7 * 1024 * 1024) { status.textContent = '✕ The file is larger than 7 MB.'; status.className = 'muted error'; return; }
      var reader = new FileReader();
      reader.onload = function () {
        status.textContent = 'Uploading ' + file.name + '…'; status.className = 'muted';
        api('scrapers/code', { id: scraper.id, code: String(reader.result || '') }).then(function (r) {
          if (r.ok) { open[scraper.id] = null; apply(r); }
          else { status.textContent = '✕ ' + (r.error || 'Failed'); status.className = 'muted error'; }
        });
      };
      reader.readAsText(file);
    };
    picker.click();
  }

  function renderScraper(scraper, repo) {
    var panel = el('div', { class: 'panel hidden' });
    var status = el('p', { class: 'muted' });
    var types = (scraper.types || []).map(function (t) { return t === 'tv' ? 'Series' : t.charAt(0).toUpperCase() + t.slice(1); }).join(', ');
    var resources = scraper.resources || ['stream'];
    var names = { stream: 'Streams', subtitles: 'Subtitles', catalog: 'Catalogs', meta: 'Metadata', ratings: 'Ratings' };
    var offers = resources.length === 1 && resources[0] === 'stream' ? '' : resources.map(function (r) { return names[r] || r; }).join(' + ');
    var info = [offers, types, (scraper.languages || []).join(', ').toUpperCase(), scraper.description].filter(Boolean).join(' · ');
    var toggle = el('input', { type: 'checkbox', onchange: function (e) {
      api('scrapers/enabled', { id: scraper.id, enabled: e.target.checked }).then(function (r) { apply(r); });
    } });
    toggle.checked = !!scraper.enabled;
    if (!scraper.manifestEnabled) toggle.disabled = true;
    var node = el('div', { class: 'scraper' }, [
      el('div', { class: 'row' }, [
        el('label', { class: 'switch grow' }, [toggle, el('span', {}, [
          el('b', { text: scraper.name }), el('span', { class: 'badge', text: 'v' + scraper.version }),
          scraper.manifestEnabled ? null : el('span', { class: 'badge', text: 'disabled by its repository' }),
          scraper.uploadedCode ? el('span', { class: 'badge', text: 'uploaded code' }) : null
        ])]),
        scraper.configPage ? el('a', { class: 'button', href: scraper.configPage, target: '_blank', rel: 'noopener', text: 'Configure' }) : null,
        scraper.cs3 ? settingsButtonCS3(scraper, panel) : button('Settings', function () { show('settings', scraper, panel); }),
        button('Test', function () { show('test', scraper, panel); }),
        button('Logs', function () { show('logs', scraper, panel); })
      ]),
      info ? el('div', { class: 'muted', text: info }) : null,
      repo && repo.developer ? el('div', { class: 'row devrow' }, [
        button('Upload code…', function () { uploadCode(scraper, status); }),
        scraper.uploadedCode ? button('Use the repository’s code', function () {
          api('scrapers/code/revert', { id: scraper.id }).then(function (r) { apply(r, status); });
        }) : null
      ]) : null,
      status,
      panel
    ]);
    if (open[scraper.id]) show(open[scraper.id], scraper, panel, true);
    return node;
  }

  function show(kind, scraper, panel, keep) {
    stopLogs(scraper.id);
    if (!keep && open[scraper.id] === kind) { open[scraper.id] = null; panel.className = 'panel hidden'; endCS3(scraper.id); return; }
    if (kind !== 'cs3settings') endCS3(scraper.id);
    open[scraper.id] = kind;
    panel.className = 'panel';
    panel.textContent = '';
    if (kind === 'settings') renderSettings(scraper, panel);
    if (kind === 'cs3settings') renderCS3Settings(scraper, panel);
    if (kind === 'test') renderTest(scraper, panel);
    if (kind === 'logs') renderLogs(scraper, panel);
  }

  // ---- A CloudStream plugin's own settings screen (as its gear opens it on the TV) ----

  function settingsButtonCS3(scraper, panel) {
    var b = button('Settings', function () { show('cs3settings', scraper, panel); });
    if (!scraper.cs3Settings) {
      b.disabled = true;
      b.title = 'Known once the plugin has loaded: turn it on first. Plugins without settings of their own have none here.';
    }
    return b;
  }

  function endCS3(id) {
    var session = cs3Sessions[id];
    if (!session) return;
    clearTimeout(session.timer);
    delete cs3Sessions[id];
    if (session.token && !session.ended) api('cs3/settings/leave', { token: session.token });
  }

  function renderCS3Settings(scraper, panel) {
    var session = cs3Sessions[scraper.id];
    if (session) {
      // The page redrew: the same screen, in the new panel.
      session.panel = panel; session.skeleton = null; session.version = null;
      if (session.last && session.ended) { update(session, session.last); return; }
      poll(session);
      return;
    }
    session = { id: scraper.id, token: null, version: null, panel: panel, skeleton: null, timer: null, ended: false, last: null };
    cs3Sessions[scraper.id] = session;
    panel.appendChild(el('p', { class: 'muted', text: 'Opening the plugin’s settings on the Apple TV…' }));
    api('cs3/settings/open', { id: scraper.id }).then(function (r) {
      if (cs3Sessions[scraper.id] !== session) { if (r.token) api('cs3/settings/leave', { token: r.token }); return; }
      session.token = r.token || null;
      update(session, r);
    });
  }

  function poll(session) {
    if (!session.token || session.ended) return;
    var version = session.version === null ? '' : String(session.version);
    api('cs3/settings?token=' + encodeURIComponent(session.token) + '&version=' + version).then(function (r) { update(session, r); });
  }

  function schedule(session, ms) {
    clearTimeout(session.timer);
    session.timer = setTimeout(function () { poll(session); }, ms);
  }

  function act(session, node, action, value) {
    return api('cs3/settings/action', { token: session.token, node: node, action: action, value: value === undefined ? null : value }).then(function (r) {
      if (!r.ok && session.skeleton) { session.skeleton.notice.textContent = '✕ ' + (r.error || 'Failed'); session.skeleton.notice.className = 'muted error'; }
      schedule(session, 250);
      return r;
    });
  }

  function update(session, r) {
    if (cs3Sessions[session.id] !== session) return;
    clearTimeout(session.timer);
    var panel = session.panel;
    if (!session.skeleton || session.skeleton.box.parentNode !== panel) {
      panel.textContent = '';
      var sk = { box: el('div'), status: el('p', { class: 'muted' }), notice: el('p', { class: 'muted' }), body: el('div'), footer: el('div', { class: 'row' }) };
      sk.box.appendChild(sk.status); sk.box.appendChild(sk.notice); sk.box.appendChild(sk.body); sk.box.appendChild(sk.footer);
      panel.appendChild(sk.box);
      session.skeleton = sk;
      // A new panel needs the windows again.
      if (!r.windows && r.phase === 'open') { session.version = null; poll(session); }
    }
    var sk2 = session.skeleton;
    if (!r.ok) {
      sk2.status.textContent = '✕ ' + (r.error || 'Failed'); sk2.status.className = 'error';
      sk2.body.textContent = ''; sk2.footer.textContent = '';
      session.ended = true; session.last = r;
      return;
    }
    sk2.notice.textContent = r.notice || ''; sk2.notice.className = 'muted';
    sk2.footer.textContent = '';
    if (r.phase === 'opening') {
      sk2.status.textContent = 'Opening the plugin’s settings on the Apple TV…' + (r.activity ? ' (' + r.activity + ')' : '');
      sk2.status.className = 'muted';
      sk2.footer.appendChild(button('Cancel', function () { endCS3(session.id); open[session.id] = null; panel.className = 'panel hidden'; }));
      schedule(session, 800);
    } else if (r.phase === 'open') {
      sk2.status.textContent = 'The plugin’s own settings, the same screen as on the TV. Changes apply when you press Done (the plugin loads again).';
      sk2.status.className = 'muted';
      if (r.windows) { session.version = r.version; renderWindows(session, r.windows); }
      sk2.footer.appendChild(button('Done', function () { act(session, null, 'done'); }, 'primary'));
      schedule(session, 700);
    } else if (r.phase === 'applying') {
      sk2.status.textContent = 'Applying the settings: the plugin is loading again…'; sk2.status.className = 'muted';
      sk2.body.textContent = '';
      schedule(session, 800);
    } else if (r.phase === 'finished') {
      sk2.body.textContent = '';
      sk2.status.textContent = r.applied ? '✓ Settings applied. The plugin uses them from its next search.' : 'Closed. Nothing was changed.';
      sk2.status.className = r.applied ? 'muted okText' : 'muted';
      if (r.problem !== null && r.problem !== undefined) { sk2.notice.textContent = '✕ The plugin’s screen stopped: ' + (r.problem || 'unknown error'); sk2.notice.className = 'muted error'; }
      session.ended = true; session.last = r;
    } else {
      sk2.body.textContent = '';
      sk2.status.textContent = '✕ ' + (r.message || r.error || 'Failed'); sk2.status.className = 'error';
      session.ended = true; session.last = r;
    }
  }

  function words(n) {
    var t = (n.text || '').trim();
    if (t) return t;
    var l = (n.label || '').trim();
    return l || null;
  }
  function isToggle(n) { return n.kind === 'checkbox' || n.kind === 'switch' || n.kind === 'radio'; }
  function isContainer(n) { return n.kind === 'column' || n.kind === 'row' || n.kind === 'list'; }

  // A toggle with one or two texts and nothing else: one row.
  function toggleRow(n) {
    if (n.kind !== 'row' && n.kind !== 'column') return null;
    var parts = [];
    (n.children || []).forEach(function (c) {
      var kids = c.children || [];
      if (c.kind === 'column' && kids.length && kids.every(function (k) { return k.kind === 'text' && !k.tappable; })) parts = parts.concat(kids);
      else parts.push(c);
    });
    var toggles = parts.filter(isToggle);
    var texts = parts.filter(function (p) { return p.kind === 'text' && !p.tappable && words(p); });
    // Its buttons beside it (a provider's "TEST"), drawn after the row.
    var extras = n.kind === 'row' ? parts.filter(isAction) : [];
    if (toggles.length !== 1 || !texts.length || texts.length > 2 || toggles.length + texts.length + extras.length !== parts.length) return null;
    var t = toggles[0];
    if (words(t)) return { toggle: t, title: words(t), subtitle: words(texts[0]), extras: extras };
    return { toggle: t, title: words(texts[0]) || '', subtitle: texts.length > 1 ? words(texts[1]) : null, extras: extras };
  }

  function isAction(n) {
    if (n.kind === 'button' || n.kind === 'iconButton') return true;
    return !!n.tappable && (n.kind === 'text' || n.kind === 'image' || n.kind === 'row' || n.kind === 'column');
  }

  // A tappable group of texts and pictures (a card).
  function tappableTile(n) {
    if (!n.tappable || (n.kind !== 'row' && n.kind !== 'column')) return null;
    var texts = [];
    function readable(c) {
      if (isContainer(c)) return (c.children || []).every(readable);
      if (c.kind === 'text') { var w = words(c); if (w) texts.push(w); return true; }
      return c.kind === 'image' || c.kind === 'other';
    }
    if (!(n.children || []).every(readable)) return null;
    // Marks (an arrow, "›", "▼") go; a leading picture (an emoji, a tick) goes before the title.
    var meaningful = texts.filter(hasWords);
    if (!meaningful.length) return null;
    var title = meaningful[0];
    if (!hasWords(texts[0]) && isPicture(texts[0])) title = texts[0] + ' ' + title;
    return { title: title, subtitle: meaningful.length > 1 ? meaningful[1] : null };
  }

  function hasWords(text) { return /[\p{L}\p{N}]/u.test(text); }
  function isPicture(text) { return /\p{Extended_Pictographic}|[\u2713\u2714\u2611]/u.test(text); }

  // A tappable group holding only pictures: its label (or '').
  function tappableImage(n) {
    if (!n.tappable || !isContainer(n) || !(n.children || []).length) return null;
    var label = null;
    function pictures(c) {
      if (isContainer(c)) return (c.children || []).every(pictures);
      if (c.kind !== 'image') return false;
      if (label === null) label = words(c);
      return true;
    }
    if (!(n.children || []).every(pictures)) return null;
    return label || '';
  }

  // A column's children; a plain text right before a field, dropdown or slider labels it.
  function columnItems(nodes) {
    var out = [];
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i], next = nodes[i + 1];
      if (next && (next.kind === 'field' || next.kind === 'dropdown' || next.kind === 'slider') &&
          n.kind === 'text' && !n.tappable && !n.heading && words(n)) {
        out.push({ node: next, label: words(n) }); i++;
        continue;
      }
      out.push({ node: n, label: null });
    }
    return out;
  }

  function renderWindows(session, windows) {
    var body = session.skeleton.body;
    var active = document.activeElement;
    var focusNode = active && active.getAttribute && body.contains(active) ? active.getAttribute('data-node') : null;
    var typed = focusNode && (active.tagName === 'INPUT' || active.tagName === 'TEXTAREA') && typeof active.selectionStart === 'number'
      ? { value: active.value, start: active.selectionStart, end: active.selectionEnd } : null;
    body.textContent = '';
    windows.forEach(function (win, index) {
      var top = index === windows.length - 1;
      var box = el('div', { class: 'cs3win' + (index > 0 ? ' cs3dialog' : '') + (top ? '' : ' cs3inactive') });
      if (win.title) box.appendChild(el('h3', { text: win.title }));
      var content = renderNode(session, win.root, false, null);
      if (content) box.appendChild(content);
      if (index > 0 && win.cancelable !== false) {
        box.appendChild(el('div', { class: 'row', style: 'margin-top:10px' }, [button('Close', function () { act(session, null, 'close'); })]));
      }
      body.appendChild(box);
    });
    if (focusNode) {
      var again = body.querySelector('[data-node="' + focusNode + '"]');
      if (again) {
        if (typed) again.value = typed.value;
        again.focus();
        if (typed && again.setSelectionRange) { try { again.setSelectionRange(typed.start, typed.end); } catch (e) {} }
      }
    }
  }

  function renderNode(session, n, inRow, label) {
    var out = renderLeafOrGroup(session, n, inRow, label);
    if (out && n.enabled === false) {
      out.classList.add('cs3off');
      if (/^(INPUT|BUTTON|SELECT|TEXTAREA)$/.test(out.tagName)) out.disabled = true;
      Array.prototype.forEach.call(out.querySelectorAll('input,button,select,textarea'), function (x) { x.disabled = true; });
    }
    return out;
  }

  function renderLeafOrGroup(session, n, inRow, label) {
    var click = function () { act(session, n.id, 'click'); };
    if (isContainer(n)) {
      var row = toggleRow(n);
      if (row && !row.extras.length) return toggleEl(session, row.toggle, row.title, row.subtitle);
      if (row) {
        var withExtras = el('div', { class: 'cs3row' }, [toggleEl(session, row.toggle, row.title, row.subtitle)]);
        withExtras.firstChild.style.flex = '1';
        row.extras.forEach(function (x) { var v = renderNode(session, x, true, null); if (v) withExtras.appendChild(v); });
        return withExtras;
      }
      var tile = tappableTile(n);
      if (tile) return tileEl(tile.title, tile.subtitle, click);
      var image = tappableImage(n);
      if (image !== null) return button(image || '•', click);
      if (n.kind === 'row') {
        var line = el('div', { class: 'cs3row' });
        (n.children || []).forEach(function (c) { var x = renderNode(session, c, true, null); if (x) line.appendChild(x); });
        return line;
      }
      var column = el('div', { class: 'cs3col' });
      columnItems(n.children || []).forEach(function (item) {
        var x = renderNode(session, item.node, false, item.label);
        if (x) column.appendChild(x);
      });
      return column;
    }
    var w = words(n);
    switch (n.kind) {
      case 'text':
        if (!w || !(n.text || '').trim()) return null;
        if (n.tappable) return inRow ? button(w, click) : tileEl(w, null, click);
        return n.heading ? el('h3', { text: w }) : el('div', { class: 'cs3text', text: w });
      case 'button':
        return button(w || '…', click);
      case 'iconButton':
        return button(w || '•', click);
      case 'image':
        return n.tappable ? button(w || '•', click) : null;
      case 'checkbox': case 'switch': case 'radio':
        return toggleEl(session, n, w || label || '', null);
      case 'field':
        return fieldEl(session, n, label);
      case 'dropdown': {
        var select = el('select', { 'data-node': String(n.id) }, (n.options || []).map(function (option, i) {
          return el('option', { value: String(i), text: String(option) });
        }));
        if (typeof n.selected === 'number') select.value = String(n.selected);
        select.onchange = function () { act(session, n.id, 'select', parseInt(select.value, 10)); };
        return el('div', { class: 'field' }, [(label || w) ? el('label', { text: label || w }) : null, select]);
      }
      case 'slider': {
        var max = typeof n.max === 'number' && n.max > 0 ? n.max : 100;
        var range = el('input', { type: 'range', min: '0', max: String(max), 'data-node': String(n.id) });
        range.value = String(typeof n.value === 'number' ? n.value : 0);
        var shown = el('span', { text: range.value });
        range.oninput = function () { shown.textContent = range.value; };
        range.onchange = function () { act(session, n.id, 'slide', parseInt(range.value, 10)); };
        return el('div', { class: 'field' }, [label ? el('label', { text: label }) : null, el('div', { class: 'cs3slider' }, [range, shown])]);
      }
      case 'progress': {
        var bar = el('progress');
        if (typeof n.max === 'number' && n.max > 0) { bar.max = n.max; bar.value = Math.min(n.value || 0, n.max); }
        return bar;
      }
      case 'page':
        return el('p', { class: 'muted', text: 'The plugin shows a web page here, which Nuvio can’t display.' });
      default:
        return null;
    }
  }

  function tileEl(title, subtitle, onClick) {
    return el('button', { class: 'cs3tile', onclick: onClick }, [
      el('b', { text: title }), subtitle ? el('div', { class: 'muted', text: subtitle }) : null
    ]);
  }

  function toggleEl(session, t, title, subtitle) {
    var input = el('input', { type: t.kind === 'radio' ? 'radio' : 'checkbox', 'data-node': String(t.id) });
    input.checked = !!t.checked;
    input.onchange = function () { act(session, t.id, 'click'); };
    var label = el('label', { class: 'switch' + (t.enabled === false ? ' cs3off' : '') }, [input, el('span', {}, [
      el('span', { text: title }), subtitle ? el('div', { class: 'muted', text: subtitle }) : null
    ])]);
    if (t.enabled === false) input.disabled = true;
    return label;
  }

  function fieldEl(session, n, label) {
    var kinds = { password: 'password', number: 'number', email: 'email', url: 'url' };
    var input = n.input === 'multiline' ? el('textarea', { rows: '3' }) : el('input', { type: kinds[n.input] || 'text' });
    input.setAttribute('data-node', String(n.id));
    input.setAttribute('autocomplete', 'off');
    input.setAttribute('spellcheck', 'false');
    input.value = n.text || '';
    input.placeholder = n.hint || '';
    var timer = null;
    function send() { clearTimeout(timer); timer = null; return act(session, n.id, 'text', input.value); }
    input.oninput = function () { clearTimeout(timer); timer = setTimeout(send, 400); };
    input.onblur = function () { if (timer) send(); };
    input.onkeydown = function (e) {
      if (e.key === 'Enter' && n.input !== 'multiline') {
        e.preventDefault();
        send().then(function () { act(session, n.id, 'submit'); });
      }
    };
    var title = label || n.label;
    return el('div', { class: 'field' }, [title ? el('label', { text: title }) : null, input]);
  }

  function renderSettings(scraper, panel) {
    panel.appendChild(el('p', { class: 'muted', text: 'Loading the provider’s settings…' }));
    api('scrapers/settings?id=' + encodeURIComponent(scraper.id)).then(function (result) {
      panel.textContent = '';
      if (!result.ok) { panel.appendChild(el('p', { class: 'error', text: result.error || 'Failed' })); return; }
      if (!result.fields.length) { panel.appendChild(el('p', { class: 'muted', text: 'This provider has no settings.' })); return; }
      var form = el('div');
      var inputs = {};
      // Everything typed so far, by key, also in fields a newer form hides; they get it back.
      var typed = {};
      var generation = 0;
      var layoutFailed = false;
      var status = el('p', { class: 'muted' });
      function passwordHint(field, hints) {
        var hint = hints && hints[field.key];
        return hint ? 'Saved ' + hint + ' · leave empty to keep' : (field.placeholder || '');
      }
      function values() {
        var out = {};
        Object.keys(inputs).forEach(function (key) {
          var item = inputs[key];
          out[key] = item.field.type === 'toggle' ? item.input.checked : item.input.value;
        });
        return out;
      }
      // The fields; a value in `keep` wins over the one from the Apple TV.
      function draw(fields, vals, hints, keep) {
        form.textContent = '';
        inputs = {};
        fields.forEach(function (field) {
          if (field.type === 'info') {
            form.appendChild(el('div', { class: 'field' }, [
              field.label ? el('b', { text: field.label }) : null,
              field.description ? el('div', { class: 'muted', text: field.description }) : null
            ]));
            return;
          }
          var input;
          var value = keep && Object.prototype.hasOwnProperty.call(keep, field.key) ? keep[field.key] : vals[field.key];
          if (field.type === 'select') {
            input = el('select', {}, field.options.map(function (o) { return el('option', { value: o.value, text: o.label }); }));
            input.value = value;
            if (input.selectedIndex < 0) input.value = vals[field.key];
          } else if (field.type === 'toggle') {
            input = el('input', { type: 'checkbox' });
            input.checked = !!value;
          } else {
            input = el('input', { type: field.type === 'password' ? 'password' : 'text', autocomplete: 'off', spellcheck: 'false' });
            input.value = value || '';
            input.placeholder = field.type === 'password' ? passwordHint(field, hints) : (field.placeholder || '');
          }
          input.setAttribute('data-key', field.key);
          // The form depends on this one: ask the provider for it again.
          if (field.refreshOnChange && (field.type === 'select' || field.type === 'toggle')) input.addEventListener('change', relayout);
          inputs[field.key] = { field: field, input: input };
          var label = field.type === 'toggle'
            ? el('label', { class: 'switch' }, [input, document.createTextNode(field.label)])
            : el('label', { text: field.label });
          form.appendChild(el('div', { class: 'field' }, [
            label,
            field.type === 'toggle' ? null : input,
            field.description ? el('div', { class: 'muted', text: field.description }) : null
          ]));
        });
      }
      function remember() {
        var now = values();
        Object.keys(now).forEach(function (key) { typed[key] = now[key]; });
      }
      function relayout() {
        remember();
        var mine = ++generation;
        api('scrapers/layout', { id: scraper.id, values: typed }).then(function (r) {
          if (mine !== generation) return;
          if (!r.ok) {
            layoutFailed = true;
            status.textContent = '✕ ' + (r.error || 'Failed'); status.className = 'muted error';
            return;
          }
          if (layoutFailed) { layoutFailed = false; status.textContent = ''; status.className = 'muted'; }
          // Kept as it is now: focus, the cursor, and what was typed while the provider answered.
          var active = document.activeElement;
          var focusKey = active && form.contains(active) ? active.getAttribute('data-key') : null;
          var cursor = focusKey && active.tagName === 'INPUT' && typeof active.selectionStart === 'number'
            ? { start: active.selectionStart, end: active.selectionEnd } : null;
          remember();
          draw(r.fields, r.values, r.saved, typed);
          var again = focusKey && inputs[focusKey] ? inputs[focusKey].input : null;
          if (again) {
            again.focus();
            if (cursor && again.setSelectionRange) { try { again.setSelectionRange(cursor.start, cursor.end); } catch (e) {} }
          }
        });
      }
      draw(result.fields, result.values, result.saved, null);
      var actions = el('div', { class: 'row' }, [
        button('Save', function () {
          status.textContent = 'Saving…'; status.className = 'muted';
          layoutFailed = false;
          api('scrapers/settings', { id: scraper.id, values: values() }).then(function (r) {
            if (r.ok) {
              status.textContent = '✓ Saved on the Apple TV'; status.className = 'muted okText';
              Object.keys(inputs).forEach(function (key) {
                var item = inputs[key];
                if (item.field.type !== 'password') return;
                item.input.value = '';
                typed[key] = '';
                item.input.placeholder = passwordHint(item.field, r.saved);
              });
            }
            else { status.textContent = '✕ ' + (r.error || 'Failed'); status.className = 'muted error'; }
          });
        }, 'primary'),
        result.canVerify ? button('Verify', function () {
          status.textContent = 'Checking…'; status.className = 'muted';
          layoutFailed = false;
          api('scrapers/verify', { id: scraper.id, values: values() }).then(function (r) {
            status.textContent = (r.ok ? '✓ ' : '✕ ') + (r.message || r.error || '');
            status.className = 'muted ' + (r.ok ? 'okText' : 'error');
          });
        }) : null
      ]);
      panel.appendChild(form);
      panel.appendChild(actions);
      panel.appendChild(status);
    });
  }

  function renderTest(scraper, panel) {
    var type = el('select', { class: 'auto' }, [el('option', { value: 'movie', text: 'Movie' }), el('option', { value: 'series', text: 'Episode' })]);
    var imdb = el('input', { type: 'text', value: 'tt0133093', spellcheck: 'false' });
    var season = el('input', { type: 'text', value: '1', class: 'small', inputmode: 'numeric' });
    var episode = el('input', { type: 'text', value: '1', class: 'small', inputmode: 'numeric' });
    var episodeFields = el('div', { class: 'row hidden' }, [
      el('label', { text: 'Season' }), season, el('label', { text: 'Episode' }), episode
    ]);
    type.onchange = function () {
      var isMovie = type.value === 'movie';
      imdb.value = isMovie ? 'tt0133093' : 'tt0903747';
      episodeFields.className = isMovie ? 'row hidden' : 'row';
    };
    var output = el('div');
    var run = button('Run', function () {
      run.disabled = true; output.textContent = ''; output.appendChild(el('p', { class: 'muted', text: 'Searching…' }));
      api('scrapers/test', { id: scraper.id, type: type.value, imdbId: imdb.value, season: parseInt(season.value, 10) || 1, episode: parseInt(episode.value, 10) || 1 }).then(function (r) {
        run.disabled = false; output.textContent = '';
        output.appendChild(el('p', { class: r.ok ? 'okText' : 'error', text: (r.sample ? r.sample + ': ' : '') + (r.summary || r.error || 'Failed') }));
        (r.streams || []).forEach(function (s) {
          output.appendChild(el('div', { class: 'stream' }, [
            el('b', { text: s.name }), el('span', { class: 'badge', text: s.kind }), el('div', { text: s.description })
          ]));
        });
        if (r.subtitles && r.subtitles.length) {
          output.appendChild(el('h3', { text: 'Subtitles', class: 'section' }));
          r.subtitles.forEach(function (sub) {
            var host = '';
            try { host = new URL(sub.url).host; } catch (e) { host = sub.url; }
            output.appendChild(el('div', { class: 'stream' }, [
              el('b', { text: sub.label || sub.language }), el('span', { class: 'badge', text: sub.language }), el('div', { text: host })
            ]));
          });
        }
        (r.sections || []).forEach(function (section) {
          output.appendChild(el('h3', { text: section.title, class: 'section' }));
          if (section.error) output.appendChild(el('p', { class: 'error', text: '✕ ' + section.error }));
          (section.lines || []).forEach(function (line) {
            output.appendChild(el('div', { class: 'stream' }, [el('div', { text: line })]));
          });
          if (!section.error && !(section.lines || []).length) output.appendChild(el('p', { class: 'muted', text: section.summary }));
        });
        if (r.log && r.log.length) output.appendChild(logView(r.log));
      });
    }, 'primary');
    panel.appendChild(el('div', { class: 'row' }, [type, el('div', { class: 'grow' }, [imdb]), run]));
    panel.appendChild(episodeFields);
    panel.appendChild(output);
  }

  function logView(entries) {
    var box = el('div', { class: 'log' });
    entries.forEach(function (entry) {
      box.appendChild(el('div', { class: entry.level, text: (entry.time ? new Date(entry.time).toLocaleTimeString() + ' ' : '') + entry.message }));
    });
    return box;
  }

  function renderLogs(scraper, panel) {
    var box = el('div');
    var clear = button('Clear', function () { api('scrapers/logs/clear', { id: scraper.id }).then(refresh); });
    panel.appendChild(el('div', { class: 'row' }, [el('span', { class: 'muted grow', text: 'Newest last, requests in blue (keys hidden). Updates every 2 seconds while open.' }), clear]));
    panel.appendChild(box);
    function refresh() {
      api('scrapers/logs?id=' + encodeURIComponent(scraper.id)).then(function (r) {
        box.textContent = '';
        if (!r.entries || !r.entries.length) { box.appendChild(el('p', { class: 'muted', text: 'Nothing logged yet.' })); return; }
        var view = logView(r.entries);
        box.appendChild(view);
        view.scrollTop = view.scrollHeight;
      });
    }
    refresh();
    logTimers[scraper.id] = setInterval(refresh, 2000);
  }

  function stopLogs(id) { if (logTimers[id]) { clearInterval(logTimers[id]); delete logTimers[id]; } }

  document.getElementById('addRepo').onclick = function () {
    var input = document.getElementById('repoUrl');
    var status = document.getElementById('addStatus');
    var url = input.value.trim();
    if (!url) return;
    status.textContent = 'Adding…'; status.className = 'muted';
    api('repositories/add', { url: url }).then(function (r) {
      if (r.ok) { input.value = ''; status.textContent = '✓ Added ' + r.added; status.className = 'muted okText'; apply(r); }
      else { status.textContent = '✕ ' + (r.error || 'Failed'); status.className = 'muted error'; }
    });
  };
  document.getElementById('repoUrl').addEventListener('keydown', function (e) { if (e.key === 'Enter') document.getElementById('addRepo').click(); });
  document.getElementById('pluginsEnabled').onchange = function (e) { api('plugins-enabled', { enabled: e.target.checked }).then(function (r) { apply(r); }); };
  document.getElementById('autoUpdate').onchange = function (e) { api('auto-update', { enabled: e.target.checked }).then(function (r) { apply(r); }); };

  // Leaving the page closes its settings screens on the TV (what was changed still applies).
  window.addEventListener('pagehide', function () {
    Object.keys(cs3Sessions).forEach(function (id) {
      var session = cs3Sessions[id];
      if (!session.token || session.ended) return;
      try {
        fetch('api/cs3/settings/leave', { method: 'POST', keepalive: true, headers: { 'Content-Type': 'application/json', 'X-Nuvio': '1' }, body: JSON.stringify({ token: session.token }) });
      } catch (e) {}
    });
  });

  load();
})();
</script>
</body>
</html>
"""#
}
