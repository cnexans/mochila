// Mochila landing: ink sheet, scroll reveals, copy button. No dependencies.
const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches;

/* ---------- Ink: pressure-like, tapered strokes ---------- */
type P = { x: number; y: number; w: number };
type Stroke = { pts: P[]; color: string; hi: boolean; path?: Path2D };

function outline(pts: P[]): Path2D {
  const path = new Path2D();
  const n = pts.length;
  if (n === 0) return path;
  if (n < 3) {
    const p = pts[n - 1];
    path.arc(p.x, p.y, Math.max(0.8, p.w / 2), 0, Math.PI * 2);
    return path;
  }
  // total length for taper
  const dist: number[] = [0];
  for (let i = 1; i < n; i++) dist[i] = dist[i - 1] + Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y);
  const L = dist[n - 1];
  const tIn = Math.min(12, L * 0.2), tOut = Math.min(30, L * 0.36);
  const left: [number, number][] = [];
  const right: [number, number][] = [];
  for (let i = 0; i < n; i++) {
    const a = pts[Math.max(0, i - 1)], b = pts[Math.min(n - 1, i + 1)];
    let dx = b.x - a.x, dy = b.y - a.y;
    const len = Math.hypot(dx, dy) || 1;
    dx /= len; dy /= len;
    let k = 1;
    if (dist[i] < tIn) { const u = dist[i] / tIn; k = 0.12 + 0.88 * (1 - (1 - u) * (1 - u)) + 0.3 * Math.sin(u * Math.PI); } // nib lands: tiny pool
    const tail = L - dist[i];
    if (tail < tOut) { const u = tail / tOut; k *= 0.03 + 0.97 * (1 - (1 - u) * (1 - u)); } // easeOutQuad lift-off
    const r = (pts[i].w / 2) * k;
    left.push([pts[i].x - dy * r, pts[i].y + dx * r]);
    right.push([pts[i].x + dy * r, pts[i].y - dx * r]);
  }
  const ring = left.concat(right.reverse());
  path.moveTo((ring[0][0] + ring[1][0]) / 2, (ring[0][1] + ring[1][1]) / 2);
  for (let i = 1; i < ring.length; i++) {
    const c = ring[i], nx = ring[(i + 1) % ring.length];
    path.quadraticCurveTo(c[0], c[1], (c[0] + nx[0]) / 2, (c[1] + nx[1]) / 2);
  }
  path.closePath();
  return path;
}

// Nudge the hero subtext so its baselines land on the sheet's ruled lines.
function snapToRules() {
  const sheet = document.querySelector<HTMLElement>("[data-sheet]");
  const sub = document.querySelector<HTMLElement>(".hero__sub");
  if (!sheet || !sub) return;
  sub.style.paddingTop = "0px";
  const rule = parseFloat(getComputedStyle(sub).lineHeight);
  const fs = parseFloat(getComputedStyle(sub).fontSize);
  if (!rule) return;
  const top = sub.getBoundingClientRect().top - sheet.getBoundingClientRect().top;
  const baseline = top + rule / 2 + fs * 0.33;
  sub.style.paddingTop = (((-baseline % rule) + rule) % rule) + "px";
}

function initInk() {
  const canvas = document.querySelector<HTMLCanvasElement>("[data-ink]");
  if (!canvas) return;
  const ctx = canvas.getContext("2d")!;
  const sheet = canvas.closest<HTMLElement>("[data-sheet]");
  const strokes: Stroke[] = [];
  let current: Stroke | null = null;
  let color = "#1b1a17";
  let hi = false;
  let dirty = true;
  let queued = false;
  const kick = () => { if (!queued) { queued = true; requestAnimationFrame(draw); } };
  let last = { x: 0, y: 0, t: 0, w: 4 };
  let dpr = 1;

  const size = () => {
    const r = canvas.getBoundingClientRect();
    dpr = Math.min(2, devicePixelRatio || 1);
    canvas.width = Math.round(r.width * dpr);
    canvas.height = Math.round(r.height * dpr);
    snapToRules();
    dirty = true; kick();
  };
  new ResizeObserver(size).observe(canvas);

  const draw = () => {
    queued = false;
    if (dirty) {
      dirty = false;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      for (const s of strokes) paint(s);
      if (current) paint(current);
    }
  };
  const paint = (s: Stroke) => {
    const p = s.path || outline(s.pts);
    ctx.globalCompositeOperation = s.hi ? "multiply" : "source-over";
    ctx.fillStyle = s.hi ? "rgba(255,216,74,.75)" : s.color;
    if (s.hi) { ctx.fill(p); return; }
    ctx.globalAlpha = 0.92;
    ctx.fill(p);
    ctx.globalAlpha = 0.55;
    ctx.lineWidth = 0.7;
    ctx.strokeStyle = s.color === "#2433ff" ? "#0d16a8" : "#000";
    ctx.stroke(p); // pigment pools at the stroke edges, like wet ink
    ctx.globalAlpha = 1;
  };
  kick();

  const base = () => (hi ? 18 : 5);
  let vel = 0;
  const pos = (e: PointerEvent) => {
    const r = canvas.getBoundingClientRect();
    return { x: e.clientX - r.left, y: e.clientY - r.top };
  };
  // italic nib held at ~40deg: strokes along the nib are thin, across it thick
  const nib = (dx: number, dy: number) => 0.62 + 0.62 * Math.abs(Math.sin(Math.atan2(dy, dx) - 0.7));
  const widthFor = (e: PointerEvent, speed: number, dx = 0, dy = 1) => {
    if (hi) return base();
    vel = vel + (speed - vel) * 0.3; // smoothed velocity (px/ms)
    const n = nib(dx, dy);
    if (e.pointerType === "pen" && e.pressure > 0) return base() * (0.2 + e.pressure * 1.5) * n;
    // simulated pressure: slow = thick, fast = thin
    return base() * Math.max(0.42, Math.min(1.3, 1.34 - vel * 0.5)) * n;
  };

  // Touch: fingers scroll the page unless "Draw" is on; pens and mice always draw.
  let drawMode = false;
  const coarse = matchMedia("(pointer: coarse)").matches;
  const drawBtn = document.querySelector<HTMLButtonElement>("[data-ink-draw]");
  drawBtn?.addEventListener("click", () => {
    drawMode = !drawMode;
    drawBtn.setAttribute("aria-pressed", String(drawMode));
    drawBtn.classList.toggle("is-on", drawMode);
    canvas.style.touchAction = drawMode ? "none" : "";
  });

  canvas.addEventListener("pointerdown", (e) => {
    if (e.button > 0) return;
    if (e.pointerType === "touch" && coarse && !drawMode) return;
    if ((e.target as HTMLElement).closest("a, button")) return;
    e.preventDefault(); // no text selection while writing
    getSelection()?.removeAllRanges();
    canvas.setPointerCapture(e.pointerId);
    sheet?.classList.add("is-inking");
    const p = pos(e);
    vel = 0;
    const w = widthFor(e, 0);
    last = { ...p, t: e.timeStamp, w };
    current = { pts: [{ ...p, w }], color, hi };
    strokes.length > 60 && strokes.shift();
    dirty = true; kick();
    document.documentElement.classList.add("has-ink");
  });
  canvas.addEventListener("pointermove", (e) => {
    if (!current) return;
    const evs = (e as any).getCoalescedEvents?.() || [e];
    for (const ev of evs as PointerEvent[]) {
      const p = pos(ev);
      const d = Math.hypot(p.x - last.x, p.y - last.y);
      if (d < 1.2) continue;
      const dt = Math.max(1, ev.timeStamp - last.t);
      const target = widthFor(ev, d / dt, p.x - last.x, p.y - last.y);
      const w = last.w + (target - last.w) * 0.34; // EMA: no sudden jumps
      // light positional smoothing
      const sx = last.x + (p.x - last.x) * 0.72, sy = last.y + (p.y - last.y) * 0.72;
      current.pts.push({ x: sx, y: sy, w });
      last = { x: sx, y: sy, t: ev.timeStamp, w };
    }
    dirty = true; kick();
  });
  const end = () => {
    sheet?.classList.remove("is-inking");
    if (!current) return;
    current.path = outline(current.pts);
    strokes.push(current);
    current = null;
    dirty = true; kick();
  };
  canvas.addEventListener("pointerup", end);
  canvas.addEventListener("pointercancel", end);

  document.querySelectorAll<HTMLButtonElement>("[data-ink-color]").forEach((b) =>
    b.addEventListener("click", () => {
      document.querySelectorAll("[data-ink-color]").forEach((x) => { x.classList.remove("is-on"); x.setAttribute("aria-pressed", "false"); });
      b.classList.add("is-on");
      b.setAttribute("aria-pressed", "true");
      const c = b.dataset.inkColor!;
      hi = c === "hi";
      if (!hi) color = c;
    })
  );
  document.querySelector("[data-ink-clear]")?.addEventListener("click", () => {
    strokes.length = 0;
    document.documentElement.classList.remove("has-ink");
    dirty = true; kick();
  });

  // A pre-drawn study sketch on the empty half of the sheet, written with the same engine.
  setTimeout(() => {
    const c = canvas.getBoundingClientRect();
    if (current || strokes.length) return;
    const W = c.width, H = c.height;
    let ox: number, sw: number, oy: number, sh: number;
    if (W < 1000) {
      // phones/tablets: sketch in the empty band under the buttons, next to the sticky note
      const ctas = document.querySelector<HTMLElement>(".hero__ctas")?.getBoundingClientRect();
      const note = document.querySelector<HTMLElement>(".sticky")?.getBoundingClientRect();
      const tools = document.querySelector<HTMLElement>(".tools")?.getBoundingClientRect();
      if (!ctas) return;
      oy = ctas.bottom - c.top + 34;
      const floor = tools && tools.width ? tools.top - c.top - 26 : H - 110;
      sh = Math.min(200, floor - oy);
      ox = 44;
      const noteL = note && note.width && note.bottom - c.top > oy ? note.left - c.left - 18 : W - 30;
      sw = Math.min(noteL - ox, 420);
      if (sh < 80) return;
      if (sw < 240) { sw = Math.min(W - 80, 420); }
    } else {
      const sub = document.querySelector<HTMLElement>(".hero__sub"), l3 = document.querySelector<HTMLElement>(".hero__title .line:last-child > span");
      const right = Math.max(sub?.getBoundingClientRect().right || 0, l3?.getBoundingClientRect().right || 0) - c.left;
      ox = Math.max(W * 0.56, right + 90); sw = Math.min(W - 80 - ox, 520);
      const topRight = Math.max(...Array.from(document.querySelectorAll<HTMLElement>(".hero__title .line > span")).slice(0, 2).map((e) => e.getBoundingClientRect().right)) - c.left;
      const roomy = topRight + 60 < ox;
      oy = roomy ? H * 0.2 : H * 0.4; sh = roomy ? Math.min(H * 0.42, 340) : Math.min(H * 0.34, 280);
      const z = document.querySelector<HTMLElement>(".zone")?.getBoundingClientRect();
      if (z && z.width) { ox = z.left - c.left + 34; sw = Math.min(z.width - 68, 520); oy = z.top - c.top + 44; sh = Math.min(z.height * 0.5, 300); }
    }
    if (sw < 240) return;
    const small = W < 1000;
    const jit = (n: number) => (Math.sin(n * 12.9898) * 43758.5453) % 1 * 0.9;
    const bez = (p: number[][], n: number) => {
      const out: { x: number; y: number }[] = [];
      for (let i = 0; i <= n; i++) {
        const t = i / n, u = 1 - t;
        out.push({ x: u*u*u*p[0][0] + 3*u*u*t*p[1][0] + 3*u*t*t*p[2][0] + t*t*t*p[3][0], y: u*u*u*p[0][1] + 3*u*u*t*p[1][1] + 3*u*t*t*p[2][1] + t*t*t*p[3][1] });
      }
      return out;
    };
    const mk = (q: { x: number; y: number }[], w: number, color = "#1b1a17", hiS = false): Stroke => {
      let pw = w;
      return { pts: q.map((p, i) => {
        const a = q[Math.max(0, i - 1)], b = q[Math.min(q.length - 1, i + 1)];
        const t = i / (q.length - 1);
        const target = w * 1.15 * nib(b.x - a.x, b.y - a.y) * (0.75 + 0.4 * Math.sin(t * Math.PI));
        pw = i ? pw + (target - pw) * 0.35 : target;
        return { x: p.x + jit(i), y: p.y + jit(i + 7), w: pw };
      }), color, hi: hiS };
    };
    const X = (f: number) => ox + sw * f, Y = (f: number) => oy + sh * f;
    // integral sign
    const integral = mk([
      ...bez([[X(.13), Y(.08)], [X(.1), Y(-.04)], [X(.05), Y(.02)], [X(.06), Y(.2)]], 14),
      ...bez([[X(.06), Y(.2)], [X(.07), Y(.45)], [X(.05), Y(.7)], [X(.04), Y(.86)]], 16).slice(1),
      ...bez([[X(.04), Y(.86)], [X(.03), Y(1.02)], [X(-.02), Y(1.0)], [X(-.03), Y(.9)]], 12).slice(1),
    ], 5.4);
    // axes
    const axX = mk(bez([[X(.2), Y(.55)], [X(.45), Y(.56)], [X(.75), Y(.54)], [X(1), Y(.55)]], 24), 3.2);
    const axY = mk(bez([[X(.24), Y(.98)], [X(.245), Y(.7)], [X(.235), Y(.3)], [X(.24), Y(.04)]], 20), 3.2);
    // sine
    const sine: { x: number; y: number }[] = [];
    for (let i = 0; i <= 60; i++) { const u = i / 60; sine.push({ x: X(.24 + u * .72), y: Y(.55) - Math.sin(u * Math.PI * 2) * sh * .3 }); }
    const wave = mk(sine, 4.6, "#2433ff");
    // highlighter swash under the first hump
    const hl = mk(bez([[X(.27), Y(.42)], [X(.33), Y(.41)], [X(.4), Y(.43)], [X(.47), Y(.42)]], 14), 18, "#ffd84a", true);
    hl.pts.forEach((p) => (p.w = 18));
    // loop around the peak, then an arrow down towards the note
    const loop: { x: number; y: number }[] = [];
    const cx = X(.42), cy = Y(.25), rx = sw * .12, ry = sh * .13;
    for (let i = 0; i <= 40; i++) { const a = -2.2 + (i / 40) * Math.PI * 2.15; loop.push({ x: cx + Math.cos(a) * rx * (1 + i / 300), y: cy + Math.sin(a) * ry }); }
    const ring = mk(loop, 3.4, "#2433ff");
    const nr = document.querySelector<HTMLElement>(".sticky")?.getBoundingClientRect();
    const tx = nr && nr.width ? nr.left - c.left + nr.width * 0.3 : X(.74), ty = nr && nr.width ? nr.top - c.top - 14 : Y(1.18);
    const tail = mk(bez([[X(.52), Y(.32)], [X(.7), Y(.6)], [tx - 30, (Y(.6) + ty) / 2 + 20], [tx, ty]], 26), 3.6, "#2433ff");
    const end = tail.pts[tail.pts.length - 1], pre = tail.pts[tail.pts.length - 4];
    const ang = Math.atan2(end.y - pre.y, end.x - pre.x);
    const head = (s: number) => mk([0, 1, 2, 3, 4, 5, 6, 7].map((k) => ({ x: end.x - Math.cos(ang + s) * k * 2.4, y: end.y - Math.sin(ang + s) * k * 2.4 })), 3.4, "#2433ff");
    const seq: [Stroke, number][] = [[integral, 520], [axY, 300], [axX, 320], [wave, 900], [hl, 360], [ring, 520], ...(small ? [] : [[tail, 520], [head(-0.5), 140], [head(0.5), 140]] as [Stroke, number][])];
    const sketch: Stroke[] = [];
    const claim = () => current !== null;
    if (reduce) {
      for (const [st] of seq) { st.path = outline(st.pts); strokes.push(st); }
      dirty = true; kick();
      return;
    }
    let idx = 0, t0 = performance.now();
    const step = (now: number) => {
      if (claim() || idx >= seq.length) return;
      const [st, dur] = seq[idx];
      const full = st.pts.slice();
      const k = Math.min(1, (now - t0) / dur);
      const e = 1 - Math.pow(1 - k, 1.6);
      const live: Stroke = { ...st, pts: full.slice(0, Math.max(2, Math.round(e * full.length))) };
      live.path = outline(live.pts);
      if (sketch.length > idx) strokes[strokes.indexOf(sketch[idx])] = live; else strokes.push(live);
      sketch[idx] = live;
      if (k === 1) { idx++; t0 = now + 90; }
      dirty = true; kick();
      requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }, 650);
}

/* ---------- Scroll reveals ---------- */
function initReveals() {
  const els = document.querySelectorAll<HTMLElement>(".reveal, [data-slide], [data-pack], .app__head, [data-demo], [data-reveal-host], [data-lz], .lzn");
  const show = (el: Element) => {
    el.classList.add("in");
    if ((el as HTMLElement).dataset.revealHost !== undefined) el.querySelectorAll(":scope > *").forEach((c) => c.classList.add("in"));
  };
  if (reduce || !("IntersectionObserver" in window)) {
    els.forEach(show);
    return;
  }
  const io = new IntersectionObserver(
    (entries) => {
      for (const en of entries) {
        if (en.isIntersecting) {
          show(en.target);
          io.unobserve(en.target);
        }
      }
    },
    { rootMargin: "0px 0px -8% 0px", threshold: 0.06 }
  );
  els.forEach((el) => {
    // anything already on screen at load reveals right away (after first paint)
    if (el.getBoundingClientRect().top < innerHeight * 0.92) requestAnimationFrame(() => requestAnimationFrame(() => show(el)));
    else io.observe(el);
  });
}

/* ---------- Bag handover fallback (browsers without scroll-driven animations) ---------- */
function initPull() {
  const els = Array.from(document.querySelectorAll<HTMLElement>("[data-pull]"));
  if (!els.length || reduce) return;
  if (window.CSS?.supports?.("animation-timeline: view()")) return;
  let queued = false;
  const tick = () => {
    queued = false;
    const vh = innerHeight;
    for (const el of els) {
      const parent = el.offsetParent as HTMLElement | null;
      const top = (parent ? parent.getBoundingClientRect().top : 0) + el.offsetTop;
      const p = Math.min(1, Math.max(0, (vh - top) / (vh * (el.classList.contains("pull--lz") ? 0.38 : 0.6))));
      el.style.setProperty("--p", p.toFixed(3));
    }
  };
  const kick = () => { if (!queued) { queued = true; requestAnimationFrame(tick); } };
  addEventListener("scroll", kick, { passive: true });
  addEventListener("resize", kick);
  tick();
}

/* ---------- Copy ---------- */
function initCopy() {
  document.querySelectorAll<HTMLButtonElement>("[data-copy]").forEach((b) => {
    const label = b.textContent;
    b.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(b.dataset.copy!);
        b.textContent = b.dataset.copied!;
        setTimeout(() => (b.textContent = label), 1600);
      } catch {}
    });
  });
}

/* ---------- Lienzo: the section is a board (wired, draggable nodes) + the agent demo ---------- */
function dragify(el: HTMLElement, bounds: HTMLElement, onMove?: () => void) {
  let sx = 0, sy = 0, dx = 0, dy = 0, id = -1;
  el.addEventListener("pointerdown", (e) => {
    if (e.pointerType === "touch" || e.button > 0) return; // keep touch scrolling
    if ((e.target as HTMLElement).closest("a, button")) return;
    id = e.pointerId; el.setPointerCapture(id);
    sx = e.clientX - dx; sy = e.clientY - dy;
    el.classList.add("is-drag");
  });
  el.addEventListener("pointermove", (e) => {
    if (e.pointerId !== id) return;
    const b = bounds.getBoundingClientRect();
    dx = Math.max(-b.width * .5, Math.min(b.width * .5, e.clientX - sx));
    dy = Math.max(-b.height * .5, Math.min(b.height * .5, e.clientY - sy));
    el.style.translate = `${dx}px ${dy}px`;
    onMove?.();
  });
  const up = () => { id = -1; el.classList.remove("is-drag"); };
  el.addEventListener("pointerup", up);
  el.addEventListener("pointercancel", up);
}
function initLienzo() {
  const host = document.querySelector<HTMLElement>("[data-lz]");
  const svg = host?.querySelector<SVGSVGElement>("[data-wires]");
  if (!host || !svg) return;
  const NS = "http://www.w3.org/2000/svg";
  const edges: [string, string, string][] = JSON.parse(svg.dataset.edges || "[]");
  const wires = edges.map(([a, b, l]) => {
    const path = document.createElementNS(NS, "path");
    path.setAttribute("marker-end", "url(#lzhead)");
    path.setAttribute("pathLength", "1");
    svg.appendChild(path);
    const lab = document.createElement("span");
    lab.className = "lzc__label hand"; lab.textContent = l; lab.setAttribute("aria-hidden", "true");
    path.dataset.to = lab.dataset.to = b;
    host.appendChild(lab);
    return { a: host.querySelector<HTMLElement>(`[data-node="${a}"]`)!, b: host.querySelector<HTMLElement>(`[data-node="${b}"]`)!, path, lab };
  }).filter((w) => w.a && w.b);
  let queued = false;
  const layout = () => {
    queued = false;
    const h = host.getBoundingClientRect();
    svg.setAttribute("viewBox", `0 0 ${h.width} ${h.height}`);
    const all = Array.from(host.querySelectorAll<HTMLElement>("[data-node]"));
    // the demo is scroll-animated out of the bag: measure its layout box, not its transformed box
    const rectOf = (el: HTMLElement) => {
      if (el.dataset.pull === undefined) return el.getBoundingClientRect();
      const l = h.left + el.offsetLeft, t = h.top + el.offsetTop;
      return { left: l, top: t, right: l + el.offsetWidth, bottom: t + el.offsetHeight, width: el.offsetWidth, height: el.offsetHeight } as DOMRect;
    };
    for (const w of wires) {
      const A = rectOf(w.a), B = rectOf(w.b);
      // never route a wire through another card
      const blocked = all.some((n) => {
        if (n === w.a || n === w.b) return false;
        const R = rectOf(n);
        const top = Math.min(A.bottom, B.bottom), bot = Math.max(A.top, B.top);
        const left = Math.min(A.left, B.left), right = Math.max(A.right, B.right);
        return R.top < bot && R.bottom > top && R.left < right && R.right > left && (R.top > Math.min(A.top, B.top) && R.bottom < Math.max(A.bottom, B.bottom));
      });
      w.path.style.display = w.lab.style.display = blocked ? "none" : "";
      if (blocked) continue;
      const ra = { l: A.left - h.left, r: A.right - h.left, t: A.top - h.top, b: A.bottom - h.top };
      const rb = { l: B.left - h.left, r: B.right - h.left, t: B.top - h.top, b: B.bottom - h.top };
      let x1, y1, x2, y2, d1: number[], d2: number[];
      const ox = Math.max(ra.l, rb.l), oxr = Math.min(ra.r, rb.r);
      const oy = Math.max(ra.t, rb.t), oyb = Math.min(ra.b, rb.b);
      if (rb.t >= ra.b - 4) {
        const mx = oxr - ox > 60 ? (ox + oxr) / 2 : null;
        x1 = mx ?? (ra.l + ra.r) / 2; y1 = ra.b + 6; x2 = mx ?? (rb.l + rb.r) / 2; y2 = rb.t - 8; d1 = [0, 1]; d2 = [0, -1];
      } else if (rb.l >= ra.r - 4) {
        const my = oyb - oy > 40 ? (oy + oyb) / 2 : null;
        x1 = ra.r + 6; y1 = my ?? (ra.t + ra.b) / 2; x2 = rb.l - 8; y2 = my ?? (rb.t + rb.b) / 2; d1 = [1, 0]; d2 = [-1, 0];
      } else if (rb.r <= ra.l + 4) {
        x1 = ra.l - 6; y1 = (ra.t + ra.b) / 2; x2 = rb.r + 8; y2 = (rb.t + rb.b) / 2; d1 = [-1, 0]; d2 = [1, 0];
      } else {
        x1 = (ra.l + ra.r) / 2; y1 = ra.t - 6; x2 = (rb.l + rb.r) / 2; y2 = rb.b + 8; d1 = [0, -1]; d2 = [0, 1];
      }
      const k = Math.max(24, Math.hypot(x2 - x1, y2 - y1) * 0.42);
      const c1 = [x1 + d1[0] * k, y1 + d1[1] * k], c2 = [x2 + d2[0] * k, y2 + d2[1] * k];
      w.path.setAttribute("d", `M${x1} ${y1} C ${c1[0]} ${c1[1]}, ${c2[0]} ${c2[1]}, ${x2} ${y2}`);
      const mxp = 0.125 * x1 + 0.375 * c1[0] + 0.375 * c2[0] + 0.125 * x2, myp = 0.125 * y1 + 0.375 * c1[1] + 0.375 * c2[1] + 0.125 * y2;
      w.lab.style.left = mxp + "px"; w.lab.style.top = myp + "px";
      if (Math.hypot(x2 - x1, y2 - y1) < 30) w.path.style.display = w.lab.style.display = "none";
    }
  };
  const kick = () => { if (!queued) { queued = true; requestAnimationFrame(layout); } };
  new ResizeObserver(kick).observe(host);
  addEventListener("load", kick);
  document.fonts?.ready.then(kick);
  host.querySelectorAll<HTMLElement>(".lzn:not(.lzn--demo)").forEach((n) => dragify(n, host, kick));
  kick();

  const btn = host.querySelector<HTMLButtonElement>("[data-undo]");
  const demo = host.querySelector<HTMLElement>("[data-demo]");
  if (!btn || !demo) return;
  // the "try it" wire only appears once the board has landed (pull-out ends at 62% of the viewport)
  const land = () => {
    const top = host.getBoundingClientRect().top + demo.offsetTop;
    if (reduce || top < innerHeight * 0.64) { host.classList.add("is-landed"); removeEventListener("scroll", land); }
  };
  addEventListener("scroll", land, { passive: true });
  land();
  btn.addEventListener("click", () => {
    const undone = demo.classList.toggle("undone");
    if (!undone) { demo.classList.remove("in"); requestAnimationFrame(() => requestAnimationFrame(() => demo.classList.add("in"))); }
    btn.querySelector("span")!.textContent = (undone ? btn.dataset.lRedo : btn.dataset.lUndo) || "";
    btn.classList.toggle("is-redo", undone);
  });
  const board = demo.querySelector<HTMLElement>(".demo__board")!;
  board.querySelectorAll<HTMLElement>(".card").forEach((card) => dragify(card, board));
}

/* ---------- Covers marquee pause ---------- */
function initCovers() {
  const b = document.querySelector<HTMLButtonElement>("[data-covers-pause]");
  const c = document.querySelector<HTMLElement>("[data-covers]");
  if (!b || !c) return;
  b.addEventListener("click", () => {
    const on = c.classList.toggle("paused");
    b.setAttribute("aria-pressed", String(on));
    b.firstChild!.textContent = on ? "▶" : "❚❚";
  });
}

/* ---------- Pen pad: the 5 Libreta pens on one index card ---------- */
type Pen = { w: number; color: string; alpha: number; mode: "speed" | "nib" | "flat"; hi?: boolean; grain?: boolean };
const PENS: Pen[] = [
  { w: 2.6, color: "#1c2a8f", alpha: 1, mode: "flat" },          // ballpoint: steady, thin
  { w: 6, color: "#1b1a17", alpha: 1, mode: "nib" },             // fountain: italic nib swell
  { w: 3.2, color: "#55524b", alpha: .62, mode: "speed", grain: true }, // pencil: graphite
  { w: 9, color: "#2433ff", alpha: .92, mode: "flat" },          // marker: broad, even
  { w: 20, color: "rgba(255,216,74,.8)", alpha: 1, mode: "flat", hi: true }, // highlighter
];
function initPenpad() {
  const host = document.querySelector<HTMLElement>("[data-penpad]");
  const canvas = host?.querySelector<HTMLCanvasElement>("[data-penpad-ink]");
  if (!host || !canvas) return;
  const ctx = canvas.getContext("2d")!;
  type S = { pts: P[]; pen: Pen; path?: Path2D };
  const strokes: S[] = [];
  let cur: S | null = null, pen = PENS[1], dpr = 1, queued = false, W = 0, H = 0, vel = 0;
  let last = { x: 0, y: 0, t: 0, w: 4 };
  const paint = (s: S) => {
    const p = s.path || outline(s.pts);
    ctx.globalCompositeOperation = s.pen.hi ? "multiply" : "source-over";
    ctx.globalAlpha = s.pen.alpha;
    ctx.fillStyle = s.pen.color;
    ctx.fill(p);
    if (s.pen.grain) { ctx.globalCompositeOperation = "destination-out"; ctx.globalAlpha = .25; ctx.fillStyle = grain; ctx.fill(p); }
    ctx.globalAlpha = 1; ctx.globalCompositeOperation = "source-over";
  };
  const g = document.createElement("canvas"); g.width = g.height = 8;
  const gc = g.getContext("2d")!;
  for (let i = 0; i < 18; i++) { gc.fillStyle = "#000"; gc.fillRect((i * 5) % 8, (i * 3 + (i >> 2)) % 8, 1, 1); }
  const grain = ctx.createPattern(g, "repeat")!;
  const draw = () => {
    queued = false;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, W, H);
    for (let k = 0; k < PENS.length; k++) label(k);
    for (const row of rowStrokes) for (const s of row) if (s.pts.length > 1) paint(s);
    // highlighter goes under the ink
    for (const s of strokes) if (s.pen.hi) paint(s);
    for (const s of strokes) if (!s.pen.hi) paint(s);
    if (cur) paint(cur);
  };
  const kick = () => { if (!queued) { queued = true; requestAnimationFrame(draw); } };
  const widthFor = (p: Pen, speed: number, dx: number, dy: number, pressure = 0) => {
    vel = vel + (speed - vel) * 0.3;
    if (p.mode === "flat") return p.w * (pressure ? 0.8 + pressure * 0.4 : 1);
    if (p.mode === "nib") return p.w * (0.5 + 0.75 * Math.abs(Math.sin(Math.atan2(dy, dx) - 0.7))) * (pressure ? 0.5 + pressure : Math.max(.5, 1.25 - vel / 2.5));
    return p.w * (pressure ? 0.4 + pressure : Math.max(.45, 1.3 - vel / 2));
  };
  // the same cursive words written once per pen, one row each: the pens side by side
  const names = Array.from(host.querySelectorAll<HTMLElement>("[data-pen]")).map((b) => b.getAttribute("aria-label") || "");
  let active = 1;
  const rowPts = (k: number, p: Pen) => {
    const rows = PENS.length, rh = H / rows, base = rh * k + rh * 0.68;
    const x0 = W < 560 ? 18 : 96, xMax = W - 20;
    const xh = Math.max(7, Math.min(rh * 0.2, 15)), step = xh * 1.45;
    if (p.hi) {
      const out: P[] = [];
      for (let i = 0; i <= 40; i++) { const x = x0 + (Math.min(xMax, x0 + step * 16) - x0) * (i / 40); out.push({ x, y: base - xh * 0.55 + Math.sin(i * .4) * .6, w: rh * 0.42 }); }
      return [out];
    }
    // prolate trochoid: loops at the top of tall letters, humps for short ones
    const shape = [2.4, 1, 1, 2.4, 1, 1, 0, 2.4, 1, 1, 1, 2.2, 1, 0, 1, 2.4, 1, 1];
    const words: P[][] = []; let cur: P[] = []; let ox = x0, px = x0, py = base;
    for (let c = 0; c < shape.length; c++) {
      const h = shape[c];
      if (ox + step > xMax) break;
      if (h === 0) { if (cur.length) words.push(cur); cur = []; ox += step * 0.9; continue; }
      const loop = h > 1.5;
      for (let i = 0; i <= 22; i++) {
        const th = (i / 22) * Math.PI * 2;
        const lift = (1 - Math.cos(th)) / 2;
        const y = base - lift * xh * h;
        const x = ox + (step / (Math.PI * 2)) * th + (loop ? xh * 0.62 : xh * 0.18) * Math.sin(th) + (base - y) * 0.32;
        const w = widthFor(p, 0.4 + Math.abs(Math.sin(th)) * 1.6, x - px, y - py);
        cur.push({ x, y, w }); px = x; py = y;
      }
      ox += step;
    }
    if (cur.length) words.push(cur);
    return words;
  };
  const label = (k: number) => {
    if (W < 560) return;
    const rh = H / PENS.length;
    ctx.font = "500 10px ui-monospace, Menlo, monospace";
    ctx.fillStyle = k === active ? "#1b1a17" : "rgba(27,26,23,.45)";
    ctx.fillText((k === active ? "→ " : "") + names[k], 0, rh * k + rh * 0.68);
  };
  let rowStrokes: S[][] = PENS.map(() => []);
  const writeRow = (k: number, delay = 0) => {
    const p = PENS[k];
    const words = rowPts(k, p);
    rowStrokes[k] = words.map(() => ({ pts: [], pen: p }));
    const all = words.map((w, j) => ({ w, s: rowStrokes[k][j] }));
    if (reduce) { all.forEach(({ w, s }) => { s.pts = w; s.path = outline(w); }); kick(); return; }
    let j = 0, i = 0;
    const tick = () => {
      if (j >= all.length) return;
      const { w, s } = all[j];
      i = Math.min(w.length, i + 6); s.pts = w.slice(0, i); s.path = undefined; kick();
      if (i >= w.length) { s.path = outline(w); j++; i = 0; }
      requestAnimationFrame(tick);
    };
    setTimeout(() => requestAnimationFrame(tick), delay);
  };
  const sample = () => { PENS.forEach((_, k) => writeRow(k, k * 380)); };
  const size = () => {
    const r = canvas.getBoundingClientRect();
    if (!r.width) return;
    W = r.width; H = r.height;
    dpr = Math.min(2, devicePixelRatio || 1);
    canvas.width = Math.round(W * dpr); canvas.height = Math.round(H * dpr);
    if (rowStrokes.some((r) => r.length)) PENS.forEach((p, k) => { rowStrokes[k] = rowPts(k, p).map((pts) => ({ pts, pen: p, path: outline(pts) })); });
    kick();
  };
  new ResizeObserver(size).observe(canvas);
  host.querySelectorAll<HTMLButtonElement>("[data-pen]").forEach((b) =>
    b.addEventListener("click", () => {
      host.querySelectorAll("[data-pen]").forEach((x) => { x.classList.remove("is-on"); x.setAttribute("aria-pressed", "false"); });
      b.classList.add("is-on"); b.setAttribute("aria-pressed", "true");
      active = +b.dataset.pen!;
      pen = PENS[active];
      writeRow(active);
    })
  );
  const pos = (e: PointerEvent) => { const r = canvas.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
  canvas.addEventListener("pointerdown", (e) => {
    if (e.button > 0) return;
    canvas.setPointerCapture(e.pointerId);
    const p = pos(e); vel = 0;
    const w = widthFor(pen, 0, 0, 1, e.pointerType === "pen" ? e.pressure : 0);
    last = { ...p, t: e.timeStamp, w };
    cur = { pts: [{ ...p, w }], pen };
    host.classList.add("used");
    kick();
  });
  canvas.addEventListener("pointermove", (e) => {
    if (!cur) return;
    for (const ev of ((e as any).getCoalescedEvents?.() || [e]) as PointerEvent[]) {
      const p = pos(ev), d = Math.hypot(p.x - last.x, p.y - last.y);
      if (d < 1.2) continue;
      const t = widthFor(pen, d / Math.max(1, ev.timeStamp - last.t), p.x - last.x, p.y - last.y, ev.pointerType === "pen" ? ev.pressure : 0);
      const w = last.w + (t - last.w) * 0.25;
      const sx = last.x + (p.x - last.x) * 0.72, sy = last.y + (p.y - last.y) * 0.72;
      cur.pts.push({ x: sx, y: sy, w }); last = { x: sx, y: sy, t: ev.timeStamp, w };
    }
    kick();
  });
  const end = () => { if (!cur) return; cur.path = outline(cur.pts); strokes.push(cur); if (strokes.length > 40) strokes.shift(); cur = null; kick(); };
  canvas.addEventListener("pointerup", end);
  canvas.addEventListener("pointercancel", end);
  // write a first sample with the fountain pen when the card comes into view
  const io = new IntersectionObserver((en) => { if (en[0].isIntersecting) { io.disconnect(); size(); setTimeout(sample, reduce ? 0 : 300); } }, { threshold: 0.4 });
  io.observe(canvas);
}

initLienzo();
initPenpad();
initCovers();
initInk();
initReveals();
initPull();
initCopy();
