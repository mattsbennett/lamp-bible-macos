import Foundation

/// Design pages of the kind Lamp's kit will make (the slide design layer
/// plan's items 6 and 7), for the design gates: each draws from the theme's
/// tokens alone and marks where Lamp's words go with `data-lamp-frame`.
enum DesignFixtures {
    /// Cards under a heading, as many as the `columns` setting asks: CSS
    /// alone.
    static let cards = """
    <!doctype html>
    <html><head><meta charset="utf-8">
    <script type="application/lamp-settings+json">
    [{"name": "columns", "kind": "count", "label": "Cards", "default": 3, "min": 2, "max": 4},
     {"name": "rule", "kind": "toggle", "label": "Accent rule", "default": true}]
    </script>
    <style>
    html, body { margin: 0; width: 100%; height: 100%; overflow: hidden; background: var(--lamp-ground); }
    .slide { position: absolute; inset: 0; box-sizing: border-box; display: flex; flex-direction: column;
      padding: calc(64 * var(--lamp-unit)) calc(72 * var(--lamp-unit)); gap: calc(40 * var(--lamp-unit)); }
    .heading { flex: 0 0 calc(150 * var(--lamp-unit)); box-sizing: border-box;
      padding: calc(8 * var(--lamp-unit)) calc(4 * var(--lamp-unit));
      border-bottom: calc(3 * var(--lamp-unit)) solid var(--lamp-accent); }
    .cards { flex: 1; display: grid; grid-template-columns: repeat(var(--columns, 3), 1fr); gap: calc(32 * var(--lamp-unit)); }
    .card { box-sizing: border-box; padding: calc(28 * var(--lamp-unit)); border-radius: calc(18 * var(--lamp-unit));
      background: color-mix(in srgb, var(--lamp-ink) 8%, var(--lamp-ground));
      border: calc(2 * var(--lamp-unit)) solid color-mix(in srgb, var(--lamp-accent) 40%, var(--lamp-ground));
      box-shadow: 0 calc(10 * var(--lamp-unit)) calc(30 * var(--lamp-unit)) rgba(0, 0, 0, 0.3); }
    .card.ruled { border-top: calc(6 * var(--lamp-unit)) solid var(--lamp-accent); }
    </style></head><body>
    <div class="slide">
      <div class="heading" data-lamp-frame="heading" data-lamp-frame-anchor="bottom" data-lamp-frame-takes="title"></div>
      <div class="cards" id="cards"></div>
    </div>
    <script>
    const columns = Math.max(2, Math.min(4, Number(window.lampSettings.columns ?? 3)));
    const cards = document.getElementById("cards");
    cards.style.setProperty("--columns", columns);
    for (let index = 1; index <= columns; index++) {
      const card = document.createElement("div");
      card.className = window.lampSettings.rule === false ? "card" : "card ruled";
      card.dataset.lampFrame = "card-" + index;
      card.dataset.lampFrameSize = "34";
      cards.appendChild(card);
    }
    </script></body></html>
    """

    /// A table with a header band and banded rows: a title over a header
    /// row and `rows` rows of three cells, each cell a frame.
    static let table = """
    <!doctype html>
    <html><head><meta charset="utf-8">
    <script type="application/lamp-settings+json">
    {"settings": [{"name": "rows", "kind": "count", "label": "Rows", "default": 3, "min": 2, "max": 5},
                  {"name": "band", "kind": "amount", "label": "Banding", "default": 0.06, "min": 0, "max": 0.2}]}
    </script>
    <style>
    html, body { margin: 0; width: 100%; height: 100%; overflow: hidden; background: var(--lamp-ground); }
    .slide { position: absolute; inset: 0; box-sizing: border-box; display: flex; flex-direction: column;
      padding: calc(56 * var(--lamp-unit)) calc(64 * var(--lamp-unit)); gap: calc(28 * var(--lamp-unit)); }
    .title { flex: 0 0 calc(120 * var(--lamp-unit)); box-sizing: border-box; padding: calc(6 * var(--lamp-unit)) 0; }
    .table { flex: 1; display: flex; flex-direction: column; }
    .row { flex: 1; display: grid; grid-template-columns: repeat(3, 1fr); grid-template-rows: 100%;
      border-bottom: calc(2 * var(--lamp-unit)) solid color-mix(in srgb, var(--lamp-ink) 16%, var(--lamp-ground)); }
    .row.head { flex: 0 0 auto; height: calc(96 * var(--lamp-unit));
      background: color-mix(in srgb, var(--lamp-accent) 18%, var(--lamp-ground));
      border-bottom: calc(4 * var(--lamp-unit)) solid var(--lamp-accent); }
    .cell { box-sizing: border-box; padding: calc(14 * var(--lamp-unit)) calc(20 * var(--lamp-unit)); }
    .cell + .cell { border-left: calc(2 * var(--lamp-unit)) solid color-mix(in srgb, var(--lamp-ink) 10%, var(--lamp-ground)); }
    </style></head><body>
    <div class="slide">
      <div class="title" data-lamp-frame="title" data-lamp-frame-takes="title" data-lamp-frame-anchor="bottom"></div>
      <div class="table" id="table"></div>
    </div>
    <script>
    const rows = Math.max(2, Math.min(5, Number(window.lampSettings.rows ?? 3)));
    const band = Math.max(0, Math.min(0.2, Number(window.lampSettings.band ?? 0.06)));
    const table = document.getElementById("table");
    for (let row = 0; row <= rows; row++) {
      const line = document.createElement("div");
      line.className = row === 0 ? "row head" : "row";
      if (row > 0 && row % 2 === 0) {
        line.style.background = `color-mix(in srgb, var(--lamp-ink) ${Math.round(band * 100)}%, var(--lamp-ground))`;
      }
      for (let column = 1; column <= 3; column++) {
        const cell = document.createElement("div");
        cell.className = "cell";
        cell.dataset.lampFrame = row === 0 ? `head-${column}` : `r${row}-${column}`;
        cell.dataset.lampFrameSize = row === 0 ? "30" : "26";
        cell.dataset.lampFrameAnchor = "middle";
        line.appendChild(cell);
      }
      table.appendChild(line);
    }
    </script></body></html>
    """

    /// A lit ground drawn on a canvas: the theme's ground, a glow of its
    /// accent from the upper left, a vignette, and motes and grain from
    /// `Math.random`;
    /// two frames over it, a heading and a passage with a rule beside it.
    static let litGround = """
    <!doctype html>
    <html><head><meta charset="utf-8">
    <script type="application/lamp-settings+json">
    [{"name": "glow", "kind": "amount", "label": "Glow", "default": 0.22, "min": 0, "max": 0.5},
     {"name": "grain", "kind": "toggle", "label": "Grain", "default": true}]
    </script>
    <style>
    html, body { margin: 0; width: 100%; height: 100%; overflow: hidden; background: var(--lamp-ground); }
    canvas { position: absolute; inset: 0; width: 100%; height: 100%; }
    .frame { position: absolute; box-sizing: border-box; }
    #heading { left: 8%; top: 12%; width: 62%; height: 24%; padding: calc(12 * var(--lamp-unit)); }
    #verse { left: 8%; top: 42%; width: 62%; height: 44%;
      padding: calc(12 * var(--lamp-unit)) calc(12 * var(--lamp-unit)) calc(12 * var(--lamp-unit)) calc(28 * var(--lamp-unit));
      border-left: calc(4 * var(--lamp-unit)) solid var(--lamp-accent); }
    </style></head><body>
    <canvas id="ground"></canvas>
    <div class="frame" id="heading" data-lamp-frame="heading" data-lamp-frame-takes="title" data-lamp-frame-anchor="bottom" data-lamp-frame-size="64"></div>
    <div class="frame" id="verse" data-lamp-frame="verse" data-lamp-frame-size="40"></div>
    <script>
    const canvas = document.getElementById("ground");
    const token = name => getComputedStyle(document.documentElement).getPropertyValue(name).trim();
    const channels = hex => [1, 3, 5].map(at => parseInt(hex.slice(at, at + 2), 16)).join(",");
    window.lamp = {
      ready: document.fonts.ready,
      render(t) {
        const W = canvas.width = innerWidth, H = canvas.height = innerHeight;
        const g = canvas.getContext("2d");
        const accent = channels(token("--lamp-accent"));
        const glow = Math.max(0, Math.min(0.5, Number(window.lampSettings.glow ?? 0.22)));
        g.fillStyle = token("--lamp-ground");
        g.fillRect(0, 0, W, H);
        const light = g.createRadialGradient(W * 0.15, -H * 0.1, 0, W * 0.15, -H * 0.1, W * 0.95);
        light.addColorStop(0, `rgba(${accent},${glow})`);
        light.addColorStop(0.5, `rgba(${accent},${glow * 0.3})`);
        light.addColorStop(1, `rgba(${accent},0)`);
        g.fillStyle = light;
        g.fillRect(0, 0, W, H);
        const vignette = g.createRadialGradient(W / 2, H / 2, H * 0.35, W / 2, H / 2, W * 0.75);
        vignette.addColorStop(0, "rgba(0,0,0,0)");
        vignette.addColorStop(1, "rgba(0,0,0,0.4)");
        g.fillStyle = vignette;
        g.fillRect(0, 0, W, H);
        // Motes of light, scattered by Math.random as a kit's ground may be.
        g.fillStyle = `rgba(${accent},0.5)`;
        for (let mote = 0; mote < 80; mote++) {
          const x = Math.random() * W, y = Math.random() * H, r = (3 + Math.random() * 3) * H / 900;
          g.beginPath();
          g.arc(x, y, r, 0, Math.PI * 2);
          g.fill();
        }
        if (window.lampSettings.grain !== false) {
          const image = g.getImageData(0, 0, W, H), data = image.data;
          for (let i = 0; i < data.length; i += 4) {
            const k = (Math.random() - 0.5) * 6;
            data[i] += k; data[i + 1] += k; data[i + 2] += k;
          }
          g.putImageData(image, 0, 0);
        }
      }
    };
    </script></body></html>
    """

    /// Nothing but the theme's ground.
    static let flatGround = """
    <!doctype html>
    <html><head><meta charset="utf-8"></head>
    <body style="margin: 0; height: 100vh; background: var(--lamp-ground)"></body></html>
    """

    static let all: [(name: String, html: String)] = [("cards", cards), ("table", table), ("lit-ground", litGround)]

    /// Each fixture written as `<name>.html` into `folder`.
    static func write(to folder: URL) throws -> [(name: String, page: URL)] {
        try all.map { fixture in
            let page = folder.appendingPathComponent("\(fixture.name).html")
            try fixture.html.write(to: page, atomically: true, encoding: .utf8)
            return (fixture.name, page)
        }
    }
}
