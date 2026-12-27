#!/bin/sh
# The names of the categories in geosite.dat and geoip.dat (lib/geocat.uc)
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

rm -rf "$tmp"
report
