// Served by the local benchmark runner. No requests or persistent page state.
(() => {
  "use strict";

  const width = 900, height = 432;
  const sections = ["Travel", "Music", "Books", "Outdoors", "Film", "Sport", "Design", "Food"];

  function makeCatalog() {
    let seed = 927;
    const random = () => (seed = (Math.imul(1664525, seed) + 1013904223) >>> 0);
    return Array.from({ length: 24000 }, (_, id) => {
      const group = sections[random() >>> 29];
      return {
        id, group,
        name: group + " collection " + (id + 1),
        cents: 100 + random() % 25000,
        rating: 10 + random() % 41,
        stock: random() % 64
      };
    });
  }

  function browse(catalog) {
    let checksum = 0;
    for (let page = 0; page < 6; page++) {
      const matches = catalog.filter(row =>
        row.stock > page && row.rating >= 23 + page && row.cents < 20500 - 375 * page);
      matches.sort((a, b) => b.rating - a.rating || a.cents - b.cents || a.id - b.id);
      const groups = new Map();
      for (const row of matches) {
        if (!groups.has(row.group)) groups.set(row.group, []);
        groups.get(row.group).push(row);
      }
      for (const group of groups.values()) {
        for (const item of group.slice(page * 12, page * 12 + 12)) checksum += item.cents;
      }
    }
    return checksum;
  }

  function roundTrip(payload) {
    let total = 0;
    for (let i = 0; i < 3; i++) {
      const rows = JSON.parse(payload);
      rows[i].stock++;
      total += JSON.stringify(rows).length;
    }
    return total;
  }

  function renderRows(list, rows) {
    // Rebuild a short product table and change two fields and the column layout
    // twice. Each geometry read forces style and layout before proceeding.
    list.replaceChildren();
    list.style.setProperty("--amount", "94px");
    const fragment = document.createDocumentFragment();
    const elements = [];
    for (const data of rows) {
      const line = document.createElement("div");
      line.className = "line";
      for (const value of [data.name, data.group, data.stock + " in stock", "$" + (data.cents / 100).toFixed(2)]) {
        const cell = document.createElement("span");
        cell.textContent = value;
        line.append(cell);
      }
      fragment.append(line);
      elements.push(line);
    }
    list.append(fragment);
    let result = list.scrollHeight;
    for (const percent of [95, 85]) {
      list.style.setProperty("--amount", percent + 10 + "px");
      elements.forEach((line, index) => {
        const row = rows[index];
        line.children[2].textContent = (row.stock + percent % 4) + " in stock";
        line.lastChild.textContent = "$" + (row.cents * percent / 10000).toFixed(2);
      });
      result += elements[elements.length - 1].lastChild.getBoundingClientRect().width;
    }
    return result;
  }

  function chart(canvas, catalog) {
    // One read per fresh 1x canvas to avoid adaptive readback heuristics.
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#eef2f6";
    ctx.fillRect(0, 0, width, height);
    ctx.font = "11px system-ui";
    for (let i = 0; i < 48; i++) {
      const x = (i % 8) * 112 + 6, y = Math.floor(i / 8) * 72 + 3;
      ctx.fillStyle = "#fff";
      ctx.beginPath();
      ctx.roundRect(x, y, 108, 66, 7);
      ctx.fill();
      ctx.fillStyle = "#293244";
      ctx.fillText(sections[i % 8], x + 6, y + 14);
      ctx.strokeStyle = i % 3 ? "#027e78" : "#465fc1";
      ctx.beginPath();
      for (let j = 0; j < 96; j++) {
        ctx.lineTo(x + 6 + j, y + 58 - catalog[i * 96 + j].stock / 2);
      }
      ctx.stroke();
    }
    const pixels = ctx.getImageData(0, 0, width, height).data;
    return pixels[0] + pixels[pixels.length - 1];
  }

  window.benchWorkloads = async function () {
    const stage = document.getElementById("stage");
    if (!stage) throw new Error("Missing benchmark stage");
    const host = document.createElement("div");
    host.style.cssText = "all:initial;display:block;width:900px;height:432px;contain:strict";
    const root = host.attachShadow({ mode: "open" });
    root.innerHTML = `
      <style>
        .list { width:900px; height:432px; overflow:auto; background:white; color:#243046;
                font:14px system-ui; scroll-behavior:auto; overscroll-behavior:contain }
        .line { display:grid; grid-template-columns:1fr 150px 125px var(--amount);
                align-items:center; padding:0 18px; height:43px; border-bottom:1px solid #e8ecf1 }
        .line:nth-child(even) { background:#f7f9fc }
        .line span:nth-child(2) { color:#53617b }
        .line span:nth-child(3) { font-size:12px; color:#00766c }
        .line span:last-child { text-align:right; font-variant-numeric:tabular-nums }
      </style>
      <div class="list"></div>`;
    const list = root.querySelector(".list");
    let hidden = document.hidden;
    const checkVisibility = () => { hidden ||= document.hidden; };
    document.addEventListener("visibilitychange", checkVisibility);
    stage.append(host);
    try {
      const frame = () => new Promise((resolve, reject) => {
        const id = requestAnimationFrame(() => {
          const now = performance.now();
          clearTimeout(timer);
          if (hidden || document.hidden) reject(new Error("Benchmark tab was hidden"));
          else resolve(now);
        });
        const timer = setTimeout(() => {
          cancelAnimationFrame(id);
          reject(new Error("Benchmark frame stalled"));
        }, 2000);
      });

      const catalog = makeCatalog();
      const payload = JSON.stringify(catalog.slice(0, 8000));
      const rows = catalog.slice(0, 320);
      const measure = async (task, setup = () => {}) => {
        const samples = [];
        for (let i = 0; i < 7; i++) {
          await frame();
          const input = setup();
          const start = performance.now();
          const result = task(input);
          const elapsed = performance.now() - start;
          if (!Number.isFinite(result) || result <= 0) throw new Error("Invalid workload output");
          if (i >= 2) samples.push(elapsed);
        }
        return samples.sort((a, b) => a - b)[2];
      };

      renderRows(list, rows);
      const js_ms = await measure(() => browse(catalog));
      const json_ms = await measure(() => roundTrip(payload));
      const dom_ms = await measure(() => renderRows(list, rows));
      const canvas_ms = await measure(c => chart(c, catalog), () => {
        const canvas = document.createElement("canvas");
        canvas.width = width;
        canvas.height = height;
        return canvas;
      });

      // Keep scrolling costs separate from DOM construction. Measure wall time
      // between consecutive JS callbacks, not the display's scan-out rate.
      for (let i = 1; i <= 6; i++) {
        await frame();
        list.scrollTop = i * 64;
      }
      let previous = await frame();
      const intervals = [];
      for (let i = 1; i <= 60; i++) {
        list.scrollTop = (i + 6) * 64;
        const current = await frame();
        intervals.push(current - previous);
        previous = current;
      }
      if (list.scrollTop !== 66 * 64) throw new Error("Scrolling did not complete");
      intervals.sort((a, b) => a - b);
      return {
        js_ms, json_ms, dom_ms, canvas_ms,
        scroll_p95_ms: intervals[Math.ceil(0.95 * intervals.length) - 1],
        scroll_frames: intervals.length,
        scroll_slow_pct: 100 * intervals.filter(ms => ms > 25).length / intervals.length
      };
    } finally {
      document.removeEventListener("visibilitychange", checkVisibility);
      host.remove();
    }
  };
})();
