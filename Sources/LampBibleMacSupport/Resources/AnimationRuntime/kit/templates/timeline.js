/* Lamp's timeline template: a heading over events along a line, each a
   date and what happened, in a row or, where zigzag is on, above and below
   the line by turns. Frames: head, y0… and l0…. Each event's dot is marked
   data-lamp-surface, dot-0 and on, for a check that its frames lie over it. */
lampKit.template({
  settings: [
    { name: "events", kind: "count", label: "Events", min: 3, max: 8, default: 4 },
    { name: "zigzag", kind: "toggle", label: "Zigzag", default: false },
  ],
  build(settings, page) {
    page.frame("head", [0.06, 0.04, 0.88, 0.155], { size: 30, anchor: "bottom", takes: "title" });
    const count = settings.events;
    const zigzag = settings.zigzag;
    const width = zigzag ? 0.2 : (0.9 - (count - 1) * 0.02) / count;
    const step = zigzag ? (0.94 - width) / (count - 1) : width + 0.02;
    const left = zigzag ? 0.03 : 0.05;
    const lineY = zigzag ? 0.545 : 0.475;
    const line = page.place("lamp-timeline", [left, lineY - 0.02, zigzag ? 0.94 : 0.9, 0.04]);
    const across = zigzag ? 0.94 : 0.9;
    for (let index = 0; index < count; index++) {
      const x = left + index * step;
      const dot = document.createElement("div");
      dot.className = "lamp-dot";
      dot.dataset.lampSurface = "dot-" + index;
      dot.style.left = `${((x + width / 2 - left) / across) * 100}%`;
      dot.style.top = "50%";
      line.appendChild(dot);
      const above = !zigzag || index % 2 === 0;
      if (zigzag && above) {
        page.frame("y" + index, [x, 0.3733, width, 0.0911], { size: 40, align: "center", anchor: "bottom", takes: "subtitle" });
        page.frame("l" + index, [x, 0.21, width, 0.16], { size: 28, align: "center", anchor: "bottom", takes: "body" });
      } else if (zigzag) {
        page.frame("y" + index, [x, 0.625, width, 0.09], { size: 40, align: "center", anchor: "top", takes: "subtitle" });
        page.frame("l" + index, [x, 0.72, width, 0.18], { size: 28, align: "center", anchor: "top", takes: "body" });
      } else {
        page.frame("y" + index, [x, 0.34, width, 0.1], { size: 42, align: "center", anchor: "bottom", takes: "subtitle" });
        page.frame("l" + index, [x, 0.51, width, 0.2], { size: 32, align: "center", anchor: "top", takes: "body" });
      }
    }
  },
});
