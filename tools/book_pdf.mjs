// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The Kosmos Book as a PDF, for print: build/book-print.html, laid out by
// Paged.js in a Chrome with no window, printed at the page size the book
// declares (6 x 9 in) to build/kosmos-book.pdf, with docs/bookcover.html's
// front as its first page and its back as its last.
//
//     python3 tools/book_print.py && node tools/book_pdf.mjs
//     COVER=4 node tools/book_pdf.mjs      (docs/bookcover-4.html's)
//
// Chrome's own --print-to-pdf prints when the page has loaded, which is
// before Paged.js has laid out a single page, so this drives Chrome over
// its DevTools protocol instead: open the page, wait until Paged.js says it
// has finished (window.bookPages, set by the page's PagedConfig), then
// print. Node's own WebSocket and fetch are all it needs.
//
// Diego, 29 November 2026: "send me the print version as pdf".

import { spawn } from "node:child_process";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const OUT = process.argv[2] || join(ROOT, "build", "kosmos-book.pdf");
// Which cover: docs/bookcover.html, or one of the others by its number
// (COVER=3 for docs/bookcover-3.html; docs/bookcovers.html shows them all).
const COVER = process.env.COVER && process.env.COVER !== "1"
  ? `docs/bookcover-${process.env.COVER}.html` : "docs/bookcover.html";
const CHROME = process.env.CHROME ||
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const HTTP = 8791, DEBUG = 9391;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function until(what, fn, seconds) {
  for (let i = 0; i < seconds * 4; i++) {
    const v = await fn().catch(() => undefined);
    if (v) return v;
    await sleep(250);
  }
  throw new Error(`gave up waiting for ${what} after ${seconds} s`);
}

const server = spawn("python3", ["-m", "http.server", String(HTTP), "--bind", "127.0.0.1",
                                 "--directory", ROOT], { stdio: "ignore" });
const profile = mkdtempSync(join(tmpdir(), "kosmos-book-"));
const chrome = spawn(CHROME, ["--headless=new", "--disable-gpu", "--no-first-run",
  "--no-default-browser-check", `--user-data-dir=${profile}`,
  `--remote-debugging-port=${DEBUG}`, "about:blank"], { stdio: "ignore" });

let ws;
try {
  await until("the server", () => fetch(`http://127.0.0.1:${HTTP}/build/book-print.html`)
    .then((r) => r.ok), 20);
  const target = await until("Chrome", () =>
    fetch(`http://127.0.0.1:${DEBUG}/json/new?about:blank`, { method: "PUT" })
      .then((r) => r.json()), 30);

  ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((ok, no) => { ws.onopen = ok; ws.onerror = no; });
  let next = 1;
  const waiting = new Map();
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && waiting.has(m.id)) {
      const { ok, no } = waiting.get(m.id);
      waiting.delete(m.id);
      m.error ? no(new Error(m.error.message)) : ok(m.result);
    }
  };
  const send = (method, params = {}) => new Promise((ok, no) => {
    const id = next++;
    waiting.set(id, { ok, no });
    ws.send(JSON.stringify({ id, method, params }));
  });
  const value = async (expr) =>
    (await send("Runtime.evaluate", { expression: expr, returnByValue: true })).result.value;

  await send("Page.enable");

  // The covers: the light one's front and back, each drawn at 300 dots an
  // inch of the book's 6 in width, for the first page and the last.
  await send("Emulation.setDeviceMetricsOverride",
             { width: 1400, height: 1200, deviceScaleFactor: 1, mobile: false });
  await send("Page.navigate", { url: `http://127.0.0.1:${HTTP}/${COVER}` });
  await until("the cover", () => value(
    "document.readyState === 'complete' && document.fonts.status === 'loaded'"), 30);
  for (const side of ["front", "back"]) {
    const box = await value(`(() => { const r = document.querySelector('section.${side}')
      .getBoundingClientRect(); return { x: r.x + scrollX, y: r.y + scrollY,
      width: r.width, height: r.height }; })()`);
    const shot = await send("Page.captureScreenshot", { format: "png",
      captureBeyondViewport: true, clip: { ...box, scale: 1800 / box.width } });
    writeFileSync(join(ROOT, "build", `cover-${side}.png`), Buffer.from(shot.data, "base64"));
    console.log(`cover-${side}.png: ${Math.round(box.width)} x ${Math.round(box.height)} css px`);
  }
  await send("Emulation.clearDeviceMetricsOverride");

  await send("Page.navigate", { url: `http://127.0.0.1:${HTTP}/build/book-print.html` });
  const started = Date.now();
  const pages = await until("Paged.js", () => value("window.bookPages"), 600);
  console.log(`laid out: ${pages} pages in ${((Date.now() - started) / 1000).toFixed(0)} s`);

  const { stream } = await send("Page.printToPDF", {
    preferCSSPageSize: true, printBackground: true, displayHeaderFooter: false,
    transferMode: "ReturnAsStream",
  });
  const parts = [];
  for (;;) {
    const r = await send("IO.read", { handle: stream, size: 1 << 20 });
    parts.push(Buffer.from(r.data, r.base64Encoded ? "base64" : "utf8"));
    if (r.eof) break;
  }
  await send("IO.close", { handle: stream });
  const pdf = Buffer.concat(parts);
  writeFileSync(OUT, pdf);
  console.log(`${OUT}: ${(pdf.length / 1048576).toFixed(1)} MB`);
} finally {
  try { ws && ws.close(); } catch {}
  chrome.kill();
  server.kill();
  await sleep(500);
  rmSync(profile, { recursive: true, force: true });
}
