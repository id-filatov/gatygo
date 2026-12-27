// ucode geocat.uc FILE [count] — the categories of a geosite.dat or geoip.dat, one a line in the
// file's order, in lower case; with `count`, "<name> <entries>". A category with a name that no
// setting and no record can hold is left out: xray takes the file. Exit 1, nothing printed: FILE is
// no such file, or not all of it, or no name is left.
//
// Both are one protobuf list: per category 0x0a, its length, then 0x0a and the name (country_code),
// then the entries (field 2: domain, cidr). The names cost a jump over each category, under a
// second for Loyalsoldier's 28 MB on a router; the entries have to be walked, half a minute there.

let fs = require("fs");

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
		let h = f.read(256), len = ord(h, 0) == 0x0a ? varint(h, 1) : null;
		let name = len && ord(h, len[1]) == 0x0a ? varint(h, len[1] + 1) : null;
		if (!name || pos + len[1] + len[0] > size) return null;
		let s = lc(substr(h, name[1], name[0]));
		if (length(s) != name[0] || name[1] + name[0] > len[1] + len[0]) return null;
		let known = match(s, /^[a-z0-9_.!@-]+$/);
		if (known && count) {
			f.seek(pos + len[1]);
			let n = entries(f.read(len[0]), name[1] + name[0] - len[1]);
			if (n == null) return null;
			s += " " + n;
		}
		if (known) push(out, s);
		pos += len[1] + len[0];
	}
	return out;
}

let list = categories(ARGV[0], ARGV[1] == "count");
if (!length(list)) exit(1);
print(join("\n", list), "\n");
