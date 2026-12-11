// Reads public/shots/manifest.json at build time (tolerant of its shape) and picks
// the best real screenshot for each slot. Falls back to bundled images or a neutral placeholder.
import fs from "node:fs";
import path from "node:path";

export type Shot = { src: string; alt: string; app: string; device: string; w?: number; h?: number };

function load(): Shot[] {
  const file = path.join(process.cwd(), "public", "shots", "manifest.json");
  if (!fs.existsSync(file)) return [];
  try {
    const raw = JSON.parse(fs.readFileSync(file, "utf8"));
    const list: any[] = Array.isArray(raw) ? raw : raw.shots || raw.images || raw.items || Object.values(raw).find(Array.isArray) || [];
    return list
      .map((e: any) => {
        if (typeof e === "string") e = { file: e };
        let src: string = e.src || e.file || e.path || e.name || e.filename || "";
        if (!src) return null;
        if (!src.startsWith("/") && !/^https?:/.test(src)) src = "/shots/" + src.replace(/^\.?\/?(public\/)?(shots\/)?/, "");
        if (/^https?:/.test(src)) return null; // never hotlink
        const hay = (src + " " + (e.app || "") + " " + (e.device || e.platform || "")).toLowerCase();
        const app = (e.app || (hay.includes("lienzo") ? "lienzo" : hay.includes("libreta") ? "libreta" : "")).toLowerCase();
        const device = (e.device || e.platform || (/(ipad|pad)/.test(hay) ? "ipad" : /android|phone|galaxy|tablet/.test(hay) ? "android" : /mac/.test(hay) ? "mac" : "")).toLowerCase();
        return { src, app, device, alt: e.alt || "", w: e.width || e.w, h: e.height || e.h, raw: e } as Shot;
      })
      .filter(Boolean) as Shot[];
  } catch {
    return [];
  }
}

const shots = load();

export function pick(app: string, devices: string[], skip: string[] = []): Shot | undefined {
  for (const d of devices) {
    const s = shots.find((x) => x.app.includes(app) && x.device.includes(d) && !skip.includes(x.src));
    if (s) return s;
  }
  return shots.find((x) => x.app.includes(app) && !skip.includes(x.src));
}

export const fallback = {
  libretaIpad: { src: "/img/ipad-library.webp", app: "libreta", device: "ipad", alt: "", w: 2420, h: 1668 } as Shot,
};

/** Prefer a specific file (by name fragment), else any shot for the app/devices. */
export function prefer(names: string[], app: string, devices: string[], skip: string[] = []): Shot | undefined {
  for (const n of names) {
    const s = shots.find((x) => x.src.includes(n) && !skip.includes(x.src));
    if (s) return s;
  }
  return pick(app, devices, skip);
}

/** Cover images: real ones from public/shots/covers if present, else bundled /img covers. */
export function covers(): string[] {
  const dir = path.join(process.cwd(), "public", "shots", "covers");
  if (fs.existsSync(dir)) {
    const f = fs.readdirSync(dir).filter((x) => /\.(webp|png|jpe?g|avif)$/i.test(x)).sort();
    if (f.length) return f.map((x) => "/shots/covers/" + x);
  }
  return [];
}
