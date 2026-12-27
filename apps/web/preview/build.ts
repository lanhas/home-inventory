// Standalone, disposable UI walkthrough. Never imported by the client build.
import { build } from "esbuild";
import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

const file = (path: string) => fileURLToPath(new URL(path, import.meta.url));
const html = await readFile(file("../../client/assets/jiayou.html"), "utf8");
const bundle = await build({
  entryPoints: [file("host.ts")],
  format: "iife",
  bundle: true,
  write: false,
  minify: true,
  target: "safari15",
  charset: "utf8",
  banner: {
    js:
      "(function(){\n" +
      (await readFile(file("../../../prototype/data.js"), "utf8")),
  },
  footer: { js: "})();" },
});
const code = bundle.outputFiles[0].text.replace(/\r\n?/g, "\n");
if (/<\/script\b/i.test(code)) throw new Error("Unexpected script tag");
const pin = createHash("sha256").update(code).digest("base64");
const catalog = (
  await readFile(file("../../../prototype/catalog.png"))
).toString("base64");
const bar = `
<style>
body {display:grid;grid-template-rows:52px 1fr}
#root {min-height:0;isolation:isolate;transform:translateZ(0)}
#root .dialog {max-height:calc(100dvh - 84px)}
#example {display:flex;align-items:center;justify-content:space-between;padding:0 22px;gap:8px;background:#193d34;color:white;font-size:13px}
#example b {font-size:14px;font-weight:600;letter-spacing:.04em}
#example span {margin-left:15px;color:#cee0d4}
#example div {display:flex;align-items:center;gap:4px}
#example button {font-size:13px;color:white;background:transparent;border:0;border-radius:8px;padding:7px 13px;min-height:32px}
#example button:hover {background:#ffffff1f}
#example button[aria-pressed="true"] {color:#193d34;background:#e4efcf}
#example #reset {margin-left:6px;border:1px solid #ffffff42}
@media(max-width:765px) {#example {padding:0 10px} #example span {display:none} #example div {gap:2px} #example button {padding:6px 8px}}
@media(max-width:370px) {#example b {font-size:12px} #example button {font-size:12px;padding:5px} }
</style>
<header id="example">
  <div><b>编辑演示</b><span>仅使用示例数据，刷新后还原</span></div>
  <div>
    <button id="everyday" title="恢复模拟连接并同步修改">在线</button>
    <button id="offline" title="模拟主机关机，修改会显示待同步">离线</button>
    <button id="conflict" title="重新载入两台设备同时修改的样例">两端冲突</button>
    <button id="reset" title="清除演示改动，回到围巾详情">重置</button>
  </div>
</header>
<img id="catalog" hidden alt="" src="data:image/png;base64,${catalog}">
`;
await mkdir(file("../../../.build"), { recursive: true });
for (const entry of ["item-edit", "settings"]) {
  const out = file("../../../.build/" + entry + "-preview.html");
  const settings = entry === "settings";
  const heading = settings ? "设置演示" : "物品编辑演示";
  const controls = settings
    ? bar.replace("编辑演示", "设置演示").replace("回到围巾详情", "回到设置")
    : bar;
  await writeFile(
    out,
    html
      .replace("<title>家有</title>", "<title>家有 · " + heading + "</title>")
      .replace("script-src ", "script-src 'sha256-" + pin + "' ")
      .replace(
        "<body>",
        () => "<body>" + controls + "<script>" + code + "</script>",
      ),
  );
  console.log(out);
}
