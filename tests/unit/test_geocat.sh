#!/bin/sh
# The categories of geosite.dat and geoip.dat, and those that hold a site or an address (lib/geocat.uc)
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)

_cats() { ucode "$GATYGO_LIB/geocat.uc" "$@" 2>/dev/null; }
_one_line() { tr '\n' ' ' | sed 's/ $//'; }

# _dat FILE NAME:ENTRIES[:BYTES]... — a dat file of these categories, every entry BYTES long
_dat() {
    python3 - "$@" <<'PY'
import sys
def vi(n):
    o = b''
    while True:
        o += bytes([(n & 127) | (128 if n > 127 else 0)]); n >>= 7
        if not n: return o
with open(sys.argv[1], 'wb') as f:
    for a in sys.argv[2:]:
        p = a.split(':'); size = int(p[2]) if len(p) > 2 else 5
        name = p[0].encode()
        # the reverse flag of a geoip category (field 3, a number) is no entry
        b = b'\x0a' + vi(len(name)) + name + (b'\x12' + vi(size) + b'x' * size) * int(p[1]) + b'\x18\x01'
        f.write(b'\x0a' + vi(len(b)) + b)
PY
}

# --- names and counts
_dat "$tmp/a.dat" WIN-SPY:3 'category-games@cn:1' EMPTY:0 BIG:400:200
assert_eq "win-spy category-games@cn empty big" "$(_cats "$tmp/a.dat" | _one_line)" "names in the file's order, in lower case"
assert_eq "win-spy 3 category-games@cn 1 empty 0 big 400" "$(_cats "$tmp/a.dat" count | _one_line)" "the entries counted"

# a name gatygo has no use for (settings and records name none such): left out, the rest is read
_dat "$tmp/odd.dat" WIN-SPY:3 'a b:1' 'A+B:2' BIG:1
assert_eq "win-spy big" "$(_cats "$tmp/odd.dat" | _one_line)" "a category with another name is left out"
assert_eq "win-spy 3 big 1" "$(_cats "$tmp/odd.dat" count | _one_line)" "with the counts too"

# --- the files xray reads in the other tests
assert_exit 0 "the geosite fixture is read" ucode "$GATYGO_LIB/geocat.uc" "$FIXTURES/geo/geosite.dat"
_name=$(_cats "$FIXTURES/geo/geosite.dat" | tail -n 1)
jq -n --arg n "geosite:$_name" '{outbounds: [{protocol: "freedom", tag: "d"}],
    routing: {rules: [{type: "field", domain: [$n], outboundTag: "d"}]}}' > "$tmp/x.json"
assert_exit 0 "xray finds the category by the name printed ($_name)" xray run -test -c "$tmp/x.json"

# --- not a dat file, or not all of it: exit 1 and nothing printed
printf '<!DOCTYPE html><html></html>' > "$tmp/html"
head -c 100 "$tmp/a.dat" > "$tmp/cut"
: > "$tmp/empty"
printf '\012\377\377\377\377\377\377\377\377\377\377\377\377' > "$tmp/varint"
# no name in it is left
_dat "$tmp/name.dat" 'a b:1' 'A+B:2'
# a name longer than its category, a good category where that one ends
printf '\012\003\012\005a\012\005\012\003abc' > "$tmp/overrun"
for _f in html cut empty varint name.dat overrun missing; do
    assert_exit 1 "refused: $_f" ucode "$GATYGO_LIB/geocat.uc" "$tmp/$_f"
    assert_eq "" "$(_cats "$tmp/$_f")" "nothing printed: $_f"
done

# --- find: the categories that hold a site or an address
# _geo FILE NAME [KIND:VALUE]... — a dat file, NAME alone begins the next category. KIND: root, full,
# word, re; tagged is a root with an attribute; net is an address/prefix
_geo() {
    python3 - "$@" <<'PY'
import ipaddress, sys
sys.path.insert(0, "/src/tools")
g = __import__("gen-geodat")
out, cats = b"", []
for a in sys.argv[2:]:
    kind, colon, value = a.partition(":")
    if not colon: cats.append(g.field_bytes(1, a.encode())); continue
    if kind == "net":
        n = ipaddress.ip_network(value)
        e = g.field_bytes(1, n.network_address.packed) + g.field_varint(2, n.prefixlen)
    else:
        e = g.field_varint(1, {"word": 0, "re": 1, "root": 2, "tagged": 2, "full": 3}[kind]) + g.field_bytes(2, value.encode())
        if kind == "tagged": e += g.field_bytes(3, g.field_bytes(1, b"cn") + g.field_varint(2, 1))
    cats[-1] += g.field_bytes(2, e)
open(sys.argv[1], "wb").write(b"".join(g.field_bytes(1, c) for c in cats))
PY
}
# _in WANTED FILE QUERY MESSAGE
_in() { assert_eq "0 $1" "$(_f=$(_cats "$2" find "$3"); echo "$? $(printf '%s' "$_f" | _one_line)")" "find $3: $4"; }

_long=$(printf 'k%.0s' $(seq 1 40))
_geo "$tmp/s.dat" TUBE root:tube.example full:tu.example VIDEO tagged:tube.example root:video.example \
    WORDS word:ube.ex "word:$_long" "word:x$_long" RULES 're:^yt[0-9]+\.example$' 're:(' 're:(^|\.)wide\.' \
    'A B' root:odd.example TOP root:zz EMPTY
assert_eq "tube 2 video 2 words 3 rules 3 top 1 empty 0" "$(_cats "$tmp/s.dat" count | _one_line)" "counted, an empty one at the end"
_in "tube video words" "$tmp/s.dat" tube.example "the site itself, in the file's order"
_in "tube video words" "$tmp/s.dat" www.m.tube.example "a site below it"
_in "tube" "$tmp/s.dat" tu.example "a full name"
_in "" "$tmp/s.dat" www.tu.example "a full name holds nothing below it"
_in "words" "$tmp/s.dat" nottube.example "a part of a label is not a site of the category, a keyword is anywhere"
_in "" "$tmp/s.dat" example "nor what is above it"
_in "words" "$tmp/s.dat" "a$_long.example" "a keyword of 40 characters"
_in "" "$tmp/s.dat" "$(printf 'k%.0s' $(seq 1 39)).example" "a shorter one is not in it"
_geo "$tmp/w.dat" LONG "word:x$_long"
_in "" "$tmp/w.dat" "x$_long.example" "a keyword of more is not looked for"
_in "rules" "$tmp/s.dat" yt12.example "a regular expression (a broken one beside it is no error)"
_in "" "$tmp/s.dat" ytx.example "that does not match"
_in "rules" "$tmp/s.dat" a.wide.test "every one is tried"
_in "top" "$tmp/s.dat" some.zz "a top-level domain"
_in "" "$tmp/s.dat" odd.example "a category that the lists leave out"
_in "" "$tmp/s.dat" nowhere.test "in none"

_geo "$tmp/i.dat" ONE net:192.0.2.0/24 net:2001:db8::/32 TWO net:192.0.2.128/25 net:192.0.2.9/32 \
    WIDE net:192.0.0.0/9 net:2001:db8:0:8000::/49 THREE net:2001:db8::1/128 net:0.0.0.0/8 ALL net:128.0.0.0/1 net:fc00::/7
_in "one wide all" "$tmp/i.dat" 192.0.2.1 "IPv4 in a prefix"
_in "one two wide all" "$tmp/i.dat" 192.0.2.9 "a single address"
_in "one two wide all" "$tmp/i.dat" 192.0.2.128 "the first address of a prefix"
_in "one two wide all" "$tmp/i.dat" 192.0.2.255 "the last one"
_in "wide all" "$tmp/i.dat" 192.0.3.0 "the next one"
_in "all" "$tmp/i.dat" 192.128.0.0 "next to a prefix that ends inside a byte"
_in "three" "$tmp/i.dat" 0.0.0.1 "zero bytes"
_in "" "$tmp/i.dat" 1.1.1.1 "IPv4 in none"
_in "one three" "$tmp/i.dat" 2001:db8::1 "IPv6: a prefix and a single address"
_in "one wide" "$tmp/i.dat" 2001:db8:0:8000::5 "a long prefix"
_in "one" "$tmp/i.dat" 2001:db8:0:7fff::5 "next to it"
_in "all" "$tmp/i.dat" fd00::1 "a short one"
_in "" "$tmp/i.dat" 2001:db9::1 "IPv6 in none"
_in "one wide all" "$tmp/i.dat" ::ffff:c000:201 "an IPv4 address written as IPv6"
_in "" "$tmp/s.dat" 192.0.2.1 "an address among sites"

# the file is read in blocks of 256 KB that overlap: every category around their edges is found, no other
python3 - "$tmp/many.dat" > "$tmp/edges" <<'PY'
import sys
sys.path.insert(0, "/src/tools")
g = __import__("gen-geodat")
out = b""; edges = [k * (262144 - 4096) for k in (1, 2)]
for i in range(20000):
    if any(abs(len(out) - e - d) < 200 for e in edges for d in (0, 4096)): print(i)
    out += g.field_bytes(1, g.field_bytes(1, b"C%d" % i) + g.field_bytes(2, g.field_varint(1, 2) + g.field_bytes(2, b"s%d.example" % i)))
open(sys.argv[1], "wb").write(out)
PY
assert_exit 0 "there are such" test "$(wc -l < "$tmp/edges")" -gt 30
assert_eq "$(sed 's/.*/& c&/' "$tmp/edges")" "$(while read -r _i; do echo "$_i $(_cats "$tmp/many.dat" find "s$_i.example" | _one_line)"; done < "$tmp/edges")" "one category each at the edges of the blocks"
_in "c19999" "$tmp/many.dat" www.s19999.example "the last one of the file"

# a category of several blocks; in it, across the end of the first block, an expression of 600 characters
python3 - "$tmp/big.dat" <<'PY'
import sys
sys.path.insert(0, "/src/tools")
g = __import__("gen-geodat")
def e(t, v): return g.field_bytes(2, g.field_varint(1, t) + g.field_bytes(2, v.encode()))
big = [e(2, "p%05d.example" % i) for i in range(30000)]  # 20 bytes each
big.insert(13079, e(1, "^long.test$|" + "z" * 588))  # from byte 261589 of the file
out = b"".join(g.field_bytes(1, g.field_bytes(1, n) + b) for n, b in ((b"BIG", b"".join(big)), (b"NEXT", e(2, "next.example"))))
open(sys.argv[1], "wb").write(out)
PY
for _i in 00000 13070 13078 13079 13080 13100 26000 29999; do _in "big" "$tmp/big.dat" "p$_i.example" "a category bigger than a block"; done
_in "big" "$tmp/big.dat" long.test "a long expression at the edge of a block"
_in "next" "$tmp/big.dat" next.example "the category after it"
_in "" "$tmp/big.dat" p30000.example "in none of them"

for _f in html cut empty varint overrun missing; do
    for _q in tube.example 192.0.2.1; do
        assert_exit 1 "find $_q, refused: $_f" ucode "$GATYGO_LIB/geocat.uc" "$tmp/$_f" find "$_q"
        assert_eq "" "$(_cats "$tmp/$_f" find "$_q")" "find $_q, nothing printed: $_f"
    done
done

rm -rf "$tmp"
report
