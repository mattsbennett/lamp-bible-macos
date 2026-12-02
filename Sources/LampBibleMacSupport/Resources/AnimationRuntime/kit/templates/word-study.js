/* Lamp's word study template: a word in its own language, set large, its
   transliteration, its gloss, and a passage that uses it, over a picture
   toned to the theme where one is given. Frames: w (64 at a scale of 2.5),
   t, g, and p where passage is on. */
lampKit.template({
  settings: [
    { name: "picture", kind: "picture", label: "Picture" },
    { name: "passage", kind: "toggle", label: "Passage", default: true },
  ],
  async build(settings, page) {
    if (settings.picture) {
      // A name in Assets, as a path: each part encoded, so a name with a #
      // or a space loads. A data or blob address is used as it is.
      const picture = /^(data|blob):/.test(settings.picture) ? settings.picture
        : settings.picture.split("/").map(encodeURIComponent).join("/");
      await page.tone(picture, { into: page.canvas, alpha: 0.35, mask: [0.5, 0.5, 0.42] });
    }
    if (settings.passage) {
      page.frame("w", [0.1, 0.08, 0.8, 0.34], { size: 64, scale: 2.5, align: "center", anchor: "bottom", takes: "title" });
      page.frame("t", [0.1, 0.44, 0.8, 0.08], { size: 36, align: "center", anchor: "top", takes: "subtitle" });
      page.frame("g", [0.09, 0.53, 0.82, 0.18], { size: 34, align: "center", anchor: "top", takes: "body citation" });
      page.frame("p", [0.11, 0.74, 0.78, 0.2], { size: 30, align: "center", anchor: "top", takes: "scripture citation" });
    } else {
      page.frame("w", [0.1, 0.14, 0.8, 0.36], { size: 64, scale: 2.5, align: "center", anchor: "bottom", takes: "title" });
      page.frame("t", [0.1, 0.52, 0.8, 0.08], { size: 38, align: "center", anchor: "top", takes: "subtitle" });
      page.frame("g", [0.09, 0.61, 0.82, 0.24], { size: 36, align: "center", anchor: "top", takes: "body citation" });
    }
  },
});
