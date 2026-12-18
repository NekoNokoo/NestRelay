import CoreGraphics
import Foundation
import ImageIO

enum MobileWeb {
  static func asset(_ path: String) -> (String, Data)? {
    switch path {
    case "/": return ("text/html; charset=utf-8", Data(page.utf8))
    case "/app.js": return ("text/javascript; charset=utf-8", Data(script.utf8))
    case "/app.css": return ("text/css; charset=utf-8", Data(styles.utf8))
    case "/manifest.webmanifest": return ("application/manifest+json", Data(manifest.utf8))
    case "/icon.png": return large.map { ("image/png", $0) }
    case "/small.png": return small.map { ("image/png", $0) }
    default: return nil
    }
  }

  private static let small = icon(192)
  private static let large = icon(512)

  // Render the paths from docs/brand/NestRelay-mark.svg without requiring AppKit in RelayService.
  private static func icon(_ side: Int) -> Data? {
    let data = NSMutableData()
    guard let context = CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { return nil }
    let scale = CGFloat(side) / 1024
    context.translateBy(x: 0, y: CGFloat(side))
    context.scaleBy(x: scale, y: -scale)
    context.setFillColor(red: 0.11, green: 0.11, blue: 0.11, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    context.setStrokeColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1)
    context.setLineWidth(88)
    context.setLineJoin(.round)
    context.setLineCap(.round)
    context.addLines(between: [CGPoint(x: 224, y: 436), CGPoint(x: 512, y: 256), CGPoint(x: 800, y: 436)])
    context.move(to: CGPoint(x: 320, y: 768))
    context.addLines(between: [
      CGPoint(x: 320, y: 768), CGPoint(x: 320, y: 376),
      CGPoint(x: 704, y: 768), CGPoint(x: 704, y: 376),
    ])
    context.strokePath()
    context.setFillColor(red: 0.29, green: 0.87, blue: 0.50, alpha: 1)
    context.fillEllipse(in: CGRect(x: 650, y: 174, width: 108, height: 108))
    guard let image = context.makeImage() else { return nil }
    CGImageDestinationAddImage(file, image, nil)
    return CGImageDestinationFinalize(file) ? data as Data : nil
  }

  private static let manifest = #"""
    {"name":"Nest Relay","short_name":"Nest Relay","start_url":"/","display":"standalone",
     "background_color":"#141615","theme_color":"#141615","icons":[
      {"src":"/small.png","sizes":"192x192","type":"image/png"},
      {"src":"/icon.png","sizes":"512x512","type":"image/png"}]}
    """#

  private static let page = #"""
    <!doctype html>
    <html lang="en"><head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <title>Nest Relay</title>
    <link rel="manifest" href="/manifest.webmanifest">
    <link rel="apple-touch-icon" href="/small.png">
    <link rel="icon" href="/small.png">
    <link rel="stylesheet" href="/app.css">
    <script defer src="/app.js"></script>
    </head><body>
    <header><img src="/small.png" width="36" height="36" alt="">Nest Relay</header>
    <p role="status" id="notice"></p>
    <form hidden>
      <h1 id="link"></h1><p id="instructions"></p>
      <input id="code" required autocomplete="one-time-code" autocapitalize="none" spellcheck="false" maxlength="256">
      <button id="submit"></button>
    </form>
    <main hidden>
      <section>
        <div id="label"></div><h1 id="active"></h1>
        <div id="mode"></div>
        <div class="metrics">
          <div><small id="download"></small><strong id="down"></strong></div>
          <div><small id="upload"></small><strong id="up"></strong></div>
          <div><small id="latency"></small><strong id="ms"></strong></div>
        </div>
        <small id="age"></small>
      </section>
      <p id="time"></p>
      <h2 id="route"></h2>
      <div id="options"></div>
      <p id="hint"></p>
    </main>
    </body></html>
    """#

  private static let styles = #"""
    :root{color-scheme:light dark;--bg:#f4f5f1;--panel:white;--ink:#191d1b;--muted:#58605b;
      --accent:#09693c;--tint:#e1f6e8;--line:#101d1617;font:16px system-ui,sans-serif}
    @media(prefers-color-scheme:dark){
      :root{--bg:#111311;--panel:#202320;--ink:#f8f5ec;--muted:#b0b9b2;
        --accent:#73e79c;--tint:#193326;--line:#ffffff1f}
    }
    body{max-width:32rem;margin:auto;background:var(--bg);color:var(--ink);
      padding:calc(20px + env(safe-area-inset-top)) 16px calc(28px + env(safe-area-inset-bottom));
      overflow-wrap:anywhere}
    header,button{display:flex;align-items:center;gap:10px}
    header{font-size:21px;font-weight:650;letter-spacing:-.7px;margin-bottom:22px}
    img{border-radius:10px}
    p,small{font-size:13px;color:var(--muted);line-height:1.5}
    #notice{font-size:15px;color:var(--ink);font-weight:550}
    h1{letter-spacing:-1px;font-size:27px;margin:6px 0}
    h2{font-size:19px;letter-spacing:-.4px;margin:24px 0 12px}
    section,form{padding:20px;border-radius:24px;background:var(--panel)}
    section{background:radial-gradient(ellipse at top right,#4ade8029,transparent 65%),var(--panel)}
    #label{font-size:13px;font-weight:650;color:var(--accent)}
    #mode{font-size:15px}
    .metrics{border-top:1px solid var(--line);padding-top:14px;margin:20px 0 8px;
      display:grid;grid-template-columns:1fr 1fr .85fr;gap:6px}
    strong{display:block;font-variant-numeric:tabular-nums;font-size:clamp(13px,4vw,18px);margin-top:4px}
    button,input{font:inherit;color:inherit;border-radius:16px;border:1px solid transparent;
      background:var(--panel);width:100%;box-sizing:border-box;padding:15px;margin:6px 0}
    button{text-align:left;cursor:pointer;font-weight:550}
    button:disabled{cursor:default}
    button:disabled[aria-pressed=false]{opacity:.55}
    button[aria-pressed=true]{background:var(--tint);color:var(--accent);border-color:var(--accent)}
    button[aria-pressed=true]::after{content:"✓";margin-left:auto;font-weight:750}
    input{background:var(--bg);border-color:var(--line)}
    form button{background:#4ade80;color:#112218;justify-content:center}
    h3{font-size:14px;color:var(--muted);margin:20px 4px 8px}
    #time,#hint{margin:10px 4px}
    """#

  private static let script = #"""
    'use strict';
    const browser = crypto.randomUUID();
    let code = location.hash.slice(1);
    if (code) history.replaceState(null, '', '/');
    const ru = navigator.language.startsWith('ru');
    document.documentElement.lang = ru ? 'ru' : 'en';
    const t = (a,b) => ru ? a : b;
    const el = id => document.getElementById(id);
    const text = (id,value) => { el(id).textContent = value; };
    const form = document.querySelector('form');
    const main = document.querySelector('main');
    const notice = value => text('notice',value);
    const auto = t('Авто','Auto');
    const all = auto + t(' · Все серверы',' · All servers');
    text('link', t('Привязка телефона','Pair this phone'));
    text('instructions', t('Создайте одноразовый код в разделе «Управление с телефона» на Mac. Код действует две минуты.',
      'Generate a one-time code under Phone access on your Mac. It expires in two minutes.'));
    el('code').placeholder = t('Одноразовый код','One-time code');
    el('code').setAttribute('aria-label',el('code').placeholder);
    text('submit', t('Подключить','Pair'));
    text('label', t('Активный выход','Active exit'));
    text('download', t('↓ Приём','↓ Download'));
    text('upload', t('↑ Отдача','↑ Upload'));
    text('latency', t('Задержка','Latency'));
    text('route', t('Основной маршрут','Default route'));
    text('hint', t('Выбор сразу меняет основной маршрут. Правила клиентов сохраняются.',
      'Selection changes the default route immediately. Client rules stay in place.'));

    function speed(bytes) {
      let unit = 0;
      while (bytes >= 1000 && unit < 3) { bytes /= 1000; unit++; }
      const labels = ru ? ['Б/с','КБ/с','МБ/с','ГБ/с'] : ['B/s','KB/s','MB/s','GB/s'];
      return bytes.toLocaleString(undefined,{maximumFractionDigits:bytes < 10 ? 1 : 0}) + ' ' + labels[unit];
    }
    let revision = 0;
    let state, layout, polling = false, sending = false, online = false, message = '';
    let pending = sessionStorage.getItem('operation');
    function available() {
      return online && navigator.onLine && !document.hidden && state?.running && !state.busy && !sending;
    }
    function controls() {
      for (const button of el('options').querySelectorAll('button')) {
        const selected = button.dataset.mode === state.mode;
        button.setAttribute('aria-pressed',String(selected));
        button.disabled = selected || !available();
      }
    }
    function options(nodes) {
      const key = JSON.stringify(nodes);
      if (key === layout) return;
      layout = key;
      const root = el('options');
      root.replaceChildren();
      function choice(mode,label) {
        const button = document.createElement('button');
        button.dataset.mode = mode;
        button.textContent = label;
        button.onclick = () => change(mode);
        root.append(button);
      }
      if (!nodes.length) return;
      choice('*',all);
      const groups = new Map(nodes.map(n => [n.group,n.server]));
      for (const [group,server] of groups) {
        const heading = document.createElement('h3');
        heading.textContent = server;
        root.append(heading);
        choice(group,auto + ' · ' + server);
        for (const node of nodes.filter(n => n.group === group)) {
          const name = node.name?.trim();
          const label = name && name !== server ? name : '';
          choice(node.id,!label ? node.proto : label.toLowerCase().includes(node.proto.toLowerCase()) ?
            label : node.proto + ' · ' + label);
        }
      }
    }
    function render(s) {
      state = s;
      online = navigator.onLine;
      form.hidden = true;
      main.hidden = false;
      const names = new Map([['*',all],['block',t('Заблокировано','Blocked')],['direct',t('Напрямую','Direct')]]);
      for (const n of s.nodes) {
        names.set(n.id,n.server + ' · ' + n.proto);
        names.set(n.group,auto + ' · ' + n.server);
      }
      text('active',s.running ? names.get(s.active) ?? '—' : t('Остановлено','Stopped'));
      text('mode',t('Режим · ','Mode · ') + (names.get(s.mode) ?? '—'));
      text('up',speed(s.up));
      text('down',speed(s.down));
      text('ms',s.ms == null ? '—' : s.ms + t(' мс',' ms'));
      const age = Math.floor(s.age);
      const elapsed = age < 60 ? age + t(' с',' s') : age < 3600 ?
        Math.floor(age/60) + t(' мин',' min') : Math.floor(age/3600) + t(' ч',' h');
      text('age',s.age == null ? t('Проверок пока нет','No checks yet') :
        t('Проверка · ','Checked · ') + elapsed + t(' назад',' ago'));
      text('time',t('Обновлено в ','Updated at ') + new Date().toLocaleTimeString());
      options(s.nodes);
      controls();
      if (pending && !s.busy && pending !== s.last?.toLowerCase()) {
        pending = null;
        sessionStorage.removeItem('operation');
        message = t('Результат неизвестен. Проверьте маршрут.', 'Result unknown. Check the current route.');
      }
      if (pending && pending === s.last?.toLowerCase() && ['ok','failed'].includes(s.result)) {
        message = s.result === 'ok' ? t('Маршрут изменён','Route changed') :
          t('Не удалось изменить маршрут','Route change failed');
        sessionStorage.removeItem('operation');
        pending = null;
      }
      notice(s.busy || sending ? t('Проверяем маршрут…','Checking route…') :
        pending ? t('Ожидаем результат','Waiting for result') : message);
    }
    function disconnected() {
      online = false;
      controls();
      notice(t('Нет связи с Mac','Mac unreachable'));
    }
    function request(path,body,csrf) {
      const headers = {};
      if (body) headers['Content-Type'] = 'application/json';
      if (csrf) headers['X-CSRF'] = csrf;
      return fetch(path,{method:body ? 'POST' : 'GET',body:JSON.stringify(body),headers,
        cache:'no-store',redirect:'error',signal:AbortSignal.timeout(3000)});
    }
    async function poll() {
      if (polling || sending || document.hidden) return;
      if (!navigator.onLine) return disconnected();
      const started = revision;
      polling = true;
      try {
        if (code) {
          const response = await request('/pair',{code,browser});
          if (response.status === 202) {
            const {number} = await response.json();
            return notice(t('Сверьте код на Mac и подтвердите привязку · ','Match the code and approve on your Mac · ') + number);
          }
          if (response.status === 403) {
            code = '';
            form.hidden = false;
            return notice(t('Введите новый код','Enter a new code'));
          }
          if (!response.ok) throw Error();
          code = '';
        }
        const response = await request('/status');
        if (started !== revision) return;
        if (response.status === 401) {
          state = null;
          message = '';
          options([]);
          for (const id of ['active','mode','up','down','ms','age','time']) text(id,'');
          main.hidden = true;
          form.hidden = false;
          online = false;
          pending = null;
          sessionStorage.removeItem('operation');
          notice('');
          return;
        }
        if (!response.ok) throw Error();
        const snapshot = await response.json();
        if (!sending && started === revision && navigator.onLine) render(snapshot);
      } catch { disconnected(); }
      finally { polling = false; }
    }
    async function change(mode) {
      if (!available() || mode === state.mode) return;
      const id = crypto.randomUUID();
      pending = id;
      sessionStorage.setItem('operation',id);
      revision++;
      sending = true;
      controls();
      notice(t('Проверяем маршрут…','Checking route…'));
      try {
        const response = await request('/switch',{id,version:state.version,mode},state.csrf);
        if (response.status !== 202) {
          pending = null;
          sessionStorage.removeItem('operation');
          message = response.status === 409 ? t('Настройки изменились. Проверьте выбор.',
            'Settings changed. Review your selection.') : t('Запрос отклонён','Request declined');
        }
      } catch { disconnected(); }
      finally {
        online = false;
        sending = false;
        poll();
      }
    }
    form.onsubmit = event => {
      event.preventDefault();
      code = el('code').value.trim();
      if (!code) return;
      el('code').value = '';
      revision++;
      form.hidden = true;
      poll();
    };
    window.addEventListener('offline',disconnected);
    window.addEventListener('online',poll);
    document.addEventListener('visibilitychange',() => {
      online = false;
      controls();
      poll();
    });
    setInterval(poll,3000);
    poll();
    """#
}
