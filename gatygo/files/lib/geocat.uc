// ucode geocat.uc FILE [count | find SITE|ADDRESS] — the categories of a geosite.dat or geoip.dat,
// one a line in the file's order, in lower case; with `count`, "<name> <entries>"; with `find`, those
// that hold SITE (of a geosite.dat; lower case, ASCII) or ADDRESS (of a geoip.dat), maybe none. A
// category with a name that no setting and no record can hold is left out: xray takes the file. Exit 1,
// nothing printed: FILE is no such file, or not all of it, or (without `find`) no name is left.
//
// Both are one protobuf list: per category 0x0a, its length, then 0x0a and the name (country_code),
// then the entries (field 2: domain, cidr). The names cost a jump over each category, under a
// second for Loyalsoldier's 28 MB on a router; the entries have to be walked, half a minute there.
// `find` does not walk them: it looks for the bytes an entry must have, two seconds or so.
// Its limits, beyond what the three authors have in their files: a keyword with an attribute, or longer than
// 40 characters, is not found, nor is an entry longer than OVERLAP where two blocks meet.

let fs = require("fs");

// what a category's name is read with; what the blocks of `find` have in common
const HEAD = 256, BLOCK = 262144, OVERLAP = 4096;

// the varint of S at P: [value, the place after it], null when it is not whole
function varint(s, p) {
	let v = 0, m = 1;
	for (let i = 0; i < 5; i++, p++, m *= 128) {
		let b = ord(s, p);
		if (b == null) return null;
		v += (b & 127) * m;
		if (b < 128) return [ v, p + 1 ];
	}
	return null;
}

// the category that begins at P of S, LEFT bytes before the end of the file: {name, body, end}, the places
// after the name and after the category; name null: one to leave out. null when it is damaged.
function head(s, p, left) {
	let len = ord(s, p) == 0x0a ? varint(s, p + 1) : null;
	let name = len && ord(s, len[1]) == 0x0a ? varint(s, len[1] + 1) : null;
	if (!name || len[1] - p + len[0] > left) return null;
	let n = lc(substr(s, name[1], name[0])), body = name[1] + name[0], end = len[1] + len[0];
	if (length(n) != name[0] || body > end) return null;
	return { name: match(n, /^[a-z0-9_.!@-]+$/) ? n : null, body, end };
}

// the fields 2 of the message B from P on, null when it is damaged
function entries(b, p) {
	let n = 0;
	while (p < length(b)) {
		let tag = ord(b, p), x = varint(b, p + 1);
		if (!x) return null;
		if ((tag & 7) == 2) p = x[1] + x[0];
		else if ((tag & 7) == 0) p = x[1];
		else return null;
		if (tag == 0x12) n++;
	}
	return p == length(b) ? n : null;
}

function categories(path, count) {
	let size = fs.stat(path)?.size, f = size ? fs.open(path, "r") : null, out = [];
	if (!f) return null;
	for (let pos = 0; pos < size; ) {
		f.seek(pos);
		let h = head(f.read(HEAD), 0, size - pos);
		if (!h) return null;
		if (h.name != null) {
			let n = "";
			if (count) {
				f.seek(pos + h.body);
				// (read(0) is null)
				n = entries(h.end > h.body ? f.read(h.end - h.body) : "", 0);
				if (n == null) return null;
				n = " " + n;
			}
			push(out, h.name + n);
		}
		pos += h.end;
	}
	return out;
}

// chr() writes UTF-8 for 128 and up, hexdec() writes bytes
function bytes(list) { return hexdec(join("", map(list, (b) => sprintf("%02x", b)))); }

// [the bytes to look for, check(block, their place)] of the entries that hold the site NAME. An entry is
// 12 <length> 08 <type> 12 <length> <value>; type 1 is a regular expression, 2 a site with those below
// it, 3 a site alone; type 0, a keyword, is not written.
function needles_site(name) {
	let out = [], labels = split(name, "."), known = {};
	for (let i = 0; i < length(labels); i++) {
		let v = join(".", slice(labels, i)), full = i == 0;
		if (length(v) > 127) continue;
		push(out, [ bytes([ 0x12, length(v) ]) + v, (b, h) => {
			let t = ord(b, h - 1);
			return ord(b, h - 2) == 0x08 && (t == 2 || (full && t == 3)) &&
				(ord(b, h - 4) == 0x12 || ord(b, h - 5) == 0x12);
		} ]);
	}
	// every length costs a search: 40 is more than the lists have, and a long name stays affordable
	for (let i = 1; i <= length(name) && i <= 40; i++) {
		let n = i; // a closure holds the loop's own variable, not its value
		push(out, [ bytes([ 0x12, n + 2, 0x12, n ]), (b, h) => index(name, substr(b, h + 4, n)) >= 0 ]);
	}
	push(out, [ "\x08\x01\x12", (b, h) => {
		let n = varint(b, h + 3);
		if (!n || n[1] + n[0] > length(b)) return false;
		let re = substr(b, n[1], n[0]);
		if (!(re in known))
			try { known[re] = !!match(name, regexp(re)); }
			catch (e) { known[re] = false; }
		return known[re];
	} ]);
	return out;
}

// The same for the address IP, an array of its bytes. An entry is 12 <length> 0a <4|16> <address>
// 10 <prefix>, the bits after the prefix are 0: one needle for each different masked address of the
// short prefixes, and one with the first bits alone for all of the longer ones.
function needles_ip(ip) {
	let n = length(ip), bits = n == 4 ? 24 : 48, out = [], seen = {};
	let check = (b, h) => {
		let l = ord(b, h - 1), p = varint(b, h + n + 3);
		if (ord(b, h - 2) != 0x12 || l < n + 2 || l > n + 5) return false;
		if (l == n + 2) p = [ 0 ];
		else if (ord(b, h + n + 2) != 0x10 || !p || p[0] > n * 8) return false;
		let full = p[0] >> 3, rest = p[0] & 7;
		for (let i = 0; i < full; i++) if (ord(b, h + 2 + i) != ip[i]) return false;
		return !rest || !((ord(b, h + 2 + full) ^ ip[full]) >> (8 - rest));
	};
	for (let p = 0; p < bits; p++) {
		let m = map(ip, (b, i) => {
			let k = p - i * 8;
			return k >= 8 ? b : k <= 0 ? 0 : b & (0xff << (8 - k)) & 0xff;
		});
		// not the bytes themselves as the key: an object's key ends at a zero byte
		let key = join(",", m);
		if (!seen[key]) push(out, [ bytes([ 0x0a, n, ...m ]), check ]);
		seen[key] = true;
	}
	push(out, [ bytes([ 0x0a, n, ...slice(ip, 0, bits / 8) ]), check ]);
	return out;
}

// The file is read in blocks; index() and split(), C functions, find the needles, and only the hits are
// checked here. The blocks overlap: an entry (a few bytes shorter than OVERLAP) and the head of a category
// are whole in one of them.
function find(path, needles) {
	let size = fs.stat(path)?.size, f = size ? fs.open(path, "r") : null;
	if (!f) return null;
	// [place in the file, name] of the categories, from the one that the block begins in
	let cats = [], order = [], hit = {}, next = 0;
	for (let pos = 0; pos < size; pos += BLOCK - OVERLAP) {
		f.seek(pos);
		let b = f.read(BLOCK), len = length(b), eof = pos + len >= size, end = len;
		if (!eof && len < BLOCK) return null;
		while (length(cats) > 1 && cats[1][0] <= pos) shift(cats);
		while (next < size && next < pos + len) {
			// its name may not be whole: the next block has it
			if (!eof && next - pos + HEAD > len) { end = next - pos; break; }
			let h = head(b, next - pos, size - next);
			if (!h) return null;
			push(cats, [ next, h.name ]);
			push(order, h.name);
			next = pos + h.end;
		}
		for (let nd in needles) {
			if (index(b, nd[0]) < 0) continue;
			let parts = split(b, nd[0]), h = 0, c = 0;
			for (let i = 0; i < length(parts) - 1; i++) {
				h += length(parts[i]);
				if (h >= end) break;
				while (c + 1 < length(cats) && cats[c + 1][0] <= pos + h) c++;
				let name = cats[c][1];
				// one too near the beginning was whole in the block before
				if (name != null && !hit[name] && (h > 5 || !pos) && nd[1](b, h)) hit[name] = true;
				h += length(nd[0]);
			}
		}
		if (eof) break;
	}
	return filter(order, (n) => hit[n]);
}

let list;
if (ARGV[1] == "find") {
	let ip = iptoarr(ARGV[2]);
	// ::ffff:a.b.c.d is an IPv4 address
	if (length(ip) == 16 && join(",", slice(ip, 0, 12)) == "0,0,0,0,0,0,0,0,0,0,255,255") ip = slice(ip, 12);
	list = find(ARGV[0], ip ? needles_ip(ip) : needles_site(ARGV[2]));
	if (!list) exit(1);
}
else {
	list = categories(ARGV[0], ARGV[1] == "count");
	if (!length(list)) exit(1);
}
if (length(list)) print(join("\n", list), "\n");
