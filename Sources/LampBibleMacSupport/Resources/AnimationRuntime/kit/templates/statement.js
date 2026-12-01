/* Lamp's statement template: one sentence, large, beside a rule Lamp draws.
   Frame: t (40 at a scale of 2, a leading rule of 8 where rule is on). */
lampKit.template({
  settings: [
    { name: "rule", kind: "toggle", label: "Rule", default: true },
  ],
  build(settings, page) {
    page.frame("t", [0.08, 0.12, 0.76, 0.76],
      { size: 40, scale: 2, anchor: "middle", rule: settings.rule ? "leading 8" : null, takes: "title" });
  },
});
