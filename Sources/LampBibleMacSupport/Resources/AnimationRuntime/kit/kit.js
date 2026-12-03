/* Lamp's design kit script (the slide design layer plan's item 7), served at
   /lamp/kit/kit.js: a classic script that sets window.lampKit. It names no
   colour: every colour is read from the theme's tokens on :root, or mixed
   from them by kit.css. What it draws on a canvas is drawn at the slide's
   own pixels, one canvas pixel to one of the slide's, and any grain comes
   from the kit's own seeded sequence, never Math.random, so a design draws
   the same picture however often it is drawn. */
(() => {
  "use strict";

  const W = () => innerWidth;
  const H = () => innerHeight;

  // A colour read from a token, by the browser: a probe element takes the
  // token as a relative colour, and a canvas pen gives it back in a form a
  // canvas reads. Nothing here writes a colour of its own.
  let probe = null;
  const pen = document.createElement("canvas").getContext("2d");
  function color(name, alpha = 1) {
    if (!probe) {
      probe = document.createElement("span");
      probe.hidden = true;
      document.documentElement.appendChild(probe);
    }
    // A token's name after --lamp-: ground, ink, accent, surface, hairline,
    // quiet, shade, or highlight-<name>.
    const token = String(name);
    if (!/^[A-Za-z0-9][A-Za-z0-9_-]{0,60}$/.test(token)) throw new Error("lampKit.color: no token named " + token);
    const a = Number.isFinite(Number(alpha)) ? Math.max(0, Math.min(1, Number(alpha))) : 1;
    probe.style.color = "";
    probe.style.color = `oklch(from var(--lamp-${token}) l c h / calc(alpha * ${a}))`;
    const resolved = getComputedStyle(probe).color;
    pen.fillStyle = resolved;
    return pen.fillStyle;
  }

  // The colour's channels, 0 to 255, and its alpha, 0 to 1, as a canvas
  // draws it.
  const swatch = document.createElement("canvas");
  swatch.width = swatch.height = 1;
  const swatchPen = swatch.getContext("2d", { willReadFrequently: true });
  function channels(name, alpha = 1) {
    swatchPen.clearRect(0, 0, 1, 1);
    swatchPen.fillStyle = color(name, alpha);
    swatchPen.fillRect(0, 0, 1, 1);
    const d = swatchPen.getImageData(0, 0, 1, 1).data;
    return [d[0], d[1], d[2], d[3] / 255];
  }

  // The kit's own sequence, seeded: the same numbers every drawing, however
  // many the page itself has asked of Math.random.
  function sequence(seed) {
    let s = seed | 0;
    return () => {
      s = (s + 0x6D2B79F5) | 0;
      let t = Math.imul(s ^ (s >>> 15), 1 | s);
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
  }

  const clamp01 = value => Math.max(0, Math.min(1, value));
  const number = (value, fallback) => (Number.isFinite(Number(value)) ? Number(value) : fallback);

  // The slide's own element: .lamp-slide where the page has one.
  const slide = () => document.querySelector(".lamp-slide") || document.body;

  // A canvas over the whole slide, at its pixels, under the page's
  // structure: first in the slide, or with above, just over the kit's
  // canvases already there, such as the lit ground, so a picture toned
  // onto a canvas of its own shows over the ground.
  function canvasOver(given, { above = false } = {}) {
    const canvas = given || document.createElement("canvas");
    canvas.width = W();
    canvas.height = H();
    if (!given) {
      canvas.className = "lamp-canvas";
      canvas.style.cssText = "position: absolute; inset: 0; width: 100%; height: 100%; display: block;";
      const host = slide();
      const below = above ? Array.from(host.children).filter(child => child.classList.contains("lamp-canvas")).pop() : null;
      host.insertBefore(canvas, below ? below.nextSibling : host.firstChild);
    }
    return canvas;
  }

  /* The lit ground: the ground token, lit by a glow of the accent from a
     light above the slide, edged by a vignette in shade, with grain.
     Options, each 0 to 1 unless said: glow (1), light [x, y] as fractions
     of the slide ([0.12, -0.15]), vignette (0.45), grain (1), seed, canvas.
     The glow, the vignette and the grain are summed in each pixel before it
     is stored, so the grain dithers the gradients rather than lying on
     banded ones. The grain moves a pixel only away from the ink, up to
     7/255: lighter where the pixel without grain is at least as light as
     the ink, darker where it is darker, each by luminance. No grained pixel
     is nearer the ink than the ground without grain, so grain never makes
     the words harder to read. Returns the canvas. */
  function ground(options = {}) {
    const canvas = canvasOver(options.canvas);
    const width = canvas.width, height = canvas.height;
    const glow = clamp01(number(options.glow, 1));
    const light = Array.isArray(options.light) ? options.light : [0.12, -0.15];
    const lx = number(light[0], 0.12) * width, ly = number(light[1], -0.15) * height;
    const vignette = clamp01(number(options.vignette, 0.45));
    const grain = clamp01(number(options.grain, 1));
    const random = sequence(number(options.seed, 0x6c616d70));
    const [gr, gg, gb] = channels("ground");
    const [ar, ag, ab] = channels("accent");
    const [sr, sg, sb] = channels("shade");
    // Which way is away from the ink, pixel by pixel: from the ink's
    // luminance and the pixel's without grain. Shade's own rule chooses by
    // the ink's lightness alone, which on white took grain toward a mid
    // grey ink (Codex, round 3 on the Mac's item 8).
    const linear = new Float64Array(256);
    for (let i = 0; i < 256; i++) {
      const c = i / 255;
      linear[i] = c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    }
    const byte = (v) => Math.max(0, Math.min(255, Math.round(v)));
    const luminance = (r, g, b) => 0.2126 * linear[byte(r)] + 0.7152 * linear[byte(g)] + 0.0722 * linear[byte(b)];
    const [ir, ig, ib] = channels("ink");
    const ink = luminance(ir, ig, ib);
    const context = canvas.getContext("2d");
    const image = context.createImageData(width, height);
    const data = image.data;
    const reach = width * 0.95;
    const cx = width / 2, cy = height / 2, inner = height * 0.35, outer = width * 0.75;
    for (let y = 0; y < height; y++) {
      for (let x = 0; x < width; x++) {
        let r = gr, g = gg, b = gb;
        if (glow > 0) {
          // The golden deck's light: 20% of the accent at its centre, 6%
          // at 0.45 of its reach, none at its edge.
          const dx = x + 0.5 - lx, dy = y + 0.5 - ly;
          const t = Math.sqrt(dx * dx + dy * dy) / reach;
          const lit = glow * (t < 0.45 ? 0.2 + (0.06 - 0.2) * (t / 0.45) : t < 1 ? 0.06 * (1 - (t - 0.45) / 0.55) : 0);
          r += (ar - r) * lit; g += (ag - g) * lit; b += (ab - b) * lit;
        }
        if (vignette > 0) {
          const dx = x + 0.5 - cx, dy = y + 0.5 - cy;
          const d = Math.sqrt(dx * dx + dy * dy);
          const edge = vignette * clamp01((d - inner) / (outer - inner));
          r += (sr - r) * edge; g += (sg - g) * edge; b += (sb - b) * edge;
        }
        const k = grain > 0 ? (luminance(r, g, b) >= ink ? 1 : -1) * random() * 7 * grain : 0;
        const at = (y * width + x) * 4;
        data[at] = r + k; data[at + 1] = g + k; data[at + 2] = b + k; data[at + 3] = 255;
      }
    }
    context.putImageData(image, 0, 0);
    return canvas;
  }

  // A picture to draw: an address loaded, an image element waited for
  // until it is decoded, since one whose src was just set has no size yet,
  // and anything else, such as a canvas, as it is.
  async function load(source) {
    if (source instanceof HTMLImageElement) {
      // A lazy image out of view, or out of the document, may never start
      // loading, and its decode would wait for ever: made eager, it loads.
      if (!source.complete && source.loading === "lazy") source.loading = "eager";
      try {
        await source.decode();
      } catch {
        throw new Error("lampKit.tone could not load " + (source.currentSrc || source.src));
      }
      return source;
    }
    if (typeof source !== "string") return source;
    return new Promise((done, failed) => {
      const image = new Image();
      image.onload = () => done(image);
      image.onerror = () => failed(new Error("lampKit.tone could not load " + source));
      image.src = source;
    });
  }

  /* A picture toned to the theme: an address, an image element (waited for
     until decoded), or a canvas or other source ready to draw. Options:
     mode, "duotone" (each pixel's
     luminance mapped from the ground to the ink, or to the accent with
     to: "accent"), or "wash" (the picture mixed toward the ground by
     amount, 0 to 1, 0.5 unless given); fit as cover, at fx and fy (0 to 1,
     0.5 unless given) and scale (1); alpha (1); into, a canvas to draw it
     on at that alpha, such as the ground's, for a ghost of the picture; and
     mask [x, y, radius] as fractions, a radial fade of the picture itself
     around a place, so what it is drawn over shows through there. A canvas
     given as into is drawn on as it is, never resized, so what it holds,
     such as the lit ground, stays under the picture; into: true draws on a
     new canvas over the kit's canvases and under the page's structure.
     Without into, the toned layer itself is returned, at that alpha.
     Resolves to the canvas drawn on. */
  async function tone(picture, options = {}) {
    const image = await load(picture);
    const width = W(), height = H();
    const work = document.createElement("canvas");
    work.width = width;
    work.height = height;
    const pen = work.getContext("2d", { willReadFrequently: true });
    const across = image.naturalWidth || image.videoWidth || image.width;
    const down = image.naturalHeight || image.videoHeight || image.height;
    if (across > 0 && down > 0) {
      const s = Math.max(width / across, height / down) * number(options.scale, 1);
      const iw = across * s, ih = down * s;
      pen.drawImage(image, (width - iw) * clamp01(number(options.fx, 0.5)), (height - ih) * clamp01(number(options.fy, 0.5)), iw, ih);
    }
    const pixels = pen.getImageData(0, 0, width, height);
    const d = pixels.data;
    const [gr, gg, gb] = channels("ground");
    if (options.mode === "wash") {
      const amount = clamp01(number(options.amount, 0.5));
      for (let i = 0; i < d.length; i += 4) {
        d[i] += (gr - d[i]) * amount; d[i + 1] += (gg - d[i + 1]) * amount; d[i + 2] += (gb - d[i + 2]) * amount;
      }
    } else {
      const [tr, tg, tb] = channels(options.to === "accent" ? "accent" : "ink");
      for (let i = 0; i < d.length; i += 4) {
        const l = (0.3 * d[i] + 0.59 * d[i + 1] + 0.11 * d[i + 2]) / 255;
        d[i] = gr + (tr - gr) * l; d[i + 1] = gg + (tg - gg) * l; d[i + 2] = gb + (tb - gb) * l;
      }
    }
    pen.putImageData(pixels, 0, 0);
    // The fade is the picture's own: it takes the picture out around the
    // place, on this layer alone, so whatever the picture is drawn over
    // shows through there, as it does wherever the picture is clear.
    if (Array.isArray(options.mask)) {
      const [mx, my, mr] = options.mask.map(Number);
      const fade = pen.createRadialGradient(mx * width, my * height, 0, mx * width, my * height, mr * width);
      fade.addColorStop(0, color("ground", 0.92));
      fade.addColorStop(0.6, color("ground", 0.55));
      fade.addColorStop(1, color("ground", 0));
      pen.save();
      pen.globalCompositeOperation = "destination-out";
      pen.fillStyle = fade;
      pen.fillRect(0, 0, width, height);
      pen.restore();
    }
    // Resizing a canvas clears it, so a canvas given is drawn on as it is.
    const target = options.into === true ? canvasOver(null, { above: true }) : options.into || work;
    if (target !== work) {
      // One layer, drawn once: where the picture is clear, or faded out,
      // the canvas keeps what it had.
      const context = target.getContext("2d");
      context.save();
      context.globalAlpha = clamp01(number(options.alpha, 1));
      context.drawImage(work, 0, 0);
      context.restore();
    } else if (clamp01(number(options.alpha, 1)) < 1) {
      // The layer returned as it is takes the alpha itself, for the page
      // to draw where it likes.
      pen.save();
      pen.globalCompositeOperation = "destination-in";
      pen.fillStyle = color("ground", clamp01(number(options.alpha, 1)));
      pen.fillRect(0, 0, width, height);
      pen.restore();
    }
    return target;
  }

  /* A frame of Lamp's words at rect, [x, y, width, height] as fractions of
     the slide, the rect a canvas page drew its surface at: the element's
     border box is that rect, and its content box is inset by padding, in
     design units (its classes' own, or none, unless given). Options also give the frame's align,
     anchor, size, scale, ink, rule and takes, as data-lamp-frame-*, its
     sizeWith, as data-lamp-frame-size-with, the name of the frames it is
     sized with (record 0142), and class, the kit's classes it is drawn
     with. Returns the element. */
  function frame(name, rect, options = {}) {
    const [x, y, w, h] = rect.map(Number);
    const element = place(options.class || "", [x, y, w, h]);
    element.dataset.lampFrame = name;
    for (const key of ["align", "anchor", "size", "scale", "ink", "rule", "takes"]) {
      if (options[key] !== undefined && options[key] !== null) {
        element.setAttribute("data-lamp-frame-" + key, String(options[key]));
      }
    }
    // A name only, so `on && "cells"` turned off sizes the frame alone
    // rather than with every frame named "false".
    if (typeof options.sizeWith === "string" && options.sizeWith !== "") {
      element.setAttribute("data-lamp-frame-size-with", options.sizeWith);
    }
    // Its classes' own padding stands unless padding is given.
    if (options.padding !== undefined && options.padding !== null) {
      element.style.padding = `calc(${number(options.padding, 0)} * var(--lamp-unit))`;
    }
    return element;
  }

  // An element of the kit's classes at rect, as fractions of the slide.
  function place(classes, rect) {
    const [x, y, w, h] = rect.map(Number);
    const element = document.createElement("div");
    if (classes) element.className = classes;
    element.style.cssText = [
      "position: absolute", "box-sizing: border-box", "margin: 0",
      `left: ${x * W()}px`, `top: ${y * H()}px`, `width: ${w * W()}px`, `height: ${h * H()}px`,
    ].join("; ");
    slide().appendChild(element);
    return element;
  }

  /* Every template's own settings are followed by these: the ground lit or
     flat, and how much glow and grain. */
  const common = [
    { name: "ground", kind: "choice", label: "Ground", choices: ["lit", "flat"], default: "lit" },
    { name: "glow", kind: "amount", label: "Glow", min: 0, max: 1, step: 0.05, default: 1 },
    { name: "grain", kind: "amount", label: "Grain", min: 0, max: 1, step: 0.05, default: 1 },
  ];

  const numeric = value => (typeof value === "number" || (typeof value === "string" && value.trim() !== ""))
    && Number.isFinite(Number(value));

  // What the page was given, read against the schema: each setting its
  // default where it was not given or can't be used, a count a whole number
  // within its range, an amount within its range, a choice one offered.
  function settled(schema, given) {
    const settings = {};
    for (const entry of schema) {
      const has = given && Object.prototype.hasOwnProperty.call(given, entry.name);
      let value = has ? given[entry.name] : entry.default;
      switch (entry.kind) {
        case "toggle":
          value = typeof value === "boolean" ? value : entry.default;
          break;
        // A number, or a numeral; true, false, null and "" are none, which
        // Number would make 1 or 0.
        case "count":
          value = numeric(value) ? Math.round(Math.max(entry.min, Math.min(entry.max, Number(value)))) : entry.default;
          break;
        case "amount":
          value = numeric(value) ? Math.max(entry.min, Math.min(entry.max, Number(value))) : entry.default;
          break;
        case "choice":
          value = entry.choices.includes(value) ? value : entry.default;
          break;
        case "picture":
          value = typeof value === "string" && value ? value : (entry.default || null);
          break;
      }
      settings[entry.name] = value;
    }
    return settings;
  }

  /* A template: definition.settings, its own schema entries, and
     definition.build(settings, page), which lays out its structure and
     frames with page.place and page.frame, and may tone a picture into
     page.canvas. The template's schema is written into the page for Lamp
     to read, the settings Lamp gave are read against it, the ground is
     drawn, lit or flat, and window.lamp.ready settles once build has. */
  function template(definition) {
    const schema = [...(definition.settings || []), ...common];
    const tag = document.createElement("script");
    tag.type = "application/lamp-settings+json";
    tag.textContent = JSON.stringify(schema);
    document.head.appendChild(tag);
    const settings = settled(schema, window.lampSettings || {});
    if (!document.querySelector(".lamp-slide")) {
      const host = document.createElement("div");
      host.className = "lamp-slide";
      document.body.appendChild(host);
    }
    const ready = (async () => {
      const lit = settings.ground === "lit";
      const canvas = ground({
        glow: lit ? settings.glow : 0, vignette: lit ? 0.45 : 0, grain: settings.grain,
        light: definition.light,
      });
      await definition.build(settings, { canvas, frame, place, tone, color });
    })();
    window.lamp = { ready };
    return ready;
  }

  window.lampKit = Object.freeze({ color, ground, tone, frame, template });
})();
