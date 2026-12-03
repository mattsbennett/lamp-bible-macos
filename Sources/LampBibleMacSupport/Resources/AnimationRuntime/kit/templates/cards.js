/* Lamp's cards template: a heading over columns of cards, each with a head
   and a body, on the golden deck's comparison grid. Frames: head, h0… and
   c0…, one of each a card. Each card is marked data-lamp-surface, card-0
   and on, for a check that its frames stand on it. The cards' bodies are
   sized together, so one long body sets the rest at its size (record
   0142). */
lampKit.template({
  settings: [
    { name: "columns", kind: "count", label: "Cards", min: 2, max: 4, default: 3 },
    { name: "rule", kind: "toggle", label: "Accent rule", default: true },
  ],
  build(settings, page) {
    page.frame("head", [0.06, 0.04, 0.88, 0.155], { size: 30, anchor: "bottom", takes: "title" });
    const count = settings.columns, gap = 0.046;
    const width = (0.854 - (count - 1) * gap) / count;
    for (let index = 0; index < count; index++) {
      const x = 0.073 + index * (width + gap);
      page.place(settings.rule ? "lamp-card lamp-ruled" : "lamp-card", [x - 0.012, 0.234, width + 0.024, 0.69])
        .dataset.lampSurface = "card-" + index;
      page.frame("h" + index, [x, 0.256, width, 0.075], { size: 30, anchor: "middle", takes: "subtitle" });
      page.frame("c" + index, [x, 0.375, width, 0.525], {
        size: 39, anchor: "top", takes: "scripture citation body", sizeWith: "bodies",
      });
    }
  },
});
