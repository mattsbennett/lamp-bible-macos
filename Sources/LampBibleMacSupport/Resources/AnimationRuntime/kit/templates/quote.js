/* Lamp's quotation template: a quotation and its source, with a large
   quotation mark in the accent where mark is on. Frame: q (52). */
lampKit.template({
  settings: [
    { name: "mark", kind: "toggle", label: "Quotation mark", default: true },
  ],
  build(settings, page) {
    if (settings.mark) page.place("lamp-quote-mark", [0.04, 0.08, 0.07, 0.24]);
    page.frame("q", [0.12, 0.16, 0.78, 0.68], { size: 52, anchor: "middle", takes: "quotation citation" });
  },
});
