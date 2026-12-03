/* Lamp's table template: a heading over a table whose head row stands on a
   band, its rows banded where band is on. Each cell is a frame, and the
   surface its words stand on, marked data-lamp-surface by its name. Frames:
   head, h0… and r0c0…. The head row's frames are sized together, and so are
   the cells', so one long cell sets its row at its size (record 0142). */
lampKit.template({
  settings: [
    { name: "columns", kind: "count", label: "Columns", min: 2, max: 4, default: 3 },
    { name: "rows", kind: "count", label: "Rows", min: 2, max: 5, default: 4 },
    { name: "band", kind: "toggle", label: "Banded rows", default: true },
  ],
  build(settings, page) {
    page.frame("head", [0.06, 0.04, 0.88, 0.155], { size: 30, anchor: "bottom", takes: "title" });
    const columns = settings.columns, rows = settings.rows;
    const left = 0.074, width = 0.852 / columns, top = 0.256, headHeight = 0.08;
    const rowHeight = (0.89 - top - headHeight) / rows;
    for (let column = 0; column < columns; column++) {
      const x = left + column * width;
      page.frame("h" + column, [x, top, width, headHeight],
        { class: "lamp-cell lamp-head", size: 32, align: column === 0 ? "leading" : "center", anchor: "middle", takes: "subtitle",
          sizeWith: "heads" })
        .dataset.lampSurface = "h" + column;
      for (let row = 0; row < rows; row++) {
        const banded = settings.band && row % 2 === 1;
        page.frame(`r${row}c${column}`, [x, top + headHeight + row * rowHeight, width, rowHeight],
          { class: banded ? "lamp-cell lamp-alt" : "lamp-cell", size: 44, align: column === 0 ? "leading" : "center",
            anchor: "middle", takes: "body", sizeWith: "cells" }).dataset.lampSurface = `r${row}c${column}`;
      }
    }
  },
});
