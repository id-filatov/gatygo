#!/usr/bin/env node
// The page reads an address the way the daemon does (gatygo/files/lib/addr.sh): run normAddr from
// advanced.js on the cases of tests/unit/test_addr.sh, plus the links only the page shortens.
//   node tools/check-page-addr.mjs   -> "N passed, M failed", exit 1 on a failure
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const js = readFileSync(join(root, 'luci-app-gatygo/htdocs/luci-static/resources/view/gatygo/advanced.js'), 'utf8');
const sh = readFileSync(join(root, 'tests/unit/test_addr.sh'), 'utf8');

let pass = 0, fail = 0;
const check = (want, got, what) => {
	if (want === got) pass++;
	else { fail++; console.error(`FAIL: ${what}\n  expected: ${want}\n  actual:   ${got}`); }
};

// the function alone: from its first line to the first "}" at the start of a line
const start = js.indexOf('function normAddr(');
let normAddr = null;
if (start < 0) check('normAddr in advanced.js', 'not found', 'normAddr is defined');
else {
	const end = js.indexOf('\n}', start);
	normAddr = new Function(js.slice(start, end + 2) + '\nreturn normAddr;')();
}

// the valid cases: the heredoc of "norm:" lines
const table = sh.slice(sh.indexOf("<<'EOF'\n") + 8, sh.indexOf('\nEOF\n'));
const good = table.split('\n').map((l) => l.trim().split(/\s+/));
// the invalid ones: the words of "for bad in ...; do", shell quoting and line continuations
const words = sh.slice(sh.indexOf('for bad in') + 10, sh.indexOf('; do', sh.indexOf('for bad in'))).replace(/\\\n/g, ' ');
const bad = [];
for (const m of words.matchAll(/'([^']*)'|(\S+)/g)) bad.push(m[1] ?? m[2]);
check(true, good.length > 10 && bad.length > 10, 'the cases are read from test_addr.sh');

const links = [
	['https://203.0.113.5:8443/x', '203.0.113.5'],
	['http://[2001:DB8::1]/', '2001:db8::1'],
	[' 203.0.113.7/24 ', '203.0.113.0/24'],
];
// a link's host is read as typed: no URL parser reading 010 as octal or 1.2.3 as 1.2.0.3
const badLinks = ['http://010.1.1.1/', 'http://1.2.3/', 'http://0x7f.0.0.1/', 'https://example.com/'];

if (normAddr) {
	for (const [i, w] of [...good, ...links]) check(w, normAddr(i), `norm: '${i}'`);
	// the page trims what is typed ('1.2.3.4 ' is fine there), the daemon gets it trimmed
	for (const b of [...bad.filter((b) => b.trim() === b), ...badLinks]) check(null, normAddr(b), `not an address: '${b}'`);
}
// a MAC the page saves for a device that goes direct, the way gatygo/files/lib/devices.sh reads it:
// the table and the bad cases of tests/unit/test_devices.sh (its first heredoc and `for bad in`)
const dsh = readFileSync(join(root, 'tests/unit/test_devices.sh'), 'utf8');
const mstart = js.indexOf('function normMac(');
let normMac = null;
if (mstart < 0) check('normMac in advanced.js', 'not found', 'normMac is defined');
else normMac = new Function(js.slice(mstart, js.indexOf('\n}', mstart) + 2) + '\nreturn normMac;')();
const mtable = dsh.slice(dsh.indexOf("<<'EOF'\n") + 8, dsh.indexOf('\nEOF\n'));
const mgood = mtable.split('\n').map((l) => l.trim().split(/\s+/));
const mwords = dsh.slice(dsh.indexOf('for bad in') + 10, dsh.indexOf('; do', dsh.indexOf('for bad in'))).replace(/\\\n/g, ' ');
const mbad = [];
for (const m of mwords.matchAll(/'([^']*)'|(\S+)/g)) mbad.push(m[1] ?? m[2]);
check(true, mgood.length > 8 && mbad.length > 10, 'the MAC cases are read from test_devices.sh');
if (normMac) {
	for (const [i, w] of mgood) check(w, normMac(i), `mac: '${i}'`);
	// the page trims what is typed, the daemon gets it trimmed
	for (const b of mbad.filter((b) => b.trim() === b)) check(null, normMac(b), `not a MAC: '${b}'`);
}

// what Add saves for a device chosen in the list or a MAC or an address typed (deviceRec)
const fn = (name) => {
	const i = js.indexOf(`function ${name}(`);
	return i < 0 ? '' : js.slice(i, js.indexOf('\n}', i) + 2) + '\n';
};
const rstart = js.indexOf('function deviceRec(');
if (rstart < 0) check('deviceRec in advanced.js', 'not found', 'deviceRec is defined');
else {
	const deviceRec = new Function(['normAddr', 'normMac', 'deviceIp', 'deviceKey', 'deviceRec'].map(fn).join('') + 'return deviceRec;')();
	const devices = [
		{ mac: '8c:79:f5:1a:22:0b', ip: '192.168.1.140', name: 'Samsung-TV', shared: false },
		{ mac: '00:11:22:33:44:55', ip: '192.168.1.30', name: '', shared: true },
		{ mac: '00:11:22:33:44:55', ip: '192.168.1.31', name: 'tv-behind-repeater', shared: true, lease_mac: '00:aa:00:00:00:31' },
	];
	const rec = (v) => JSON.stringify(deviceRec(v, devices));
	for (const [v, want, what] of [
		['8c:79:f5:1a:22:0b', { mac: '8c:79:f5:1a:22:0b', ip: '192.168.1.140', name: 'Samsung-TV' }, 'chosen: by its MAC'],
		['192.168.1.31', { ip: '192.168.1.31', name: 'tv-behind-repeater' }, 'chosen behind a repeater: by its address'],
		['8C-79-F5-1A-22-0B', { mac: '8c:79:f5:1a:22:0b', ip: '192.168.1.140', name: 'Samsung-TV' }, 'a MAC typed: the router\'s name for it'],
		['192.168.1.140', { mac: '8c:79:f5:1a:22:0b', ip: '192.168.1.140', name: 'Samsung-TV' }, 'an address typed of a device known: by its MAC'],
		['00:AA:00:00:00:31', { ip: '192.168.1.31', name: 'tv-behind-repeater' }, 'a MAC typed of a device behind a repeater: by the address of its lease'],
		['aa-bb-cc-00-11-22', { mac: 'aa:bb:cc:00:11:22' }, 'a MAC typed the router does not know'],
		['192.168.1.99', { ip: '192.168.1.99' }, 'an address typed the router does not know'],
	]) check(JSON.stringify(want), rec(v), `add: ${what}`);
	check('null', rec('3c:22'), 'add: neither a MAC nor an address');
}

// the section the page opens with: the one remembered in the tab, else Subscription
const kstart = js.indexOf('var SECTION_KEYS =');
if (kstart < 0 || js.indexOf('function sectionKey(') < 0) check('sectionKey in advanced.js', 'not found', 'sectionKey is defined');
else {
	const keys = js.slice(kstart, js.indexOf('\n', kstart) + 1);
	const sectionKey = new Function(keys + fn('sectionKey') + 'return sectionKey;')();
	for (const k of ['subscription', 'rules', 'devices', 'log', 'advanced']) check(k, sectionKey(k), `section: ${k}`);
	// 'crash': a section of an earlier page, remembered in the tab
	for (const bad of [null, '', 'nodes', 'settings', 'Rules', '__proto__', 'crash']) check('subscription', sectionKey(bad), `section: '${bad}' falls back`);
}

// a count the page accepts for the connection caps: empty (the default), or a whole number in range
if (js.indexOf('function wholeIn(') < 0) check('wholeIn in advanced.js', 'not found', 'wholeIn is defined');
else {
	const wholeIn = new Function(fn('wholeIn') + 'return wholeIn;')();
	// a leading zero is no count to the daemon (lib/config.sh gatygo_cfg_count): it would take its default
	for (const [v, want] of [['', true], ['1', true], ['600', true], ['65535', true], ['0', false], ['65536', false], ['-1', false], ['1.5', false], ['1e3', false], [' 600', false], ['600 ', false], ['abc', false], ['0500', false], ['01', false]])
		check(want, wholeIn(v, 1, 65535), `wholeIn: '${v}'`);
}
// the resolver outside the tunnel as typed: empty, or one host's IPv4 address exactly as the daemon
// reads it (lib/dns.sh, addr.sh): what the page would only read after tidying it the daemon refuses
if (js.indexOf('function resolverOk(') < 0) check('resolverOk in advanced.js', 'not found', 'resolverOk is defined');
else {
	const resolverOk = new Function(['normAddr', 'deviceIp', 'resolverOk'].map(fn).join('') + 'return resolverOk;')();
	for (const [v, want] of [['', true], ['9.9.9.9', true], ['192.168.1.51', true], ['9.9.9.9 ', false], [' 9.9.9.9', false], ['9.9.9.9/32', false], ['http://9.9.9.9/', false], ['127.0.0.1', false], ['224.0.0.251', false], ['9.9.9.0/24', false], ['dns.google', false], ['2001:db8::53', false]])
		check(want, resolverOk(v), `resolverOk: '${v}'`);
}

// a line of the log in its parts: when, who, how bad, what (the page's table and its filter)
if (js.indexOf('function parseLogLine(') < 0) check('parseLogLine in advanced.js', 'not found', 'parseLogLine is defined');
else {
	const parseLogLine = new Function(fn('parseLogLine') + 'return parseLogLine;')();
	const L1 = parseLogLine('xray: 2026/12/04 11:02:05.118200 [Error] transport/internet: failed to dial');
	check('11:02:05|xray|error|transport/internet: failed to dial', [L1.time, L1.src, L1.level, L1.msg].join('|'), 'log: xray error');
	const L2 = parseLogLine('xray: 2026/12/04 10:41:13.204511 [Warning] app/observatory: timeout');
	check('warn', L2.level, 'log: xray Warning is warn');
	const L3 = parseLogLine('gatygo: 2026-12-04T10:52:40 [warn] device skipped');
	check('10:52:40|gatygo|warn|device skipped', [L3.time, L3.src, L3.level, L3.msg].join('|'), 'log: gatygo warn');
	const L4 = parseLogLine('xray: Xray 26.11.9 (Xray, Penetrates Everything.)');
	check('|xray||Xray 26.11.9 (Xray, Penetrates Everything.)', [L4.time, L4.src, L4.level, L4.msg].join('|'), 'log: a line without time and level');
	const L5 = parseLogLine('something else');
	check('|||something else', [L5.time, L5.src, L5.level, L5.msg].join('|'), 'log: a foreign line kept whole');
}

console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
