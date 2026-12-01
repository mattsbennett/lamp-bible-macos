/* Lamp's number template: a number in the accent, what it counts, and a
   quotation beside a rule, with marks to count by on the other side. The
   light is over the marks, away from the number. Frames: n (96, accent),
   s and q. */
lampKit.template({
  light: [0.92, -0.15],
  settings: [
    { name: "marks", kind: "count", label: "Marks", min: 0, max: 60, default: 24 },
  ],
  build(settings, page) {
    page.frame("n", [0.06, 0.1, 0.5, 0.32], { size: 96, ink: "accent", anchor: "bottom", takes: "title" });
    page.frame("s", [0.06, 0.45, 0.44, 0.2], { size: 36, anchor: "top", takes: "subtitle" });
    page.frame("q", [0.06, 0.68, 0.44, 0.18], { size: 30, anchor: "top", rule: "leading 4", takes: "quotation citation" });
    const columns = 6, across = 0.34 / columns, down = 0.072;
    for (let mark = 0; mark < settings.marks; mark++) {
      const column = mark % columns, row = Math.floor(mark / columns);
      page.place("lamp-rule", [0.6 + column * across, 0.14 + row * down, across * 0.6, down * 0.55]);
    }
  },
});
