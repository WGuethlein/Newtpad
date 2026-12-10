// Capture Obsidian reference dumps for the preview parity suite (HANDOFF 6dr).
//
//   node tools/obsidian-ref/refresh.mjs [--only name[,name]] [--configs dark-r700,light-r700]
//        [--port 9333] [--vault <scratch vault>] [--png <dir>] [--accept-version]
//
// For every fixture in tools/obsidian-ref/fixtures/*.md: copy it into the SCRATCH
// vault's `parity/` folder, open it in reading view in the ISOLATED test Obsidian
// (found by its debug port, never by process name), fix the viewport through CDP
// (Emulation.setDeviceMetricsOverride, VIEW_W x VIEW_H at device scale 1), wait for
// the render to settle, and write
//   tools/obsidian-ref/ref/<config>/<fixture>.json   (checked in; deterministic)
//   <png dir>/<config>/<fixture>.png                 (scratch only, never committed)
//
// Rules (owner, 2026-12-09; README.md beside this file has the full text): only the
// isolated instance is driven; the owner's real Obsidian, its config under
// %APPDATA%\obsidian and his vault "Main" are never read, written or opened; no real
// input is ever synthesised (the self-check below fails the tool if this directory's
// scripts contain an Input-domain CDP call).
//
// Node 24, no dependencies (global fetch and WebSocket).
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
export const VIEW_W = 1280, VIEW_H = 4000;

// --- self-check -------------------------------------------------------------------
{
	const banned = ['Input' + '.dispatch', 'Input' + '.insertText', 'AppData\\\\Roaming\\\\obsidian', '%APPDATA%\\\\' + 'obsidian\\\\'];
	for (const f of fs.readdirSync(HERE).filter(f => f.endsWith('.mjs'))) {
		const s = fs.readFileSync(path.join(HERE, f), 'utf8');
		for (const b of banned) if (s.includes(b)) { console.error(`self-check: ${f} contains ${JSON.stringify(b)}; refusing`); process.exit(4); }
	}
}

const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : d; };
const flag = k => argv.includes(k);
const PORT = opt('--port', '9333');
const VAULT = opt('--vault', 'C:\\Users\\Wyatt\\AppData\\Local\\Temp\\newtpad-audit\\obsidian\\vault');
const FIX = opt('--fixtures', path.join(HERE, 'fixtures'));
const OUT = opt('--out', path.join(HERE, 'ref'));
const PNG = opt('--png', path.join(process.env.TEMP || '.', 'newtpad-obsidian-ref', 'png'));
const CONFIGS = opt('--configs', 'dark-r700,light-r700').split(',');
const ONLY = opt('--only', '') ? opt('--only', '').split(',') : null;

if (path.resolve(VAULT).toLowerCase().includes('\\roaming\\obsidian') || !/newtpad|temp/i.test(VAULT)) {
	console.error(`refusing vault ${VAULT}: fixtures go only into the scratch vault`); process.exit(4);
}

// --- CDP ------------------------------------------------------------------------
let targets;
try { targets = await (await fetch(`http://127.0.0.1:${PORT}/json`)).json(); }
catch (e) { console.error(`no isolated Obsidian on 127.0.0.1:${PORT} (${e.message}). Launch it with README.md's command.`); process.exit(3); }
const page = targets.find(t => t.type === 'page' && /^app:\/\/obsidian/.test(t.url)) || targets.find(t => t.type === 'page');
if (!page) { console.error('no page target'); process.exit(3); }
const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((r, j) => { ws.addEventListener('open', r, { once: true }); ws.addEventListener('error', j, { once: true }); });
let seq = 0; const pending = new Map();
ws.addEventListener('message', ev => { const m = JSON.parse(ev.data); if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); } });
const send = (method, params = {}) => new Promise((res, rej) => { const i = ++seq; pending.set(i, m => m.error ? rej(new Error(method + ': ' + JSON.stringify(m.error))) : res(m.result)); ws.send(JSON.stringify({ id: i, method, params })); });
const evalJs = async (expr) => {
	const r = await send('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true });
	if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails).slice(0, 800));
	return r.result.value;
};

// --- the open vault must BE the scratch vault, before any write -----------------------
// Whatever answers on the port is trusted for nothing: it could be another Obsidian
// started with a debug port on a real vault. Every write below -- the fixture copies,
// setConfig, changeTheme -- happens only after the vault it has open is proven to be
// VAULT (2026-12-10 review, finding 4). Read-only: one property read.
{
	const norm = p => path.resolve(String(p || '')).replace(/[\\/]+$/, '').toLowerCase();
	let open = '';
	try { open = await evalJs(`app && app.vault && app.vault.adapter ? app.vault.adapter.basePath : ''`); }
	catch (e) { open = ''; }
	if (!open || norm(open) !== norm(VAULT)) {
		console.error(`refusing: the Obsidian on 127.0.0.1:${PORT} has ${JSON.stringify(open || '(no vault)')} open, not the scratch vault ${JSON.stringify(VAULT)}; nothing was written`);
		ws.close(); process.exit(4);
	}
}

// --- deterministic JSON: sorted keys, one node per line --------------------------
const sortKeys = v => Array.isArray(v) ? v.map(sortKeys) : (v && typeof v === 'object') ? Object.fromEntries(Object.keys(v).sort().map(k => [k, sortKeys(v[k])])) : v;
export function writeDump(file, dump) {
	// Each distinct computed style once, in head.styles; a node carries its index.
	// compare.py's load() expands it back. Cuts a reference to roughly a third.
	const styles = [], index = new Map();
	const nodes = dump.nodes.map(n => {
		if (!n.css) return n;
		const key = JSON.stringify(sortKeys(n.css));
		if (!index.has(key)) { index.set(key, styles.length); styles.push(sortKeys(n.css)); }
		const { css, ...rest } = n;
		return { ...rest, s: index.get(key) };
	});
	const { nodes: _drop, ...head } = dump;
	// ...and each style as its DIFFERENCE from the sizer's own computed style, which
	// is what most keys of most nodes equal (the long font-family list above all).
	const base = sortKeys(dump.sizerCss || {});
	head.styles = styles.map(st => Object.fromEntries(Object.entries(st).filter(([k, v]) => base[k] !== v)));
	head.styleBase = 'sizerCss';
	const lines = ['{"head":' + JSON.stringify(sortKeys(head)) + ',', '"nodes":['];
	nodes.forEach((n, i) => lines.push(JSON.stringify(sortKeys(n)) + (i + 1 < nodes.length ? ',' : '')));
	lines.push(']}', '');
	fs.mkdirSync(path.dirname(file), { recursive: true });
	fs.writeFileSync(file, lines.join('\n'));
}

// --- the in-page dumper -------------------------------------------------------------
// Flat pre-order list of nodes under the sizer: {d: depth, tag, cls, r: [x,y,w,h]
// relative to the sizer's top-left, css{}, font?, text?, lines?: [[x,y,w,h,firstChar]...]}.
// Text nodes become {tag:'#text', text, lines}. Dropped: chrome nodes (IGNORE), and
// anything display:none or zero-size with no sized descendants.
const DUMPER = String.raw`(async (rel) => {
	const f = app.vault.getAbstractFileByPath(rel);
	if (!f) return { err: 'no file ' + rel };
	const leaf = app.workspace.getLeaf(false);
	await leaf.openFile(f, { state: { mode: 'preview' } });
	const view = leaf.view;
	await document.fonts.ready;
	const settle = () => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
	for (let i = 0; i < 40; i++) {
		await settle(); await new Promise(r => setTimeout(r, 50));
		const pending = view.containerEl.querySelectorAll('pre code[class*=language-]:not(.is-loaded)').length;
		// Images decode and embeds transclude asynchronously: a dump taken before an
		// <img> completes measures it at 0x0 (batch 4).
		const imgs = [...view.containerEl.querySelectorAll('img')].filter(im => !im.complete).length;
		if (i > 6 && pending === 0 && imgs === 0) break;
	}
	const root = view.containerEl.querySelector('.markdown-reading-view .markdown-preview-view') || view.containerEl.querySelector('.markdown-preview-view');
	const sizer = root.querySelector('.markdown-preview-sizer');
	const sr = sizer.getBoundingClientRect();
	const R = v => Math.round(v * 10) / 10;
	const rect = r => [R(r.x - sr.x), R(r.y - sr.y), R(r.width), R(r.height)];
	const KEYS = ['font-family','font-size','font-weight','font-style','line-height','color','background-color','margin-top','margin-bottom','padding-left','padding-right','padding-top','padding-bottom','border-left-width','border-left-color','border-left-style','text-align','text-decoration-line','border-radius','opacity','list-style-type','width','display'];
	const css = el => { const s = getComputedStyle(el); const o = {}; for (const k of KEYS) o[k] = s.getPropertyValue(k); return o; };
	const IGNORE = /(^|\s)(mod-header|inline-title|markdown-preview-pusher|mod-footer|collapse-indicator|copy-code-button|heading-collapse-indicator|list-collapse-indicator|embedded-backlinks|frontmatter-container)(\s|$)/;
	const out = [];
	let npid = 0;
	const textLines = node => {
		const rg = document.createRange(); rg.selectNodeContents(node);
		const rs = [...rg.getClientRects()].filter(r => r.width > 0 && r.height > 0);
		// One entry per line box: merge rects whose vertical centres agree.
		const lines = [];
		for (const r of rs) {
			const cy = r.y + r.height / 2;
			const l = lines.find(l => Math.abs((l.y + l.h / 2) - cy) < 2);
			if (l) { const x1 = Math.max(l.x + l.w, r.x + r.width); l.x = Math.min(l.x, r.x); l.w = x1 - l.x; l.y = Math.min(l.y, r.y); l.h = Math.max(l.h, r.height); }
			else lines.push({ x: r.x, y: r.y, w: r.width, h: r.height });
		}
		// The first character of each line box, by caret probing at its left edge.
		const t = node.textContent;
		return lines.map(l => {
			let ch = '';
			for (let i = 0; i < t.length; i++) {
				const r2 = document.createRange(); r2.setStart(node, i); r2.setEnd(node, i + 1);
				const b = r2.getBoundingClientRect();
				if (b.width > 0 && Math.abs((b.y + b.height / 2) - (l.y + l.h / 2)) < 2) { ch = t[i]; break; }
			}
			return [R(l.x - sr.x), R(l.y - sr.y), R(l.w), R(l.h), ch];
		});
	};
	const walkOne = (c, d) => {
		const cls = typeof c.className === 'string' ? c.className.split(/\s+/).filter(Boolean).sort().join(' ') : '';
		const node = { d, tag: c.tagName.toLowerCase(), cls, r: rect(c.getBoundingClientRect()), css: css(c), npid: ++npid };
		c.setAttribute('data-npid', String(npid));
		out.push(node);
		walk(c, d + 1);
	};
	const walk = (el, d) => {
		for (const c of el.childNodes) {
			if (c.nodeType === 3) {
				if (!c.textContent.length) continue;
				const lines = textLines(c);
				if (!lines.length) continue;
				out.push({ d, tag: '#text', text: c.textContent, lines });
				continue;
			}
			if (c.nodeType !== 1) continue;
			const cls = typeof c.className === 'string' ? c.className.split(/\s+/).filter(Boolean).sort().join(' ') : '';
			// The properties panel (front matter) lives INSIDE the ignored mod-header
			// (batch 4, P7): keep a non-empty .metadata-container, drop the rest.
			if (/(^|\s)mod-header(\s|$)/.test(cls)) {
				for (const mc of c.querySelectorAll(':scope > .metadata-container')) {
					const mr = mc.getBoundingClientRect();
					if (mr.height > 0 && getComputedStyle(mc).display !== 'none') walkOne(mc, d);
				}
				continue;
			}
			if (IGNORE.test(' ' + cls + ' ')) continue;
			const s = getComputedStyle(c);
			if (s.display === 'none') continue;
			const r = c.getBoundingClientRect();
			const tag = c.tagName.toLowerCase();
			if ((r.width <= 0 || r.height <= 0) && !c.querySelector('*')) {
				if (!(tag === 'br')) continue;
			}
			// Unwrap Obsidian's section wrappers (div.el-p, div.el-ul, ...) but keep
			// their source line range on the first child.
			const isSection = c.parentElement === sizer && /(^|\s)el-/.test(cls);
			if (isSection) {
				const before = out.length;
				walk(c, d);
				const sec = (view.previewMode && view.previewMode.renderer && view.previewMode.renderer.sections || []).find(x => x.el === c);
				if (sec && out[before]) out[before].line = [sec.lineStart, sec.lineEnd];
				continue;
			}
			const node = { d, tag, cls, r: rect(r), css: css(c), npid: ++npid };
			c.setAttribute('data-npid', String(npid));
			out.push(node);
			if (tag !== 'svg') walk(c, d + 1);
		}
	};
	walk(sizer, 0);
	const body = getComputedStyle(document.body);
	const VARS = ['--text-normal','--text-muted','--text-faint','--text-accent','--text-accent-hover','--interactive-accent','--text-highlight-bg','--background-primary','--background-primary-alt','--background-secondary','--code-normal','--code-background','--blockquote-border-color','--hr-color','--list-marker-color','--checkbox-color','--tag-color','--link-color','--link-external-color','--h1-color','--h2-color','--bold-color','--italic-color','--checklist-done-color'];
	// Resolved to the same rgb() form computed colours take, so the comparer can map
	// an element's colour back to the variable (the ROLE) it was drawn in.
	const probe = document.createElement('div'); document.body.appendChild(probe);
	const vars = {};
	for (const v of VARS) { probe.style.color = ''; probe.style.color = 'var(' + v + ')'; vars[v] = body.getPropertyValue(v).trim() ? getComputedStyle(probe).color : ''; }
	probe.remove();
	const secs = (view.previewMode && view.previewMode.renderer && view.previewMode.renderer.sections || []).length;
	return { version: document.title.replace(/^.* - /, ''), electron: process.versions.electron, chrome: process.versions.chrome,
		theme: document.body.classList.contains('theme-dark') ? 'dark' : 'light', mode: view.getMode ? view.getMode() : '?',
		viewport: [innerWidth, innerHeight], dpr: devicePixelRatio,
		readable: document.body.classList.contains('is-readable-line-width') || !!root.classList.contains('is-readable-line-width'),
		sizer: [R(sr.x), R(sr.y), R(sr.width), R(sr.height)], sizerCss: css(sizer), vars, sections: secs, nodes: out };
})`;

// Resolved platform font for every node that directly holds text.
async function platformFonts(dump) {
	await send('DOM.enable'); await send('CSS.enable');
	const doc = await send('DOM.getDocument', { depth: 0 });
	const q = await send('DOM.querySelectorAll', { nodeId: doc.root.nodeId, selector: '[data-npid]' });
	const byNp = new Map();
	for (const id of q.nodeIds) {
		const a = await send('DOM.getAttributes', { nodeId: id });
		const i = a.attributes.indexOf('data-npid');
		if (i >= 0) byNp.set(Number(a.attributes[i + 1]), id);
	}
	for (let k = 0; k < dump.nodes.length; k++) {
		const n = dump.nodes[k];
		if (n.tag === '#text' || !n.npid) continue;
		const next = dump.nodes[k + 1];
		if (!(next && next.tag === '#text' && next.d === n.d + 1)) continue;
		const id = byNp.get(n.npid); if (!id) continue;
		try {
			const pf = await send('CSS.getPlatformFontsForNode', { nodeId: id });
			n.font = pf.fonts.slice().sort((a, b) => b.glyphCount - a.glyphCount).map(f => f.familyName)[0] || '';
		} catch { /* a node can vanish between the dump and the query */ }
	}
	await evalJs(`document.querySelectorAll('[data-npid]').forEach(e => e.removeAttribute('data-npid'))`);
	for (const n of dump.nodes) delete n.npid;
}

// --- main --------------------------------------------------------------------------
const fixtures = fs.readdirSync(FIX).filter(f => f.endsWith('.md')).sort().filter(f => !ONLY || ONLY.includes(f.replace(/\.md$/, '')));
fs.mkdirSync(path.join(VAULT, 'parity'), { recursive: true });
for (const f of fixtures) fs.copyFileSync(path.join(FIX, f), path.join(VAULT, 'parity', f));
// The images the image fixtures embed (batch 4) go beside them: always, so a run
// with --only still finds them.
for (const f of fs.readdirSync(FIX).filter(f => /\.(png|jpe?g|gif|bmp|webp)$/i.test(f))) fs.copyFileSync(path.join(FIX, f), path.join(VAULT, 'parity', f));

const state0 = await evalJs(`({ theme: app.getTheme ? app.getTheme() : (app.vault.getConfig('theme') || 'obsidian'),
	readable: app.vault.getConfig('readableLineLength'), inline: app.vault.getConfig('showInlineTitle'),
	strict: app.vault.getConfig('strictLineBreaks'), version: document.title })`);
const versionFile = path.join(OUT, 'VERSION');
const version = (await evalJs(`(async()=>{ try { return require('electron').ipcRenderer.sendSync('version') } catch(e) { return '' } })()`)) || '';
const pinned = fs.existsSync(versionFile) ? fs.readFileSync(versionFile, 'utf8').trim() : '';
if (pinned && version && pinned !== version && !flag('--accept-version')) {
	console.error(`Obsidian is ${version}, references were captured on ${pinned}; pass --accept-version to rewrite them all`); process.exit(5);
}
fs.mkdirSync(OUT, { recursive: true });
if (version) fs.writeFileSync(versionFile, version + '\n');

// Wait until the vault has indexed the copied files.
for (let i = 0; i < 50; i++) {
	const missing = await evalJs(`${JSON.stringify(fixtures)}.filter(f => !app.vault.getAbstractFileByPath('parity/' + f)).length`);
	if (!missing) break;
	await new Promise(r => setTimeout(r, 200));
}

await evalJs(`(async () => { app.vault.setConfig('showInlineTitle', false); app.vault.setConfig('strictLineBreaks', false);
	try { app.workspace.leftSplit.collapse(); app.workspace.rightSplit.collapse(); } catch (e) {} })()`);
// Obsidian's own zoom (Ctrl+=/-, persisted per user-data-dir) scales CSS pixels
// under the emulated viewport -- it showed up as dpr 0.913 at zoom level -0.5. Pin it
// to 1 for the capture and put it back afterwards.
const zoom0 = await evalJs(`require('electron').webFrame.getZoomFactor()`);
await evalJs(`require('electron').webFrame.setZoomFactor(1)`);
await send('Emulation.setDeviceMetricsOverride', { width: VIEW_W, height: VIEW_H, deviceScaleFactor: 1, mobile: false });
let failures = 0;
try {
	for (const cfg of CONFIGS) {
		const [theme, width] = cfg.split('-');
		await evalJs(`(async () => { app.changeTheme ? app.changeTheme(${JSON.stringify(theme === 'dark' ? 'obsidian' : 'moonstone')}) : app.setTheme(${JSON.stringify(theme === 'dark' ? 'obsidian' : 'moonstone')});
			app.vault.setConfig('readableLineLength', ${width === 'r700'}); app.workspace.updateOptions && app.workspace.updateOptions();
			await new Promise(r => setTimeout(r, 300)); })()`);
		for (const f of fixtures) {
			const name = f.replace(/\.md$/, '');
			const dump = await evalJs(`${DUMPER}(${JSON.stringify('parity/' + f)})`);
			if (dump.err) { console.error(`${cfg}/${name}: ${dump.err}`); failures++; continue; }
			const bad = [];
			if (dump.viewport[0] !== VIEW_W || dump.viewport[1] !== VIEW_H || dump.dpr !== 1) bad.push(`viewport ${dump.viewport} dpr ${dump.dpr}`);
			if (dump.theme !== theme) bad.push(`theme ${dump.theme}`);
			if (width === 'r700' && Math.abs(dump.sizer[2] - 700) > 0.5) bad.push(`sizer width ${dump.sizer[2]}`);
			if (bad.length) { console.error(`${cfg}/${name}: assertion failed: ${bad.join('; ')}`); failures++; continue; }
			await platformFonts(dump);
			dump.fixture = name; dump.config = cfg; dump.obsidian = version;
			writeDump(path.join(OUT, cfg, name + '.json'), dump);
			const [sx, sy, sw, sh] = dump.sizer;
			const shot = await send('Page.captureScreenshot', { format: 'png', clip: { x: Math.max(0, sx - 20), y: Math.max(0, sy - 10), width: sw + 40, height: Math.min(sh + 20, VIEW_H - sy), scale: 1 } });
			fs.mkdirSync(path.join(PNG, cfg), { recursive: true });
			fs.writeFileSync(path.join(PNG, cfg, name + '.png'), Buffer.from(shot.data, 'base64'));
			console.log(`${cfg}/${name}: ${dump.nodes.length} nodes, sizer ${dump.sizer.join(',')}, ${dump.sections} sections`);
		}
	}
} finally {
	await send('Emulation.clearDeviceMetricsOverride');
	await evalJs(`require('electron').webFrame.setZoomFactor(${zoom0})`).catch(() => {});
	await evalJs(`(async () => { app.changeTheme ? app.changeTheme(${JSON.stringify(state0.theme)}) : 0; app.vault.setConfig('readableLineLength', ${JSON.stringify(state0.readable)}); })()`).catch(() => {});
	ws.close();
}
process.exit(failures ? 1 : 0);
