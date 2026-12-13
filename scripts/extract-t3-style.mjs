#!/usr/bin/env node
// Regenerates Sources/T3QuickChat/T3StyleData.swift from the T3 Code app on this Mac: its built-in
// theme palettes and the lucide icons the bar uses, so both match the installed T3 Code exactly.
//
//   node scripts/extract-t3-style.mjs [path/to/T3 Code.app]
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import vm from "node:vm";

const ICONS = [
  "arrow-up", "check", "chevron-down", "chevron-right", "circle-question-mark", "clock", "copy", "corner-up-right",
  "cpu", "download", "external-link", "file", "file-text", "folder", "git-branch", "git-fork", "image", "info", "lightbulb",
  "list-plus", "message-circle-question-mark", "message-square-warning", "monitor", "octagon-alert", "paperclip",
  "pencil", "plus", "rotate-ccw", "rotate-cw", "search", "terminal", "square", "square-check", "square-pen", "star", "triangle-alert",
  "wand-sparkles", "workflow", "x", "zap",
];

const app = process.argv[2]
  ?? ["/Applications/T3 Code.app", "/Applications/T3 Code (Nightly).app"].find(existsSync);
if (!app) throw new Error("T3 Code.app not found; pass its path.");
const out = mkdtempSync(join(tmpdir(), "t3-style-"));
execFileSync("npx", ["-y", "@electron/asar", "extract", join(app, "Contents/Resources/app.asar"), out], { stdio: "ignore" });
const assets = join(out, "apps/server/dist/client/assets");
const chunks = readdirSync(assets).filter((f) => f.endsWith(".js")).map((f) => readFileSync(join(assets, f), "utf8"));

// MARK: Themes

const palette = chunks.find((s) => s.includes("si={searchMatch") && s.includes("mi=["));
if (!palette) throw new Error("Theme palettes not found in this T3 Code build.");
const start = palette.indexOf("si={searchMatch");
const end = palette.indexOf(",mi=[", start);
const defs = vm.runInNewContext(`var ${palette.slice(start, end)}; ({si, ci, mi: [li, ui, di, fi, pi]})`);

function oklchToHex(text) {
  const m = text.match(/^oklch\(\s*([\d.]+)\s+([\d.]+)\s+([\d.]+)\s*(?:\/\s*([\d.]+%?))?\s*\)$/);
  if (!m) return text; // already hex
  const [L, C, h] = [+m[1], +m[2], (+m[3] * Math.PI) / 180];
  const a = C * Math.cos(h), b = C * Math.sin(h);
  const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3;
  const mm = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3;
  const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
  const lin = [
    4.0767416621 * l - 3.3077115913 * mm + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * mm - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * mm + 1.707614701 * s,
  ];
  const srgb = lin.map((v) => (v <= 0.0031308 ? 12.92 * v : 1.055 * Math.abs(v) ** (1 / 2.4) - 0.055));
  let hex = "#" + srgb.map((v) => Math.round(Math.min(1, Math.max(0, v)) * 255).toString(16).padStart(2, "0")).join("");
  if (m[4] !== undefined) {
    const alpha = m[4].endsWith("%") ? parseFloat(m[4]) / 100 : +m[4];
    if (alpha < 1) hex += Math.round(alpha * 255).toString(16).padStart(2, "0");
  }
  return hex;
}
const hexed = (colors) => Object.fromEntries(Object.entries(colors).map(([k, v]) => [k, oklchToHex(v)]));
const swiftDict = (colors, indent) =>
  "[\n" + Object.entries(hexed(colors)).map(([k, v]) => `${indent}    "${k}": "${v}",`).join("\n") + `\n${indent}]`;

// Stock T3 Code (what `cc` builds): `si` in light, `ci` on a black canvas in dark, with message surfaces.
const stockLight = { ...defs.si, messageSurface: "#ebebed" };
const stockDark = { ...defs.ci, canvas: "#000000", messageSurface: "#1e1e1e" };

const builtIns = defs.mi.map((t) => {
  const variants = Object.entries(t.variants ?? {})
    .map(([name, colors]) => `                "${name}": ${swiftDict(colors, "                ")},`)
    .join("\n");
  return `        "${t.id}": T3ThemeFile(
            appearance: "${t.appearance}",
            colors: ${swiftDict(t.colors, "            ")},
            variants: [
${variants}
            ]
        ),`;
}).join("\n");

// MARK: Icons

function iconElements(name) {
  for (const s of chunks) {
    const at = s.indexOf("`" + name + "`,[[`");
    if (at < 0) continue;
    let i = s.indexOf("[", at), depth = 0, j = i;
    for (; j < s.length; j++) {
      if (s[j] === "[") depth++;
      else if (s[j] === "]" && --depth === 0) break;
    }
    const body = s.slice(i, j + 1);
    return [...body.matchAll(/\[`(\w+)`,\{([^}]*)\}\]/g)].map(([, tag, attrs]) => ({
      tag,
      ...Object.fromEntries([...attrs.matchAll(/(\w+):`([^`]*)`/g)].map(([, k, v]) => [k, v])),
    }));
  }
  throw new Error(`Icon ${name} not found in this T3 Code build.`);
}

function toPath(e) {
  const n = (k, d = 0) => (e[k] === undefined ? d : +e[k]);
  switch (e.tag) {
    case "path": return e.d;
    case "circle": case "ellipse": {
      const [cx, cy] = [n("cx"), n("cy")], rx = e.tag === "circle" ? n("r") : n("rx"), ry = e.tag === "circle" ? n("r") : n("ry");
      return `M${cx - rx} ${cy}a${rx} ${ry} 0 1 0 ${2 * rx} 0a${rx} ${ry} 0 1 0 ${-2 * rx} 0z`;
    }
    case "rect": {
      const [x, y, w, h] = [n("x"), n("y"), n("width"), n("height")];
      const rx = Math.min(n("rx", n("ry")), w / 2), ry = Math.min(n("ry", rx), h / 2);
      if (!rx) return `M${x} ${y}h${w}v${h}h${-w}z`;
      return `M${x + rx} ${y}H${x + w - rx}A${rx} ${ry} 0 0 1 ${x + w} ${y + ry}V${y + h - ry}A${rx} ${ry} 0 0 1 ${x + w - rx} ${y + h}`
        + `H${x + rx}A${rx} ${ry} 0 0 1 ${x} ${y + h - ry}V${y + ry}A${rx} ${ry} 0 0 1 ${x + rx} ${y}z`;
    }
    case "line": return `M${n("x1")} ${n("y1")}L${n("x2")} ${n("y2")}`;
    case "polyline": case "polygon": {
      const pts = e.points.trim().split(/[\s,]+/);
      let d = `M${pts[0]} ${pts[1]}`;
      for (let k = 2; k < pts.length; k += 2) d += `L${pts[k]} ${pts[k + 1]}`;
      return e.tag === "polygon" ? d + "z" : d;
    }
    default: throw new Error(`Unsupported SVG element ${e.tag}`);
  }
}

const icons = ICONS.map((name) => `        "${name}": [${iconElements(name).map((e) => `"${toPath(e)}"`).join(", ")}],`).join("\n");

const version = JSON.parse(readFileSync(join(out, "package.json"), "utf8")).version;
writeFileSync(
  new URL("../Sources/T3QuickChat/T3StyleData.swift", import.meta.url),
  `// Generated by scripts/extract-t3-style.mjs from T3 Code ${version}. Do not edit by hand.

enum T3StyleData {
    /// Stock T3 Code, used for the \`t3-code\` theme and for roles a theme leaves out.
    static let stockLight: [String: String] = ${swiftDict(stockLight, "    ")}

    static let stockDark: [String: String] = ${swiftDict(stockDark, "    ")}

    /// The themes built into T3 Code, besides stock.
    static let builtInThemes: [String: T3ThemeFile] = [
${builtIns}
    ]

    /// Lucide icons as T3 Code draws them, as SVG path data on a 24pt grid.
    static let icons: [String: [String]] = [
${icons}
    ]
}
`,
);
console.log(`Wrote T3StyleData.swift from T3 Code ${version}`);
