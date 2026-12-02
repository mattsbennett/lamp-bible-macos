/* Lamp's steps template: a heading over numbered steps, across in columns
   on the golden deck's grid, or down in rows. Frames: head, n0… (72 in
   the accent across, 60 down) and i0…. Across, each step's column under its
   hairline is marked data-lamp-surface, step-0 and on. The light is well
   below the slide's foot, out of the numbers' reach: they are in the
   accent, and the number template's light is away from its number for
   the same reason. */
lampKit.template({
  light: [0.5, 1.6],
  settings: [
    { name: "steps", kind: "count", label: "Steps", min: 2, max: 5, default: 3 },
    { name: "across", kind: "toggle", label: "Across", default: true },
  ],
  build(settings, page) {
    page.frame("head", [0.06, 0.04, 0.88, 0.155], { size: 30, anchor: "bottom", takes: "title" });
    const count = settings.steps;
    if (settings.across) {
      const gap = 0.055, width = (0.86 - (count - 1) * gap) / count;
      const lines = page.place("lamp-steps", [0.07, 0.43, 0.86, 0.47]);
      lines.style.setProperty("--lamp-columns", String(count));
      lines.style.setProperty("--lamp-gap", `${gap * innerWidth}px`);
      for (let index = 0; index < count; index++) {
        const column = document.createElement("div");
        column.dataset.lampSurface = "step-" + index;
        lines.appendChild(column);
        const x = 0.07 + index * (width + gap);
        page.frame("n" + index, [x, 0.26, width, 0.15], { size: 72, ink: "accent", anchor: "bottom", takes: "subtitle" });
        page.frame("i" + index, [x, 0.47, width, 0.43], { size: 32, anchor: "top", takes: "body" });
      }
    } else {
      const height = 0.68 / count;
      for (let index = 0; index < count; index++) {
        const y = 0.25 + index * height;
        if (index > 0) page.place("lamp-rule", [0.16, y - 0.0009, 0.77, 0.0018]);
        page.frame("n" + index, [0.07, y, 0.07, height], { size: 60, ink: "accent", anchor: "middle", takes: "subtitle" });
        page.frame("i" + index, [0.16, y, 0.77, height], { size: 34, anchor: "middle", takes: "body" });
      }
    }
  },
});
