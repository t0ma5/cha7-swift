//
//  gen-html.mjs
//  cha7
//
//  Writes the page with the web's icons, drawn exactly as the web draws
//  them: an svg with the viewBox of the icon, the path of the icon and
//  fill="currentColor", with the height fixed and the width following the
//  box (that is what "height: 1em; width: auto" means).
//
//  Usage: node scripts/fa-parity/gen-html.mjs <names.txt> <out.html>
//

import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const names = readFileSync(process.argv[2], 'utf8').split('\n').filter((n) => n.length > 0);
const out = process.argv[3];

const { FA } = await import(join(here, '../../../web/src/lib/fa.ts'));

export const CELL = 128;
export const ICON = 64;
export const PAD = 32;
export const COLS = 6;

const rows = Math.ceil(names.length / COLS);
const width = COLS * CELL;
const height = rows * CELL;

const cells = names.map((name, i) => {
  const icon = FA[name];
  const col = i % COLS;
  const row = Math.floor(i / COLS);
  const x = col * CELL + PAD;
  const y = row * CELL + PAD;
  return '<svg class="fa" viewBox="' + icon.vb + '" fill="currentColor"'
    + ' style="left:' + x + 'px;top:' + y + 'px;height:' + ICON + 'px;">'
    + '<path d="' + icon.d + '"/></svg>';
}).join('\n');

const html = '<!doctype html>\n<html><head><meta charset="utf-8"><style>'
  + 'html,body{margin:0;padding:0;background:#fff;}'
  + '.fa{position:absolute;width:auto;overflow:visible;color:#000;}'
  + '</style></head><body>' + cells + '</body></html>\n';

writeFileSync(out, html);
console.log(JSON.stringify({ width, height, icons: names.length, cell: CELL, icon: ICON, pad: PAD, cols: COLS }));
