/* Lamp's section template: a title set large, a short accent rule, and a
   line under it. Frames: t (the title, 56 at a scale of 2.5) and s. */
lampKit.template({
  settings: [
    { name: "align", kind: "choice", label: "Align", choices: ["center", "leading"], default: "center" },
  ],
  build(settings, page) {
    const centered = settings.align === "center";
    const align = centered ? "center" : "leading";
    page.frame("t", centered ? [0.08, 0.16, 0.84, 0.4] : [0.08, 0.16, 0.72, 0.4],
      { size: 56, scale: 2.5, align, anchor: "bottom", takes: "title" });
    page.place("lamp-rule", centered ? [0.46, 0.5756, 0.08, 0.0044] : [0.08, 0.5756, 0.08, 0.0044]);
    page.frame("s", centered ? [0.12, 0.6, 0.76, 0.14] : [0.08, 0.6, 0.62, 0.14],
      { size: 34, align, anchor: "top", takes: "subtitle" });
  },
});
