#!/usr/bin/env node
// What the pages do with an answer that comes late: methods of the views, run alone on made-up answers.
//   node tools/check-page-late.mjs   -> "N passed, M failed", exit 1 on a failure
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

console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
