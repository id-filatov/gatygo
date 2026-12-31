#!/usr/bin/env node
// What the pages do with the router's answers: methods of the views, run alone on made-up ones.
//   node tools/check-page-answers.mjs   -> "N passed, M failed", exit 1 on a failure
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const views = join(dirname(fileURLToPath(import.meta.url)), '../luci-app-gatygo/htdocs/luci-static/resources/view/gatygo');
let pass = 0, fail = 0;
const check = (want, got, what) => {
	if (want === got) pass++;
	else { fail++; console.error(`FAIL: ${what}\n  expected: ${want}\n  actual:   ${got}`); }
};
const L = { bind: (f, self) => f.bind(self), resolveDefault: (p, d) => Promise.resolve(p).catch(() => d) };

// the method NAME of FILE as a function, with the globals GIVEN
const method = (file, name, given) => {
	const js = readFileSync(join(views, file), 'utf8'), start = js.indexOf(`\n\t${name}: function(`);
	const body = js.slice(start + name.length + 4, js.indexOf('\n\t},', start) + 3);
	return new Function(...Object.keys(given), `return ${body};`)(...Object.values(given));
};

// main.js: the notice that the router's DNS is not back goes with the first answer asked for after it came
{
	let answer, gone = 0;
	const view = { toUpgrade: () => false, syncCheck() {}, syncPing() {}, repaint() {},
		refresh: method('main.js', 'refresh', { L, callStatus: () => new Promise((r) => { answer = r; }) }) };
	const early = view.refresh(), first = answer;
	view.dnsNote = { remove() { gone++; } };
	first({ dns_left: false });
	await early;
	check(0, gone, 'an answer asked for before the notice leaves it');
	for (const [left, want] of [[true, 0], [false, 1]]) {
		const poll = view.refresh();
		answer({ dns_left: left });
		await poll;
		check(want, gone, `the notice, dns_left ${left}`);
	}
}

// main.js: a connect that did not start, by its cause
const full = 'The router’s flash memory is probably full. Remove packages you do not need and try again.', _ = (s) => s;
for (const [code, want] of [['no_room', full], ['failed', 'gatygo could not set up the connection.'], ['no_memory', 'The router ran out of memory. Reboot the router and try again.']]) {
	const view = { panel: { querySelector: () => ({ value: 'https://panel.example.com/s' }) }, repaint() {}, run: (kind, promise) => promise,
		handleConnect: method('main.js', 'handleConnect', { L, _, window: { setTimeout: (f) => f() }, callConnect: async () => ({ started: false, code }) }) };
	await view.handleConnect({ preventDefault() {} });
	check(want, view.urlError, `connect: ${code}`);
}

// advanced.js: a restore or a delete that failed
{
	const js = readFileSync(join(views, 'advanced.js'), 'utf8'), start = js.indexOf('function noRoom(');
	const why = (start < 0) ? () => 'not found' : new Function('_', js.slice(start, js.indexOf('\n}', start) + 2) + '\nreturn whyFailed;')(_);
	for (const [r, want] of [[{ code: 'no_room' }, full], [{ message: 'the VPN could not be stopped' }, 'the VPN could not be stopped'], [null, '']])
		check(want, why(r), `why: ${JSON.stringify(r)}`);
}

// advanced.js: Save & Apply asks for the room on the flash once the changes are in RAM; without it nothing is applied
const failed = (given) => method('advanced.js', 'failed', given);
for (const [what, room, want] of [['room', async () => ({ room: true }), 'saved asked:s1 applied:true'], ['none', async () => ({ room: false }), 'saved asked:s1 note:' + full],
	['no such method', async () => { throw new Error('-32000'); }, 'saved asked:s1 applied:true'], ['an odd answer', async () => ({}), 'saved asked:s1 applied:true']]) {
	const log = [], ui = { changes: { apply: (checked) => log.push(`applied:${checked}`) }, addNotification: (t, node) => log.push(`note:${node}`) };
	const view = { failed: failed({ ui, E: (tag, attrs, text) => String(text) }), checkFields: () => true, handleSave: async () => { log.push('saved'); },
		handleSaveApply: method('advanced.js', 'handleSaveApply', { L, _, ui, E: (tag, text) => String(text), noRoom: () => full,
			rpc: { getSessionID: () => 's1' }, callRoom: (id) => { log.push(`asked:${id}`); return room(); } }) };
	await view.handleSaveApply(null, '0');
	check(want, log.join(' '), `Save & Apply: ${what}`);
}

// advanced.js: one red notice of a refusal at a time, none after a success
{
	const shown = [], view = { failed: failed({ E: (tag, attrs, text) => String(text), ui: { addNotification: (t, text) => {
		shown.push(text);
		return { remove: () => shown.splice(shown.indexOf(text), 1) };
	} } }) };
	view.failed('apps', 'one'); view.failed('apps', 'two');
	check('two', shown.join(), 'the second takes the place of the first');
	view.failed('apps'); view.failed('apps');
	check('', shown.join(), 'a success takes it off');
	view.failed('save', 'rules'); view.failed('apps', 'allow'); view.failed('apps');
	check('rules', shown.join(), 'a success of Allow leaves the refusal of Save & Apply');
	view.failed('save');
	check('', shown.join(), 'a success of Save & Apply takes it off');
}

// main.js: the first download came and did not fit
{
	const view = { link: '' }, E = (...a) => a;
	view.renderSetup = method('main.js', 'renderSetup', { _, E, ui: { createHandlerFn() {} }, coreText() {}, hwidText() {} });
	for (const [text, want] of [['', full], ['no_memory', 'The router ran out of memory. Reboot the router and try again.']])
		check(true, JSON.stringify(view.renderSetup({ configured: true, last_update: { result: 'error', code: 'write_failed', text } })).includes(want), `setup: write_failed ${text}`);
}

console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
