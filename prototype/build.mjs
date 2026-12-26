// 在任何目录执行 node prototype/build.mjs 可重新生成离线评审稿。
import { readFileSync, writeFileSync } from 'node:fs';
const file = path => new URL(path, import.meta.url);
const read = path => readFileSync(file(path), 'utf8');
const data = readFileSync(file('catalog.png')).toString('base64');
const css = read('style.css').replace('url(catalog.png)', 'url(data:image/png;base64,' + data + ')');
const standalone = read('index.html')
  .replace('<link rel="stylesheet" href="style.css">', () => '<style>' + css + '</style>')
  .replace(/<script src="([a-z]+\.js)"><\/script>/g, (_, path) => '<script>\n' + read(path) + '\n</script>')
  .replace('</head>', () => '<!--\n' + read('lucide-license.txt') + '\n-->\n</head>');
writeFileSync(file('../家有.html'), standalone);
