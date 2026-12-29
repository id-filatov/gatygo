#!/usr/bin/env python3
"""Mock subscription panel for unit tests and the lab VM (never installed on the router).

Usage: sub_server.py PORT FIXTURE_JSON GEO_DIR PUBLIC_URL

  GET /sub          fixture body + the subscription headers when User-Agent starts with "Happ/"
                    or the path ends in /json, and x-hwid is present; otherwise a text/plain
                    base64 link list (what a real server returns to a name it does not know)
  GET /sub-maxdev   same, plus "x-hwid-max-devices-reached: true"
  GET /sub-norouting  same, without the routing header (no geo file URLs)
  GET /sub-nogeo    like /sub-norouting, and the body names no geosite:/geoip: data either
  GET /sub-nohwid   same as /sub but the x-hwid header is not required
  GET /sub-broken   HTTP 500
  GET /sub-moved, /sub-move, /sub-movebroken, /sub-move-maxdev, /sub-domain, /sub-badmove,
      /sub-fallback, /sub-msgs
                    same as /sub plus the headers in VARIANTS (a header named there replaces the
                    /sub one): the provider moving the subscription, a spare address, its messages
  GET /sub-closed   no /json (403); the subscription only to "Happ/3.0.0" exactly, base64 to the rest
  GET /sub-own      no /json (403); the subscription only to a User-Agent starting with "gatygo/"
  GET /sub-refuse   no /json (403); 403 to "gatygo/...", base64 to the rest
  GET /sub-never    no /json (403); base64 to everyone
  GET /sub-picky    403 to "v2rayN/...", the rest like /sub
  GET /sub-jsondrop /json drops the connection; the subscription only to "Happ/3.0.0" exactly
  GET /sub-gone     /json 404, the link itself 403
  GET /sub-expired  404 to "gatygo/...", 403 to the rest (and to /json): an expired subscription
  GET /sub-dropown  drops the connection to "gatygo/...", the rest like /sub
  GET /sub-probeok  base64 to "gatygo/...", 403 to the rest (and to /json)
  GET /sub-refuseown  403 to "gatygo/...", the rest like /sub
  GET /sub-stub     no /json (403); the subscription to a name starting with "Happ/"; to the rest
                    Xray JSON of two profiles that are a message, on a made-up server (conn.ect)
  GET /sub-stuball  no /json (403); to everyone Xray JSON that is a message, on 0.0.0.0:1
  GET /sub-stubexact  like /sub-stub, the subscription only to "Happ/3.0.0" exactly
  GET /sub-stubrefuse  the message to "gatygo/...", 403 to the rest (and to /json)
  GET /sub-stubreal like /sub-stub, the message on a server that has an address (stub.example.com)
  GET /sub-one      Xray JSON of one server (one.example.com) to every name, 403 to /json
  GET /sub-oneown   no /json (403); the same one server to "gatygo/...", base64 to the rest
  GET /sub-links    no /json (400); a base64 list of share links (LINKS) to every name, a list that is
                    a message to "v2rayNG/..."
  GET /sub-linksjson  the same list, the Xray JSON subscription only to "Streisand/..."
  GET /sub-linksmsg  a base64 list that is a message, to everyone
  GET /sub-file     the file sub.body of GEO_DIR as it is, to every name, with the headers in sub.headers
                    there ("Name: value" lines), 400 to /json
  GET /sub-ownfile  /sub-file to "gatygo/...", /json too; to the rest what sub.rest says: an HTTP status,
                    "drop" (no answer) or "page" (200 and a web page)
  GET /sub-wayfile  /sub-file to every request, /json too, but the ways sub.way names, "WHAT WAY" lines: WAY is
                    json or the start of a User-Agent, WHAT an HTTP status, "drop" or "sub" (the subscription)
  GET /sub-alwayshwid  like /sub-nohwid, every 200 answer (base64 too) with
                    "subscription-always-hwid-enable: 1"
  GET /sub-alwayshwid-strict  like /sub (base64 without x-hwid), the same header in every 200 answer
  GET /sub-alwayshwid-refuse  like /sub-alwayshwid without x-hwid, 403 with it
  GET <any of the above>/json  that path asked for Xray JSON
  GET /redirect     302 to /sub
  GET /redirect-name  302 to /sub-nohwid on geo.example, the same port
  GET /geo/<path>   the file <path> of GEO_DIR, else the one of its last name there, with
                    Last-Modified; 304 when If-Modified-Since matches
  GET /geo-cut/<file>  200 and the whole Content-Length, but half the body, then the connection closes
  GET /geo-bad/<file>  200 with bytes that are no geo file (a stable Last-Modified)
  GET /log          JSON list of received requests [{"path":..., "headers":{...}}]
"""
import base64, json, os, sys, time
from email.utils import formatdate, parsedate_to_datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, FIXTURE, GEO_DIR, PUBLIC_URL = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4].rstrip("/")
BODY = open(FIXTURE, "rb").read()

def _no_geo(body):
    subs = json.loads(body)
    geo = lambda v: isinstance(v, str) and v.startswith(("geosite:", "geoip:"))
    for p in subs:
        r = p.get("routing") or {}
        r["rules"] = [x for x in r.get("rules", []) if not any(geo(v) for v in x.get("domain", []) + x.get("ip", []))]
        for srv in (p.get("dns") or {}).get("servers", []):
            if isinstance(srv, dict) and "domains" in srv:
                srv["domains"] = [d for d in srv["domains"] if not geo(d)]
                if not srv["domains"]:
                    del srv["domains"]
    return json.dumps(subs, ensure_ascii=False).encode()

BODY_NOGEO = _no_geo(BODY)
assert b'"geosite:' not in BODY_NOGEO and b'"geoip:' not in BODY_NOGEO
LOG = []

def b64(s):
    return "base64:" + base64.b64encode(s.encode()).decode()

ROUTING = "app://routing/add/" + base64.b64encode(json.dumps({
    "Geositeurl": PUBLIC_URL + "/geo/geosite.dat",
    "Geoipurl": PUBLIC_URL + "/geo/geoip.dat",
    "RemoteDNSType": "DoH", "DomainStrategy": "IPIfNonMatch"}).encode()).decode()

# path -> headers added to (or replacing) the /sub ones
VARIANTS = {
    "/sub-moved": [],
    "/sub-move": [("new-url", PUBLIC_URL + "/sub-moved")],
    "/sub-movebroken": [("new-url", PUBLIC_URL + "/sub-broken")],
    "/sub-move-maxdev": [("new-url", PUBLIC_URL + "/sub-moved"), ("x-hwid-max-devices-reached", "true")],
    "/sub-domain": [("new-domain", "localhost")],
    "/sub-badmove": [("new-url", "javascript:alert(1)"), ("new-domain", "evil.example/x")],
    "/sub-fallback": [("fallback-url", PUBLIC_URL + "/sub")],
    "/sub-msgs": [
        ("announce", b64("Maintenance on <b>12 Nov</b> 03:00–04:00 <img src=x onerror=alert(1)>")),
        ("support-url", "https://example.com/support"),
        ("profile-web-page-url", "https://example.com"),
        ("sub-info-text", b64(("Japan and Brazil are in the list now. Press Update now to see them. " * 4)[:200])),
        ("sub-info-color", "red"),
        ("sub-info-button-text", b64("Read more")),
        ("sub-info-button-link", "https://example.com/news"),
        ("sub-expire", "true"),
        ("sub-expire-button-link", "https://example.com/renew"),
        # a far expiry: the fixture's has passed, and an expiry notice would hide sub-info
        ("subscription-userinfo", "upload=1024; download=123456789; total=0; expire=4102444800"),
    ],
}

def profile(remarks, address, port, proto="shadowsocks"):
    settings = {"servers": [{"address": address, "port": port, "method": "chacha20-ietf-poly1305", "password": "x" * 32}]}
    if proto == "vless":
        settings = {"vnext": [{"address": address, "port": port,
                    "users": [{"id": "00000000-0000-0000-0000-000000000000", "encryption": "none"}]}]}
    return {"remarks": remarks, "outbounds": [{"tag": "proxy", "protocol": proto, "settings": settings},
            {"tag": "direct", "protocol": "freedom"}, {"tag": "block", "protocol": "blackhole"}],
            "routing": {"rules": [{"type": "field", "network": "tcp,udp", "outboundTag": "proxy"}]}}

def body(*profiles):
    return json.dumps(profiles, ensure_ascii=False).encode()

MESSAGE = body(profile("App not supported", "conn.ect", 1234), profile("Install <b>Another</b> app", "conn.ect", 1234))
MESSAGE_ZERO = body(profile("Your plan has ended", "0.0.0.0", 1, "vless"))
MESSAGE_REAL = body(profile("App not supported", "stub.example.com", 443), profile("Install another app", "stub.example.com", 443))
ONE = body(profile("The only one", "one.example.com", 8443))

U = "00000000-0000-4000-8000-000000000000"
STUB = "vless://%s@192.0.2.0:1?type=tcp&security=none#" % U
REALITY = "security=reality&sni=node.example.net&fp=chrome&pbk=TaZ1t7htFxYjbxXzkFQz_vdueb-SBrgL_-SEcvgMdEw&sid=0123456789abcdef"
LINKS = "\n".join([
    STUB + "Until%2031.12.2099",
    "vless://%s@relay-1.example.com:443?encryption=none&flow=xtls-rprx-vision&type=tcp&%s#%%F0%%9F%%93%%8D%%20Alpha" % (U, REALITY),
    "vless://%s@relay-2.example.com:8443?type=xhttp&path=%%2Fx&%s#Bravo" % (U, REALITY),
    "hysteria2://pass@relay-3.example.com:443?sni=node.example.net#Charlie",
    "hysteria2://pass@relay-4.example.com:443?insecure=1#No check",
    "tuic://secret@relay-5.example.com:443#Another protocol",
])
LINKS_MESSAGE = STUB + "The%20app%20is%20too%20old\n" + STUB + "Update%20it\n"

SUBS = ("/sub-links", "/sub-linksjson", "/sub-linksmsg", "/sub-stub", "/sub-stuball", "/sub-stubexact", "/sub-stubrefuse", "/sub-stubreal", "/sub-one", "/sub-oneown",
        "/sub", "/sub-maxdev", "/sub-norouting", "/sub-nogeo", "/sub-nohwid", "/sub-closed", "/sub-own", "/sub-refuse", "/sub-never",
        "/sub-picky", "/sub-jsondrop", "/sub-gone", "/sub-expired", "/sub-dropown", "/sub-probeok", "/sub-refuseown",
        "/sub-alwayshwid", "/sub-alwayshwid-strict", "/sub-alwayshwid-refuse")

def answer(path, ua, json_path):
    """True: the subscription; False: the base64 list; bytes: that body as Xray JSON; a number: that
    HTTP status; "drop": no answer"""
    if path.startswith(("/sub-stub", "/sub-one")) and json_path:
        return 403
    if path.startswith("/sub-links"):
        if path == "/sub-linksjson" and ua.startswith("Streisand/"):
            return True
        return 400 if json_path else LINKS_MESSAGE if path == "/sub-linksmsg" or ua.startswith("v2rayNG/") else LINKS
    if path == "/sub-stub":
        return True if ua.startswith("Happ/") else MESSAGE
    if path == "/sub-stubexact":
        return True if ua == "Happ/3.0.0" else MESSAGE
    if path == "/sub-stubreal":
        return True if ua.startswith("Happ/") else MESSAGE_REAL
    if path == "/sub-stuball":
        return MESSAGE_ZERO
    if path == "/sub-stubrefuse":
        return MESSAGE if ua.startswith("gatygo/") else 403
    if path == "/sub-one":
        return ONE
    if path == "/sub-oneown":
        return ONE if ua.startswith("gatygo/") else False
    if path == "/sub-picky" and ua.startswith("v2rayN/"):
        return 403
    if path == "/sub-jsondrop":
        return "drop" if json_path else ua == "Happ/3.0.0"
    if path == "/sub-gone":
        return 404 if json_path else 403
    if path == "/sub-expired":
        return 404 if ua.startswith("gatygo/") and not json_path else 403
    if path == "/sub-dropown" and ua.startswith("gatygo/"):
        return "drop"
    if path == "/sub-refuseown" and ua.startswith("gatygo/"):
        return 403
    if path == "/sub-probeok":
        return False if ua.startswith("gatygo/") and not json_path else 403
    if path in ("/sub-closed", "/sub-own", "/sub-refuse", "/sub-never") and json_path:
        return 403
    if path == "/sub-closed":
        return ua == "Happ/3.0.0"
    if path == "/sub-own":
        return ua.startswith("gatygo/")
    if path == "/sub-refuse":
        return 403 if ua.startswith("gatygo/") else False
    if path == "/sub-never":
        return False
    return json_path or ua.startswith("Happ/")

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):  # keep test output quiet
        pass

    def _send(self, code, body=b"", headers=()):
        self.send_response(code)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        LOG.append({"path": self.path, "headers": {k.lower(): v for k, v in self.headers.items()}})
        ua = self.headers.get("User-Agent", "")
        path = self.path.split("?", 1)[0]
        json_path = path.endswith("/json")
        if json_path:
            path = path[:-len("/json")]
        if path in SUBS or path in VARIANTS:
            a = 403 if path == "/sub-alwayshwid-refuse" and self.headers.get("x-hwid") else answer(path, ua, json_path)
            if a == "drop":
                self.close_connection = True
                return
            if isinstance(a, str):
                self._send(200, base64.b64encode(a.encode()), [("Content-Type", "text/plain"), ("profile-title", b64("Example VPN")),
                           ("announce", b64("From the header"))])
                return
            if isinstance(a, bytes):
                self._send(200, a, [("Content-Type", "application/json"), ("profile-title", b64("Example VPN")),
                                    ("subscription-userinfo", "upload=0; download=5; total=5; expire=0")])
                return
            if a is not True and a is not False:
                self._send(a, b"refused", [("Content-Type", "text/plain")])
                return
            always = [("subscription-always-hwid-enable", "1")] if path.startswith("/sub-alwayshwid") else []
            if not a or (path not in ("/sub-nohwid", "/sub-alwayshwid", "/sub-alwayshwid-refuse") and not self.headers.get("x-hwid")):
                self._send(200, base64.b64encode(b"tuic://secret@relay-1.example.com:443#tile\n"),
                           [("Content-Type", "text/plain; charset=utf-8")] + always)
                return
            hdrs = [("Content-Type", "application/json"),
                    ("profile-title", b64("Example VPN")),
                    ("profile-update-interval", "3"),
                    ("subscription-userinfo", "upload=1024; download=123456789; total=0; expire=1767225600"),
                    ("announce", b64("Planned maintenance — use code 'GO' ✓")),
                    ("manual-block-user-agent", "true")]
            if path not in ("/sub-norouting", "/sub-nogeo"):
                hdrs.append(("routing", ROUTING))
            if path == "/sub-maxdev":
                hdrs.append(("x-hwid-max-devices-reached", "true"))
            extra = VARIANTS.get(path, [])
            names = {k.lower() for k, _ in extra}
            hdrs = [h for h in hdrs if h[0].lower() not in names] + extra + always
            self._send(200, BODY_NOGEO if path == "/sub-nogeo" else BODY, hdrs)
        elif path in ("/sub-file", "/sub-ownfile", "/sub-wayfile"):
            if path == "/sub-wayfile":
                for l in open(os.path.join(GEO_DIR, "sub.way")).read().splitlines():
                    what, way = l.split(" ", 1)
                    if not (json_path if way == "json" else not json_path and ua.startswith(way)):
                        continue
                    if what == "drop":
                        self.close_connection = True
                    elif what == "sub":
                        self._send(200, BODY, [("Content-Type", "application/json")])
                    else:
                        self._send(int(what), b"refused", [("Content-Type", "text/plain")])
                    return
                json_path = False
            if path == "/sub-ownfile" and not ua.startswith("gatygo/"):
                rest = open(os.path.join(GEO_DIR, "sub.rest")).read().strip()
                if rest == "drop":
                    self.close_connection = True
                elif rest == "page":
                    self._send(200, b"<html>maintenance</html>", [("Content-Type", "text/html")])
                else:
                    self._send(int(rest), b"refused", [("Content-Type", "text/plain")])
                return
            if json_path:
                self._send(400)
                return
            hdrs = [l.split(": ", 1) for l in open(os.path.join(GEO_DIR, "sub.headers")).read().splitlines()]
            self._send(200, open(os.path.join(GEO_DIR, "sub.body"), "rb").read(), hdrs)
        elif path == "/sub-broken":
            self._send(500, b"boom", [("Content-Type", "text/plain")])
        elif path == "/redirect":
            self._send(302, b"", [("Location", "/sub")])
        elif path == "/redirect-name":
            self._send(302, b"", [("Location", "http://geo.example:%d/sub-nohwid" % PORT)])
        elif self.path.startswith("/geo/"):
            p = os.path.join(GEO_DIR, self.path[len("/geo/"):])
            if not os.path.isfile(p):
                p = os.path.join(GEO_DIR, os.path.basename(self.path))
            if not os.path.isfile(p):
                self._send(404); return
            mtime = int(os.stat(p).st_mtime)
            ims = self.headers.get("If-Modified-Since")
            if ims:
                try:
                    if int(parsedate_to_datetime(ims).timestamp()) >= mtime:
                        self._send(304); return
                except (TypeError, ValueError):
                    pass
            self._send(200, open(p, "rb").read(),
                       [("Content-Type", "application/octet-stream"), ("Last-Modified", formatdate(mtime, usegmt=True))])
        elif self.path.startswith("/geo-bad/"):
            self._send(200, b"not a geo file\n" * 64,
                       [("Content-Type", "application/octet-stream"), ("Last-Modified", formatdate(1767225600, usegmt=True))])
        elif self.path.startswith("/geo-cut/"):
            data = open(os.path.join(GEO_DIR, os.path.basename(self.path)), "rb").read()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data[:len(data) // 2])
            self.close_connection = True
        elif self.path == "/log":
            self._send(200, json.dumps(LOG).encode(), [("Content-Type", "application/json")])
        else:
            self._send(404)

HTTPServer(("0.0.0.0", PORT), H).serve_forever()
