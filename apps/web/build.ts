import { build } from "esbuild";
import { createHash } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { resolve } from "node:path";

// WKWebView and WebView2 both receive a single offline document. Never serve
// user content or a development server through the privileged native bridge.
const root = fileURLToPath(new URL(".", import.meta.url));
const dest = resolve(root, "../client/assets");
const bundle = await build({
  absWorkingDir: root,
  entryPoints: ["src/main.tsx"],
  bundle: true,
  minify: true,
  define: { "process.env.NODE_ENV": '"production"' },
  target: ["safari15", "edge110"],
  format: "iife",
  loader: { ".svg": "dataurl" },
  write: false,
  outdir: "output",
  legalComments: "inline",
  charset: "utf8",
});
const contents = (suffix: string) => {
  const text = bundle.outputFiles.find((asset) =>
    asset.path.endsWith(suffix),
  )?.text;
  if (!text || /<\/(script|style)\b/i.test(text))
    throw new Error("Unsafe or missing inline resource " + suffix);
  return text.replace(/\r\n?/g, "\n");
};
const script = contents(".js");
const css = contents(".css");
const digest = createHash("sha256").update(script).digest("base64");
const policy = [
  "default-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
  "script-src 'sha256-" + digest + "'",
  "style-src 'unsafe-inline'",
  "img-src data: blob:",
  "connect-src 'none'",
  "frame-src 'none'",
].join("; ");
const html = [
  '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">',
  '<meta http-equiv="Content-Security-Policy" content="' + policy + '">',
  '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">',
  "<title>家有</title><style>",
  css,
  "</style></head>",
  '<body><div id="root"></div><script>',
  script,
  "</script></body></html>",
].join("");
if (Buffer.byteLength(html, "utf16le") >= 2 * 1024 * 1024) {
  throw new Error("The bundle exceeds WebView2 NavigateToString capacity");
}
await mkdir(dest, { recursive: true });
await writeFile(resolve(dest, "jiayou.html"), html, "utf8");
console.log(
  "Built offline TypeScript client (" + Buffer.byteLength(html) + " bytes)",
);
