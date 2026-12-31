'use strict';
'require view';
'require dom';
'require rpc';
'require uci';
'require ui';
'require form';
'require poll';

// The page behind the gear of the main page: settings, the user's own rules and the log.
// It has no menu entry of its own (its menu.d node has no title); the main page links to it.

var callStatus = rpc.declare({ object: 'gatygo', method: 'status', expect: { } });
var callLog = rpc.declare({ object: 'gatygo', method: 'log', params: [ 'lines' ], expect: { log: '' } });
var callForget = rpc.declare({ object: 'gatygo', method: 'forget', expect: { } });
var callBackup = rpc.declare({ object: 'gatygo', method: 'backup', expect: { } });
var callRestore = rpc.declare({ object: 'gatygo', method: 'restore', params: [ 'data' ], expect: { } });
var callRules = rpc.declare({ object: 'gatygo', method: 'rules', expect: { } });
var callRoute = rpc.declare({ object: 'gatygo', method: 'route', params: [ 'domain' ], expect: { } });
var callDevices = rpc.declare({ object: 'gatygo', method: 'devices', expect: { devices: [] } });
// the devices allowed for the gatygo app and the requests waiting (lib/apps.sh); the buttons
var callApps = rpc.declare({ object: 'gatygo', method: 'apps', expect: { } });
var callAppsAllow = rpc.declare({ object: 'gatygo', method: 'apps_allow', params: [ 'id' ], expect: { } });
var callAppsReject = rpc.declare({ object: 'gatygo', method: 'apps_reject', params: [ 'id' ], expect: { } });
var callAppsForget = rpc.declare({ object: 'gatygo', method: 'apps_forget', params: [ 'id' ], expect: { } });
// whose routing is in force, and an author's lists to choose from (lib/routing.sh)
var callRouting = rpc.declare({ object: 'gatygo', method: 'routing', expect: { } });
var callRoutingLists = rpc.declare({ object: 'gatygo', method: 'routing_lists', params: [ 'source' ], expect: { } });
var callRoutingFind = rpc.declare({ object: 'gatygo', method: 'routing_find', params: [ 'source', 'text' ], expect: { } });
var callRoom = rpc.declare({ object: 'gatygo', method: 'room', params: [ 'session' ], expect: { } });
// pending gatygo changes of this session (Save without Apply) would put the old link back
var callUciRevert = rpc.declare({ object: 'uci', method: 'revert', params: [ 'config' ] });

// the account, where the gatygo apps are downloaded; '' leaves out its card and buttons, and the
// apps' group while it is empty
var ACCOUNT = 'https://lk.gatygo.app';

var CSS = [
	// the main page's tokens (main.js), and the shades this page adds for rules and the log
	'.gg-adv { --gg-ink:var(--text-color-highest); --gg-ink-2:hsl(0 0% 32%); --gg-ink-3:hsl(0 0% 45%); --gg-line:hsl(0 0% 86%); --gg-line-2:hsl(0 0% 92%);',
	'  --gg-accent:var(--primary-color-high, hsl(212 80% 45%)); --gg-accent-tint:hsl(210 80% 96%); --gg-on:var(--success-color-medium, hsl(145 63% 36%)); --gg-off:hsl(0 0% 62%);',
	'  --gg-warn-ink:hsl(32 90% 26%); --gg-warn-tint:hsl(42 95% 93%); --gg-warn-line:hsl(40 75% 76%);',
	'  --gg-bad-ink:hsl(0 70% 38%); --gg-bad-tint:hsl(0 85% 96%); --gg-accent-ink:hsl(212 80% 36%); --gg-ok-ink:hsl(130 55% 30%);',
	'  --gg-side:color-mix(in srgb, var(--gg-line-2) 45%, var(--background-color-low));',
	'  --gg-ease:cubic-bezier(.23,1,.32,1); min-width:0; overflow-wrap:anywhere; }',
	'[data-darkmode="true"] .gg-adv { --gg-ink-2:hsl(0 0% 74%); --gg-ink-3:hsl(0 0% 62%); --gg-line:hsl(0 0% 27%); --gg-line-2:hsl(0 0% 21%);',
	'  --gg-accent-tint:hsl(210 30% 20%); --gg-off:hsl(0 0% 48%); --gg-warn-ink:hsl(40 85% 68%); --gg-warn-tint:hsl(38 45% 15%); --gg-warn-line:hsl(38 40% 28%);',
	'  --gg-bad-ink:hsl(0 85% 76%); --gg-bad-tint:hsl(0 40% 16%); --gg-accent-ink:hsl(212 85% 72%); --gg-ok-ink:hsl(130 45% 70%); }',
	// the card: the side list of sections, as the main page's list of countries, and the section shown
	'.gg-adv .gg-card { margin-top:14px; border:1px solid var(--border-color-medium); border-radius:8px; background:var(--background-color-low); }',
	// nothing clipped: a list opened from a field may reach past the card; the side rounds its own corners
	'.gg-adv .gg-card.has-side { display:grid; grid-template-columns:350px minmax(0,1fr); }',
	'.gg-side { display:flex; flex-direction:column; min-width:0; background:var(--gg-side); border-right:1px solid var(--gg-line); border-radius:7px 0 0 7px; }',
	'.gg-adv a.gg-home { display:flex; align-items:center; gap:10px; margin:10px 10px 0; padding:8px 10px; border-radius:8px; color:var(--gg-ink); text-decoration:none; transition:background-color 150ms var(--gg-ease); }',
	'.gg-adv a.gg-home:hover { background:color-mix(in srgb, var(--gg-line-2) 70%, transparent); color:var(--gg-ink); text-decoration:none; }',
	'.gg-home-w { font-size:15px; font-weight:700; letter-spacing:-.01em; }',
	'.gg-home-to { display:inline-flex; align-items:center; gap:4px; margin-left:auto; font-size:12.5px; color:var(--gg-accent); white-space:nowrap; }',
	'.gg-list { display:flex; flex-direction:column; gap:6px; padding:10px; }',
	'.gg-adv .gg-row { display:flex; align-items:center; gap:12px; width:100%; min-height:52px; margin:0; padding:7px 12px 7px 10px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); color:var(--gg-ink); font:inherit; font-size:13px; line-height:1.3; text-align:left; cursor:pointer; transition:border-color 150ms var(--gg-ease), background-color 150ms var(--gg-ease); }',
	'.gg-adv .gg-row.is-on { border-color:var(--gg-accent); background:var(--gg-accent-tint); box-shadow:inset 0 0 0 1px var(--gg-accent); }',
	'@media (hover:hover) and (pointer:fine) { .gg-adv .gg-row:not(.is-on):hover { border-color:var(--gg-ink-3); } }',
	'.gg-row-ic { flex:none; display:grid; place-items:center; width:24px; color:var(--gg-ink-2); } .gg-row.is-on .gg-row-ic { color:var(--gg-accent); }',
	'.gg-row-text { display:flex; flex-direction:column; gap:1px; flex:1 1 0; min-width:0; }',
	'.gg-row-name { font-size:14px; } .gg-row.is-on .gg-row-name { font-weight:600; }',
	'.gg-row-desc { font-size:12px; color:var(--gg-ink-3); white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }',
	'.gg-row-n { flex:none; font-size:12px; color:var(--gg-ink-3); }',
	'.gg-row-more, .gg-row-chev { display:none; } .gg-row-chev { flex:none; color:var(--gg-ink-3); }',
	'.gg-side-foot { margin-top:auto; padding:9px 16px 10px; border-top:1px solid var(--gg-line); font-size:12px; line-height:1.5; color:var(--gg-ink-2); }',
	// 12 px below: the save bar's buttons end where the versions line on the left ends
	'.gg-main { min-width:0; padding:20px 24px 12px; display:flex; flex-direction:column; }',
	// the section shown fills the card's height: its body grows, the save bar sits at the bottom
	'.gg-pane:not([hidden]) { display:flex; flex-direction:column; flex:1 0 auto; } .gg-pane-body { flex:1 0 auto; }',
	'.gg-adv .gg-title { margin:0 0 6px; padding:0; border:0; font-size:22px; line-height:1.25; font-weight:600; letter-spacing:-.01em; color:var(--gg-ink); }',
	'.gg-bk { display:flex; align-items:center; gap:12px 24px; padding:18px 0; border-top:1px solid var(--gg-line); } .gg-bk:first-child { border-top:0; padding-top:4px; }',
	'.gg-bk > div { flex:1 1 0; min-width:0; } .gg-bk h4 { margin:0; padding:0; border:0; font-size:14px; line-height:1.4; font-weight:600; color:var(--gg-ink); }',
	'.gg-bk p { margin:3px 0 0; max-width:62ch; font-size:13px; line-height:1.5; color:var(--gg-ink-2); } .gg-bk .cbi-button { flex:none; }',
	'.gg-meta { margin:0 0 16px; max-width:72ch; font-size:13px; line-height:1.5; color:var(--gg-ink-2); } .gg-meta:empty { display:none; }',
	'.gg-savebar { display:flex; flex-wrap:wrap; align-items:center; justify-content:flex-end; gap:8px; margin-top:18px; padding-top:14px; border-top:1px solid var(--gg-line); }',
	'.gg-savebar-hint { margin-right:auto; font-size:12.5px; line-height:1.45; color:var(--gg-ink-3); } .gg-savebar-hint:empty { display:none; }',
	'.gg-adv .gg-savebar .cbi-button-apply { border-color:var(--gg-accent); background:var(--gg-accent); color:#fff; font-weight:600; }',
	'.gg-adv a.gg-home:focus-visible, .gg-adv .gg-row:focus-visible { outline:2px solid var(--gg-accent); outline-offset:2px; }',
	// the settings' fields: label | field, a line between them, the help under the field (no "?")
	'.gg-pane .cbi-map, .gg-pane .cbi-section, .gg-pane .cbi-section-node { margin:0; padding:0; border:0; background:none; box-shadow:none; }',
	'.gg-pane .cbi-section-node > .cbi-value { display:grid; grid-template-columns:190px minmax(0,1fr); align-items:start; gap:4px 18px; margin:0; padding:14px 0; border-top:1px solid var(--gg-line); }',
	'.gg-pane .cbi-section-node > .cbi-value:first-child { border-top:0; padding-top:4px; }',
	// LuCI hides a field whose dependency is off with this class: the grid above must not show it again
	'.gg-pane .cbi-section-node > .cbi-value.hidden { display:none; }',
	'.gg-pane .cbi-value > .cbi-value-title { float:none; width:auto; margin:0; padding:8px 0 0; text-align:left; font-size:13.5px; font-weight:400; color:var(--gg-ink); }',
	'.gg-pane .cbi-value > .cbi-value-field { float:none; width:auto; min-width:0; margin:0; padding:0; }',
	'.gg-pane .cbi-value-description { margin:5px 0 0; padding:0; max-width:62ch; font-size:12.5px; line-height:1.45; color:var(--gg-ink-2); }',
	'.gg-pane .cbi-value-description::before { display:none; }',
	'.gg-pane .cbi-value-field input[type="text"], .gg-pane .cbi-value-field input:not([type]), .gg-pane .cbi-value-field select { height:34px; border-radius:6px; }',
	// a flag is a switch: the real checkbox stays, unseen, over its label, which draws the switch
	'.gg-pane .cbi-checkbox { position:relative; display:inline-block; width:40px; height:22px; margin-top:6px; vertical-align:top; }',
	'.gg-pane .cbi-checkbox input[type="checkbox"] { position:absolute; inset:0; width:100%; height:100%; margin:0; opacity:0; cursor:pointer; z-index:1; }',
	'.gg-pane .cbi-checkbox label { position:absolute; inset:0; margin:0; padding:0; border-radius:5px; background:var(--gg-off); transition:background-color 150ms var(--gg-ease); }',
	'.gg-pane .cbi-checkbox label::before { display:none; }',
	'.gg-pane .cbi-checkbox label::after { content:""; position:absolute; top:2px; left:2px; width:18px; height:18px; border-radius:3px; background:#fff; transition:left 150ms var(--gg-ease); }',
	'.gg-pane .cbi-checkbox input:checked + label { background:var(--gg-accent); }',
	'.gg-pane .cbi-checkbox input:checked + label::after { left:20px; }',
	'.gg-pane .cbi-checkbox input:focus-visible + label { outline:2px solid var(--gg-accent); outline-offset:2px; }',
	'.gg-pane .cbi-checkbox input:disabled + label { opacity:.5; }',
	// the device ID beside its switch: pale while it is not sent
	'.gg-hwid { display:flex; align-items:center; gap:12px; } .gg-hwid .cbi-checkbox { flex:none; } .gg-hwid-id { min-width:0; margin-top:6px; padding:0; border:0; background:none; color:var(--gg-ink); font-size:13px; line-height:22px; } .cbi-checkbox:has(input:not(:checked)) + .gg-hwid-id { opacity:.45; }',
	'@media (prefers-reduced-motion:reduce) { .gg-adv *, .gg-adv *::after { transition-duration:0ms !important; } }',
	'.gg-muted { color:var(--gg-ink-2); }',
	'.gg-sr { position:absolute; width:1px; height:1px; overflow:hidden; clip-path:inset(50%); }',
	// the main page's Update button, as a link to its confirmation
	'.gg-upgrade { display:flex; width:fit-content; align-items:center; gap:6px; height:26px; margin:6px 0 0; padding:0 10px; border:1px solid var(--gg-warn-line); border-radius:6px; background:var(--gg-warn-tint); color:var(--gg-warn-ink); font-size:12px; font-weight:600; line-height:1; white-space:nowrap; text-decoration:none; }',
	// the glow LuCI's theme gives a button, as on the main page
	'.gg-upgrade:hover { border-color:rgb(82 168 236 / .8); box-shadow:0 0 8px rgb(82 168 236 / .6); color:var(--gg-warn-ink); text-decoration:none; }',
	'.gg-upgrade-sep { width:1px; align-self:stretch; margin:0 2px; background:currentColor; opacity:.3; } .gg-upgrade-v { font-weight:400; opacity:.75; }',
	'.gg-adv .cbi-value-field select { width:auto; min-width:210px; max-width:100%; }',
	'.gg-url-row { display:flex; flex-wrap:wrap; align-items:center; gap:.5em; }',
	// the real field comes wrapped in LuCI's own div: size the wrapper, let the input fill it
	'.gg-url-row > input, .gg-url-row > div { flex:1 1 16em; min-width:0; max-width:34em; }',
	'.gg-url-row input { width:100%; font-family:ui-monospace,Menlo,Consolas,monospace; }',
	// the log: a filter and the buttons, then a line per row: when, who (gatygo marked), how bad, what
	'.gg-logbar { display:flex; flex-wrap:wrap; align-items:center; gap:8px; margin:0 0 10px; } .gg-logbar .gg-seg { margin-right:auto; }',
	'.gg-log { max-height:32em; overflow:auto; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); }',
	'.gg-ll { display:grid; grid-template-columns:64px 52px 58px minmax(0,1fr); gap:0 10px; padding:5px 12px; border-top:1px solid var(--gg-line-2); font:12px/1.55 ui-monospace,Menlo,Consolas,monospace; }',
	'.gg-ll:first-child { border-top:0; }',
	'.gg-ll-t, .gg-ll-s, .gg-ll-l { color:var(--gg-ink-3); } .gg-ll-s.is-g { color:var(--gg-accent-ink); font-weight:600; }',
	'.gg-ll-m { min-width:0; white-space:pre-wrap; overflow-wrap:anywhere; }',
	'.gg-ll.is-warn .gg-ll-l { color:var(--gg-warn-ink); font-weight:600; }',
	'.gg-ll.is-error { background:var(--gg-bad-tint); } .gg-ll.is-error .gg-ll-l, .gg-ll.is-error .gg-ll-m { color:var(--gg-bad-ink); } .gg-ll.is-error .gg-ll-l { font-weight:600; }',
	'.gg-ll.is-debug .gg-ll-m { color:var(--gg-ink-3); }',
	'.gg-log > .gg-empty { margin:0; padding:10px 12px; font-size:13px; line-height:1.5; }',
	// a few words to choose from as one row of buttons (the direction of a rule, the log's filter)
	'.gg-seg { display:inline-flex; flex:none; gap:2px; padding:3px; border-radius:8px; background:var(--gg-line-2); }',
	'.gg-adv .gg-seg-b { margin:0; padding:4px 11px; border:0; border-radius:6px; background:none; color:var(--gg-ink-2); font:inherit; font-size:12.5px; line-height:1.5; white-space:nowrap; cursor:pointer; }',
	'.gg-adv .gg-seg-b.is-on { background:var(--background-color-high); color:var(--gg-ink); font-weight:600; box-shadow:0 1px 2px rgb(0 0 0 / .08); }',
	'.gg-adv .gg-seg-b:focus-visible { outline:2px solid var(--gg-accent); outline-offset:1px; }',
	// the add bar on top of a list: what, where to, Add
	'.gg-adv .gg-rules-add { display:flex; flex-wrap:wrap; align-items:center; gap:8px; margin:0 0 14px; padding:12px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); }',
	'.gg-rules-add input, .gg-check-row input { flex:1 1 14em; min-width:0; max-width:26em; height:34px; border-radius:6px; }',
	'.gg-rules-add button { flex:0 0 auto; width:auto; min-width:0; }',
	'.gg-err { flex-basis:100%; color:var(--gg-bad-ink); }',
	'.gg-err:empty { display:none; } .gg-field-err { margin-top:5px; font-size:13px; line-height:1.45; }',
	// the rules: LuCI's table drawn as rows, the site with its state under it, where to, delete
	'#cbi-gatygo-rule .cbi-section-table, #cbi-gatygo-rule .cbi-section-table > tbody { display:flex; flex-direction:column; gap:6px; margin:0; border:0; background:none; }',
	'#cbi-gatygo-rule .cbi-section-table-titles, #cbi-gatygo-rule .cbi-section-table-descr { display:none; }',
	'#cbi-gatygo-rule .tr.cbi-section-table-row { display:grid; grid-template-columns:minmax(0,1fr) auto auto; grid-template-areas:"dom to x" "st to x"; align-items:center; column-gap:14px; min-height:56px; margin:0; padding:8px 10px 8px 14px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); }',
	'#cbi-gatygo-rule .tr.cbi-section-table-row > .td { display:block; width:auto; margin:0; padding:0; border:0; background:none; text-align:left; }',
	'#cbi-gatygo-rule .tr.cbi-section-table-row > .td::before { display:none; }',
	'#cbi-gatygo-rule .td[data-name="domain"] { grid-area:dom; min-width:0; }',
	'#cbi-gatygo-rule .td[data-name="_status"] { grid-area:st; min-width:0; font-size:12.5px; line-height:1.4; }',
	'#cbi-gatygo-rule .td[data-name="to"] { grid-area:to; }',
	'#cbi-gatygo-rule .td[data-name="to"] select { min-width:140px; height:32px; border-radius:6px; }',
	'#cbi-gatygo-rule .td.cbi-section-actions { grid-area:x; }',
	'#cbi-gatygo-rule .tr.gg-grp { display:block; margin:8px 0 0; padding:0; border:0; background:none; }',
	'#cbi-gatygo-rule .tr.gg-grp > .td { display:block; padding:0 0 0 2px; border:0; font-size:13px; font-weight:600; color:var(--gg-ink-2); }',
	'#cbi-gatygo-rule .tr.placeholder, #cbi-gatygo-rule .tr.placeholder > .td { display:block; position:static; height:auto; padding:6px 2px; border:0; background:none; text-align:left; line-height:1.5; }',
	'.gg-empty { font-style:normal; color:var(--gg-ink-3); }',
	'.gg-rule-d { font-size:14px; } .gg-rule-d.is-ip { font-family:ui-monospace,Menlo,Consolas,monospace; }',
	'.gg-adv .gg-rule-x { display:grid; place-items:center; width:32px; min-width:0; height:32px; margin:0; padding:0; line-height:1; font-size:15px; }',
	'.gg-st.is-works { color:var(--gg-ok-ink); } .gg-st.is-nochange { color:var(--gg-ink-3); } .gg-st.is-bad { color:var(--gg-bad-ink); }',
	// where a site goes now, under the rules
	'.gg-pane .cbi-section.gg-check { margin-top:22px; padding:14px 16px; border:1px solid var(--gg-line); border-radius:8px; background:color-mix(in srgb, var(--gg-line-2) 45%, var(--background-color-high)); }',
	'.gg-adv .gg-check h4 { margin:0 0 8px; padding:0; border:0; font-size:14px; font-weight:600; color:var(--gg-ink); }',
	'.gg-check-row { display:flex; flex-wrap:wrap; align-items:center; gap:8px; }',
	'.gg-check-res { margin-top:10px; font-size:13.5px; } .gg-check-res:empty { display:none; }',
	// the devices that go direct as rows: the name (a tag for a private MAC), address · MAC under it;
	// online or not; delete. Offline rows greyed.
	'#cbi-gatygo-device .cbi-section-table, #cbi-gatygo-device .cbi-section-table > tbody { display:flex; flex-direction:column; gap:6px; margin:0; border:0; background:none; }',
	'#cbi-gatygo-device .cbi-section-table-titles, #cbi-gatygo-device .cbi-section-table-descr { display:none; }',
	'#cbi-gatygo-device .tr.cbi-section-table-row { display:grid; grid-template-columns:minmax(0,1fr) auto auto; grid-template-areas:"dev now x"; align-items:center; column-gap:14px; min-height:56px; margin:0; padding:8px 10px 8px 14px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); }',
	'#cbi-gatygo-device .tr.cbi-section-table-row > .td { display:block; width:auto; margin:0; padding:0; border:0; background:none; text-align:left; }',
	'#cbi-gatygo-device .tr.cbi-section-table-row > .td::before { display:none; }',
	'#cbi-gatygo-device .td[data-name="_device"] { grid-area:dev; min-width:0; line-height:1.35; }',
	'#cbi-gatygo-device .td[data-name="_now"] { grid-area:now; }',
	'#cbi-gatygo-device .td.cbi-section-actions { grid-area:x; }',
	'#cbi-gatygo-device .tr.placeholder, #cbi-gatygo-device .tr.placeholder > .td { display:block; position:static; height:auto; padding:6px 2px; border:0; background:none; text-align:left; line-height:1.5; }',
	'.gg-dev-n { font-size:14px; font-weight:600; } .gg-noname { color:var(--gg-ink-3); font-weight:400; }',
	'.gg-dev-sub { margin-left:.5em; font-family:ui-monospace,Menlo,Consolas,monospace; font-size:11.5px; color:var(--gg-ink-3); white-space:nowrap; }',
	'#cbi-gatygo-device .gg-dev-sub { display:block; margin:2px 0 0; white-space:normal; overflow-wrap:anywhere; }',
	'.gg-tag { display:inline-block; margin-left:6px; padding:0 5px; border-radius:3px; background:var(--gg-warn-tint); color:var(--gg-warn-ink); font-size:11px; font-weight:400; line-height:1.6; vertical-align:1px; }',
	'.gg-now { display:inline-flex; align-items:center; gap:6px; font-size:12.5px; color:var(--gg-ink-2); white-space:nowrap; }',
	'.gg-now-dot { width:8px; height:8px; border-radius:50%; background:var(--gg-off); } .gg-now-dot.on { background:var(--gg-on); }',
	'#cbi-gatygo-device tr.gg-off .gg-dev-n, #cbi-gatygo-device tr.gg-off .gg-dev-sub { color:var(--gg-ink-3); }',
	'.gg-dev-add .cbi-dropdown { flex:1 1 16em; min-width:0; max-width:30em; }',
	// the gatygo app: its requests, then its devices as the rows above (name, address · MAC, the
	// apps; online; Forget)
	'.gg-req { display:flex; flex-wrap:wrap; align-items:center; gap:8px 12px; padding:10px 14px; border:1px solid var(--gg-warn-line); border-radius:8px; background:var(--gg-warn-tint); }',
	'.gg-req-t { flex:1 1 16em; min-width:0; line-height:1.35; } .gg-req .gg-dev-sub { display:block; margin:2px 0 0; white-space:normal; }',
	'.gg-adv .gg-dgrp { margin:22px 0 8px; padding:0; border:0; font-size:12px; line-height:1.4; font-weight:700; letter-spacing:.05em; text-transform:uppercase; color:var(--gg-ink-3); } .gg-adv [hidden] + .gg-dgrp { margin-top:0; }',
	'.gg-dgrp-h { display:flex; align-items:center; justify-content:space-between; gap:12px; margin:0 0 8px; } .gg-adv .gg-dgrp-h .gg-dgrp { margin:0; }',
	'.gg-apps { display:flex; flex-direction:column; gap:6px; }',
	'.gg-app { display:grid; grid-template-columns:minmax(0,1fr) auto auto; align-items:center; column-gap:14px; min-height:56px; padding:8px 10px 8px 14px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); }',
	'.gg-app-t { min-width:0; line-height:1.35; } .gg-app .gg-dev-sub { display:block; margin:2px 0 0; white-space:normal; overflow-wrap:anywhere; }',
	'.gg-app-p { display:block; margin-top:2px; font-size:12.5px; color:var(--gg-ink-2); }',
	'.gg-app.gg-off .gg-dev-n, .gg-app.gg-off .gg-dev-sub, .gg-app.gg-off .gg-app-p { color:var(--gg-ink-3); }',
	'.gg-app-note { margin:10px 0 0; font-size:12.5px; color:var(--gg-ink-3); }',
	// the account: the card while the app has neither a device nor a request, its button; a smaller one beside the heading
	'.gg-acct-c { display:flex; flex-wrap:wrap; align-items:center; gap:10px 14px; padding:12px 14px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); }',
	'.gg-acct-t { flex:1 1 16em; min-width:0; font-size:14px; line-height:1.45; color:var(--gg-ink); } .gg-acct-t span { display:block; font-size:13px; color:var(--gg-ink-2); }',
	'.gg-adv a.gg-acct { flex:none; display:inline-flex; align-items:center; gap:7px; padding:7px 14px; border:1px solid transparent; border-radius:5px; background:#16181d; color:#fff; font-size:13px; font-weight:600; line-height:1.45; white-space:nowrap; text-decoration:none; }',
	'.gg-adv a.gg-acct:hover { background:#2b2f38; } .gg-adv a.gg-acct:focus-visible { outline:2px solid var(--gg-accent); outline-offset:2px; } [data-darkmode="true"] .gg-adv a.gg-acct { border-color:#555; }',
	'.gg-adv .gg-dgrp-h a.gg-acct { padding:4px 10px; font-size:12.5px; }',
	'.gg-row-n.is-req { padding:1px 8px; border-radius:10px; background:var(--gg-warn-tint); color:var(--gg-warn-ink); font-weight:600; }',
	'@media (max-width:640px) { .gg-req-t { flex-basis:100%; } .gg-app { grid-template-columns:minmax(0,1fr) auto; row-gap:6px; } .gg-app .gg-now { grid-row:2; } }',
	// a device is two lines (name; address and MAC): the field and the list items fit both; the text
	// wraps rather than widens the list, and stays 13 px against LuCI's 16 px !important on a phone
	'.gg-dev-add .cbi-dropdown:not(.btn):not(.cbi-button) { height:auto; min-height:34px; }',
	'.gg-dev-add .cbi-dropdown > ul > li[display], .gg-dev-add .cbi-dropdown[open] > ul.dropdown > li { padding:5px 10px; font-size:13px !important; line-height:1.35; white-space:normal; }',
	'@media (max-width:640px) { .gg-dev-add .cbi-dropdown { flex-basis:100%; max-width:none; } }',
	// the routing: whose lists as cards; the lists chosen and where everything else goes as the settings'
	// fields; the categories in three groups; the provider's rules as the same groups without buttons
	'.gg-src { display:flex; flex-direction:column; gap:8px; } .gg-src-c { position:relative; display:grid; grid-template-columns:20px minmax(0,1fr) auto; gap:2px 12px; align-items:center; padding:12px 14px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); }',
	'.gg-src-c.is-on { border-color:var(--gg-accent); box-shadow:0 0 0 1px var(--gg-accent); } .gg-src-dot { width:16px; height:16px; box-sizing:border-box; border:1.5px solid var(--gg-ink-3); border-radius:50%; } .is-on > .gg-src-dot { border:5px solid var(--gg-accent); }',
	// the button is the name, its press area the whole card; the link stays above it
	'.gg-adv button.gg-src-b { margin:0; padding:0; border:0; background:none; box-shadow:none; color:var(--gg-ink); font:inherit; font-size:14px; font-weight:600; line-height:inherit; text-align:left; cursor:pointer; } .gg-src-b::after { content:""; position:absolute; inset:0; border-radius:8px; }',
	'.gg-adv button.gg-src-b:focus-visible { outline:none; } .gg-src-b:focus-visible::after { outline:2px solid var(--gg-accent); outline-offset:2px; }',
	'.gg-src-d { grid-column:2/-1; font-size:12.5px; line-height:1.45; color:var(--gg-ink-2); } .gg-src-s { font-size:12px; color:var(--gg-ink-3); white-space:nowrap; }',
	'.gg-adv a.gg-src-a { position:relative; z-index:1; color:var(--gg-accent-ink); font-size:12.5px; overflow-wrap:anywhere; }',
	'.gg-rt-f { display:grid; grid-template-columns:190px minmax(0,1fr); gap:4px 18px; padding:14px 0; border-top:1px solid var(--gg-line); } .gg-rt-f > label, .gg-rt-l { padding-top:6px; font-size:13.5px; line-height:18px; color:var(--gg-ink); text-align:left; }',
	'.gg-rt-line { display:flex; flex-wrap:wrap; gap:8px; align-items:center; } .gg-adv .gg-rt-line select { width:auto; min-width:210px; max-width:100%; height:34px; border-radius:6px; margin:0; }',
	'.gg-rt-small { margin-top:5px; font-size:12.5px; line-height:1.45; color:var(--gg-ink-2); } .gg-rt-small .cbi-button { margin-left:8px; }',
	'.gg-rt-h { display:flex; align-items:center; justify-content:space-between; gap:12px; margin:16px 0 8px; } .gg-rt-h p { margin:0; font-size:13px; line-height:1.45; color:var(--gg-ink-2); }',
	'.gg-rt-g { display:grid; grid-template-columns:172px minmax(0,1fr); gap:8px 18px; align-items:start; padding:12px 14px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); margin-bottom:6px; }',
	'.gg-adv .gg-rt-g h4 { margin:0; padding:0; border:0; font-size:14px; line-height:28px; font-weight:600; color:var(--gg-ink); } .gg-rt-g h4 i { display:inline-block; width:1.3em; font-style:normal; font-weight:400; color:var(--gg-ink-3); }',
	'.gg-chips { display:flex; flex-wrap:wrap; gap:6px; min-width:0; } .gg-chip { display:inline-flex; align-items:center; gap:6px; min-height:28px; padding:0 4px 0 10px; border-radius:6px; background:var(--gg-line-2); font-size:13px; color:var(--gg-ink); } .gg-chip em { font-style:normal; font-size:11.5px; color:var(--gg-ink-3); } .gg-chip .gg-tag { margin:0; } .is-view .gg-chip { padding:0 10px; }',
	'.gg-adv button.gg-chip-x { display:grid; place-items:center; width:20px; min-width:0; height:20px; margin:0; padding:0; border:0; border-radius:4px; background:none; box-shadow:none; color:var(--gg-ink-3); font:inherit; line-height:1; cursor:pointer; }',
	'.gg-adv button.gg-chip-add { height:28px; margin:0; padding:0 10px; border:1px dashed var(--gg-ink-3); border-radius:6px; background:none; box-shadow:none; color:var(--gg-accent-ink); font:inherit; font-size:13px; line-height:1; cursor:pointer; }',
	'.gg-adv button.gg-chip-more { height:28px; margin:0; padding:0 6px; border:0; background:none; box-shadow:none; color:var(--gg-accent-ink); font:inherit; font-size:13px; line-height:1; cursor:pointer; }',
	'.gg-adv .gg-chips button:disabled { opacity:.5; cursor:default; } .gg-adv .gg-chips button:focus-visible { outline:2px solid var(--gg-accent); outline-offset:1px; }',
	'.gg-chip-list { flex-basis:100%; margin-top:4px; padding-top:8px; border-top:1px solid var(--gg-line); font-size:13px; line-height:1.7; color:var(--gg-ink-2); overflow-wrap:anywhere; }',
	'.gg-pick { grid-column:1/-1; min-width:0; border:1px solid var(--gg-line); border-radius:8px; overflow:hidden; } .gg-adv .gg-pick input[type="text"] { width:calc(100% - 20px); max-width:none; height:34px; margin:10px; border-radius:6px; }',
	'.gg-pick-l { max-height:330px; overflow:auto; } .gg-pick-l > p { margin:0; padding:0 12px 10px; font-size:13px; }',
	'.gg-pick-o { display:grid; grid-template-columns:20px minmax(0,1fr) auto; gap:0 10px; align-items:center; margin:0; padding:8px 12px; border-top:1px solid var(--gg-line-2); font-size:13px; color:var(--gg-ink); } .gg-pick-o b { font-weight:500; } .gg-pick-o em { font-style:normal; font-size:12px; color:var(--gg-ink-3); }',
	'.gg-adv .gg-pick-o input[type="checkbox"] { width:15px; height:15px; margin:0; } .gg-pick-o.is-off { color:var(--gg-ink-3); } .gg-pick-f { display:flex; justify-content:flex-end; gap:8px; padding:10px 12px; border-top:1px solid var(--gg-line); }',
	'.gg-rt-note { margin:0 0 14px; padding:12px 14px; border:1px solid var(--gg-line); border-radius:8px; background:var(--gg-line-2); font-size:13.5px; line-height:1.5; color:var(--gg-ink); } .gg-rt-note.is-warn { border-color:var(--gg-warn-line); background:var(--gg-warn-tint); color:var(--gg-warn-ink); }',
	'.gg-adv .gg-rt-note a { color:var(--gg-accent-ink); } .gg-rt-rest { line-height:28px; font-size:13.5px; color:var(--gg-ink); }',
	'@media (max-width:640px) { .gg-rt-f, .gg-rt-g { grid-template-columns:minmax(0,1fr); } .gg-rt-f > label, .gg-rt-l { font-weight:600; padding:0; } .gg-rt-small .cbi-button { display:block; margin:8px 0 0; } .gg-adv .gg-rt-line select { width:100%; } .gg-rt-h { flex-direction:column; align-items:stretch; } .gg-src-c { grid-template-columns:20px minmax(0,1fr); } .gg-src-s { grid-column:2; } }',
	// a phone: one column as the main page; the way back on top, the list folded to the section shown
	// (a tap unfolds it on the side's band), the versions at the bottom of the card
	'@media (max-width:860px) {',
	'  .gg-adv .gg-card.has-side { display:flex; flex-direction:column; }',
	'  .gg-side { display:contents; }',
	'  .gg-adv a.gg-home { order:1; margin:12px 12px 0; }',
	'  .gg-list { order:2; padding:8px 12px 12px; border-bottom:1px solid var(--gg-line); }',
	'  .gg-list.is-open { background:var(--gg-side); }',
	'  .gg-list.is-folded .gg-row:not(.is-on) { display:none; }',
	'  .gg-list.is-folded .gg-row.is-on .gg-row-desc { display:none; } .gg-list.is-folded .gg-row.is-on .gg-row-more { display:block; font-size:12px; color:var(--gg-ink-3); }',
	'  .gg-row.is-on .gg-row-chev { display:grid; } .gg-row-chev svg + svg { display:none; } .gg-list.is-open .gg-row-chev svg { display:none; } .gg-list.is-open .gg-row-chev svg + svg { display:block; }',
	'  .gg-main { order:3; padding-bottom:24px; }',
	'  .gg-side-foot { order:4; margin-top:0; background:var(--gg-side); border-radius:0 0 7px 7px; } }',
	'@media (max-width:640px) {',
	'  .gg-main { padding:16px 16px 20px; }',
	'  .gg-adv .gg-title { font-size:20px; }',
	'  .gg-pane .cbi-section-node > .cbi-value { grid-template-columns:minmax(0,1fr); gap:6px; padding:12px 0; }',
	'  .gg-pane .cbi-value > .cbi-value-title { padding-top:0; font-weight:600; }',
	'  .gg-pane .cbi-value-field select, .gg-pane .cbi-value-field input[type="text"] { width:100%; max-width:none; }',
	'  .gg-savebar { display:grid; grid-template-columns:auto minmax(0,1fr); } .gg-savebar-hint { grid-column:1 / -1; } .gg-savebar .cbi-button { min-width:0; white-space:normal; }',
	'  .gg-adv .gg-rules-add { flex-direction:column; align-items:stretch; } .gg-rules-add input { max-width:none; flex:none; }',
	// LuCI's 3 px on the sides push the field out of the bar's padding, or leave the button narrower
	'  .gg-adv .gg-rules-add > * { margin-left:0; margin-right:0; }',
	'  .gg-seg { display:flex; } .gg-adv .gg-seg-b { flex:1 1 0; min-width:max-content; padding:5px 3px; }',
	'  #cbi-gatygo-rule .tr.cbi-section-table-row { grid-template-columns:minmax(0,1fr) auto; grid-template-areas:"dom x" "st x" "to to"; row-gap:8px; }',
	'  #cbi-gatygo-rule .td[data-name="to"] select { width:100%; }',
	'  .gg-bk { flex-direction:column; align-items:stretch; } .gg-bk > div { flex:none; }',
	'  .gg-logbar .gg-seg { flex-basis:100%; margin:0; } .gg-logbar .cbi-button { flex:1 1 auto; }',
	'  .gg-ll { grid-template-columns:auto auto minmax(0,1fr); } .gg-ll-m { grid-column:1 / -1; } }'
].join('\n');

// Tabler icons (MIT), as on the main page: [stroke width, paths…]
var ICONS = {
	download: [ 2.2, 'M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2 -2v-2', 'M7 11l5 5l5 -5', 'M12 4l0 12' ],
	link: [ 1.8, 'M9 15l6 -6', 'M11 6l.463 -.536a5 5 0 0 1 7.071 7.072l-.534 .464', 'M13 18l-.397 .534a5.068 5.068 0 0 1 -7.127 0a4.972 4.972 0 0 1 0 -7.071l.524 -.463' ],
	route: [ 1.8, 'M21 17h-5.397a5 5 0 0 1 -4.096 -2.133l-.514 -.734a5 5 0 0 0 -4.096 -2.133h-3.897', 'M21 7h-5.395a5 5 0 0 0 -4.098 2.135l-.51 .73a5 5 0 0 1 -4.097 2.135h-3.9', 'M18 10l3 -3l-3 -3', 'M18 20l3 -3l-3 -3' ],
	listCheck: [ 1.8, 'M3.5 5.5l1.5 1.5l2.5 -2.5', 'M3.5 11.5l1.5 1.5l2.5 -2.5', 'M3.5 17.5l1.5 1.5l2.5 -2.5', 'M11 6l9 0', 'M11 12l9 0', 'M11 18l9 0' ],
	devices: [ 1.8, 'M13 9a1 1 0 0 1 1 -1h6a1 1 0 0 1 1 1v10a1 1 0 0 1 -1 1h-6a1 1 0 0 1 -1 -1v-10z', 'M18 8v-3a1 1 0 0 0 -1 -1h-13a1 1 0 0 0 -1 1v12a1 1 0 0 0 1 1h9', 'M16 9h2' ],
	log: [ 1.8, 'M14 3v4a1 1 0 0 0 1 1h4', 'M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2z', 'M9 9h1', 'M9 13h6', 'M9 17h6' ],
	tune: [ 1.8, 'M12 6a2 2 0 1 0 4 0a2 2 0 1 0 -4 0', 'M4 6h8', 'M16 6h4', 'M6 12a2 2 0 1 0 4 0a2 2 0 1 0 -4 0', 'M4 12h2', 'M10 12h10', 'M15 18a2 2 0 1 0 4 0a2 2 0 1 0 -4 0', 'M4 18h11', 'M19 18h1' ],
	save: [ 1.8, 'M6 4h10l4 4v10a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-12a2 2 0 0 1 2 -2', 'M10 14a2 2 0 1 0 4 0a2 2 0 1 0 -4 0', 'M14 4l0 4l-6 0l0 -4' ],
	back: [ 2.2, 'M5 12h14', 'M5 12l6 6', 'M5 12l6 -6' ],
	chevronDown: [ 2, 'M6 9l6 6l6 -6' ],
	chevronUp: [ 2, 'M6 15l6 -6l6 6' ]
};

// NAME's icon, SIZE px; width and height are attributes: it never grows when the styles are missing
function icon(name, size) {
	var i = ICONS[name], ns = 'http://www.w3.org/2000/svg', svg = document.createElementNS(ns, 'svg');
	var attrs = { 'width': size, 'height': size, 'viewBox': '0 0 24 24', 'fill': 'none', 'stroke': 'currentColor', 'stroke-width': i[0],
		'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true' };
	for (var k in attrs) svg.setAttribute(k, attrs[k]);
	i.slice(1).forEach(function(d) { var p = document.createElementNS(ns, 'path'); p.setAttribute('d', d); svg.appendChild(p); });
	return svg;
}

// the full symbol's routes (docs/logo/gatygo-symbol.svg)
var SYMBOL = 'M106 69H118Q131.6 69 141.6 80.1Q146.5 85.6 153.7 98.8Q159.5 109.6 162.7 113.1Q166.2 117 170 117H236V139H170Q166.2 139 162.7 142.9Q159.5 146.4 153.7 157.2Q146.5 170.4 141.6 175.9Q131.6 187 118 187H62Q57.4 187 54.2 183.8Q51 180.6 51 176Q51 171.4 54.2 168.2Q57.4 165 62 165H118Q121.8 165 125.3 161.1Q128.5 157.6 134.3 146.8Q136.7 142.5 138.7 139H82Q77.4 139 74.2 135.8Q71 132.6 71 128Q71 123.4 74.2 120.2Q77.4 117 82 117H138.7Q136.7 113.5 134.3 109.2Q128.5 98.4 125.3 94.9Q121.8 91 118 91H106Q101.4 91 98.2 87.8Q95 84.6 95 80Q95 75.4 98.2 72.2Q101.4 69 106 69Z';

// The gatygo mark (docs/logo), as main.js draws it: an amber tile, three routes that merge and leave
// through the right wall; FULL: the full symbol with its margins, for the account's button
function mark(size, full) {
	var ns = 'http://www.w3.org/2000/svg', svg = document.createElementNS(ns, 'svg');
	var el = function(tag, attrs) {
		var n = document.createElementNS(ns, tag);
		for (var k in attrs) n.setAttribute(k, attrs[k]);
		return svg.appendChild(n);
	};
	[ [ 'width', size ], [ 'height', size ], [ 'viewBox', full ? '0 0 256 256' : '20 20 216 216' ], [ 'aria-hidden', 'true' ] ]
		.forEach(function(a) { svg.setAttribute(a[0], a[1]); });
	el('rect', { 'x': 20, 'y': 20, 'width': 216, 'height': 216, 'rx': 52, 'fill': '#ffb020' });
	if (full) {
		el('path', { 'fill': '#16181d', 'd': SYMBOL });
		return svg;
	}
	var line = { 'fill': 'none', 'stroke': '#16181d', 'stroke-width': 32, 'stroke-linecap': 'round' };
	[ 'M104 72H114C143 72 143 128 172 128', 'M54 184H114C143 184 143 128 172 128', 'M78 128H176' ]
		.forEach(function(d) { line.d = d; el('path', line); });
	line.d = 'M172 128H236'; line['stroke-linecap'] = 'butt';
	el('path', line);
	return svg;
}

// the sections of the page, in the side list's order
var SECTION_KEYS = [ 'subscription', 'routing', 'rules', 'devices', 'log', 'advanced', 'backup' ];

// Whose lists the user can choose (lib/routing.sh): the name, the project on GitHub, about how many MB
// and whether they are kept in memory, and the set recommended for them
var AUTHORS = {
	'roscomvpn': { name: 'RoscomVPN', repo: 'hydraponique/roscomvpn-routing', mb: 0.35, ram: false, set: { rest: 'proxy',
		block: [ 'geosite:win-spy', 'geosite:category-ads' ], proxy: [ 'geosite:youtube', 'geosite:telegram' ], direct: [ 'geosite:category-ru', 'geosite:whitelist', 'geoip:direct' ] } },
	'allow-domains': { name: 'allow-domains', repo: 'itdoginfo/allow-domains', mb: 0.1, ram: false, set: { rest: 'direct',
		block: [], proxy: [ 'geosite:russia-inside' ], direct: [] } },
	'loyalsoldier': { name: 'Loyalsoldier', repo: 'Loyalsoldier/v2ray-rules-dat', mb: 28, ram: true, set: { rest: 'proxy',
		block: [], proxy: [], direct: [ 'geosite:category-ru', 'geosite:category-gov-ru', 'geosite:category-bank-ru', 'geoip:ru' ] } }
};

// where a category can go, in the order xray checks them
var GROUPS = [ 'block', 'proxy', 'direct' ];

// a category as the router takes it (lib/routing.sh)
function isCategory(c) { return /^(geosite|geoip):[a-z0-9_.!@-]+$/.test(c); }

// numbers and dates as the page's language writes them, not the browser's
var LANG = (document.documentElement.lang || '').replace(/_/g, '-') || undefined;
function fmtNum(n, opts) { return n.toLocaleString(LANG, opts); }
function fmtDate(epoch) { return new Date(epoch * 1000).toLocaleDateString(LANG); }

// MB with two digits that say something: 0.35, 28
function fmtMb(n) { return _('%s MB').format(fmtNum(n, { maximumSignificantDigits: 2 })); }

function accountLink(size) {
	return E('a', { 'class': 'gg-acct', 'data-key': 'account', 'href': ACCOUNT, 'target': '_blank', 'rel': 'noopener' }, [ mark(size, true), _('My account ↗') ]);
}

function authorLink(source) {
	var repo = 'github.com/' + AUTHORS[source].repo;
	return E('a', { 'class': 'gg-src-a', 'href': 'https://' + repo, 'target': '_blank', 'rel': 'noopener' }, [ repo + ' ↗' ]);
}

// SAVED (the section the browser tab remembers) when it is one of them, else the first
function sectionKey(saved) {
	return SECTION_KEYS.indexOf(saved) >= 0 ? saved : 'subscription';
}

// a write refused for lack of room on the flash
function noRoom() { return _('The router’s flash memory is probably full. Remove packages you do not need and try again.'); }

// Why the router did not restore the settings or delete the subscription, by its answer R
function whyFailed(r) {
	return (r && r.code == 'no_memory') ? _('The router ran out of memory. Reboot the router and try again.')
		: (r && r.code == 'no_room') ? noRoom() : (r && r.message) || '';
}

// Restore the backup B (DATA, the file as it is), after a question that says what is in it. The
// router writes the settings while the page waits and applies them in the background: the main page
// shows how it goes.
function confirmRestore(b, data) {
	var count = function(l) { return Array.isArray(l) ? l.length : 0; };
	var rules = count(b.rules) + count(b.blocks), devices = count(b.devices) + count(b.apps);
	var link = String(b.main.sub_url || ''), here = uci.get('gatygo', 'main', 'sub_url') || '';
	var note = E('p', { 'role': 'alert' });
	var cancel = E('button', { 'class': 'btn cbi-button cbi-button-neutral', 'click': ui.hideModal }, _('Cancel'));
	var go = E('button', { 'class': 'btn cbi-button cbi-button-action important' }, _('Restore'));
	var back = function(text) { dom.content(note, [ text ]); go.disabled = cancel.disabled = false; };
	go.addEventListener('click', function() {
		go.disabled = cancel.disabled = true;
		dom.content(note, E('span', { 'class': 'spinning' }, _('Restoring…')));
		callRestore(data).then(function(r) {
			var res = r && r.result;
			// this session's changes not applied yet would come back over the restored settings
			if (res == 'ok') return L.resolveDefault(callUciRevert('gatygo'), null).then(function() { window.location.href = L.url('admin/services/gatygo'); });
			back(res == 'busy' ? _('The settings cannot be restored now: the router is updating the subscription or applying settings. Try again in a minute.')
				: res == 'not_backup' ? _('The router did not accept the file: it is not a gatygo backup.')
				: _('The settings could not be restored.') + ' ' + whyFailed(r));
		}).catch(function(e) { back(_('The router did not answer: %s').format((e && e.message) || e)); });
	});
	ui.showModal(_('Restore the settings?'), [
		E('p', {}, [ _('Saved on %s, gatygo %s.').format(fmtDate(+b.time || 0), b.version || '?'), ' ',
			_('My rules: %d, devices: %d.').format(rules, devices) ]),
		E('p', {}, _('The current gatygo settings, the routing, My rules and the devices will be replaced with those in the file.')),
		(link && link != here) ? E('p', {}, _('The file has another subscription or key. The VPN will stop, the subscription will be downloaded, then the VPN will start again.')) : '',
		!link ? E('p', {}, _('The file has no subscription. The VPN will stop.')) : '',
		note,
		E('div', { 'class': 'right' }, [ cancel, ' ', go ])
	]);
}

// A choice of a few words as one row of buttons, a radio group: arrow keys move the choice.
// CHOICES [[value, text]…], VALUE the one chosen, LABEL the group's name for a screen reader,
// ONCHANGE(value) after a change. {node, value()}.
function segmented(choices, value, label, onchange) {
	var cur = value, btns = [];
	var pick = function(v, focus, quiet) {
		cur = v;
		btns.forEach(function(b) {
			var on = (b.getAttribute('data-value') == v);
			b.setAttribute('aria-checked', on ? 'true' : 'false');
			b.tabIndex = on ? 0 : -1;
			b.classList.toggle('is-on', on);
			if (on && focus) b.focus();
		});
		if (!quiet && onchange) onchange(v);
	};
	choices.forEach(function(c) {
		btns.push(E('button', { 'type': 'button', 'role': 'radio', 'class': 'gg-seg-b', 'data-value': c[0],
			'click': function() { pick(c[0]); } }, [ c[1] ]));
	});
	var node = E('div', { 'class': 'gg-seg', 'role': 'radiogroup', 'aria-label': label }, btns);
	node.addEventListener('keydown', function(ev) {
		var d = (ev.key == 'ArrowRight' || ev.key == 'ArrowDown') ? 1 : (ev.key == 'ArrowLeft' || ev.key == 'ArrowUp') ? -1 : 0;
		if (!d) return;
		ev.preventDefault();
		var i = choices.map(function(c) { return c[0]; }).indexOf(cur);
		pick(choices[(i + d + choices.length) % choices.length][0], true);
	});
	pick(value, false, true);
	return { node: node, value: function() { return cur; } };
}

// a connection cap as typed: empty (the daemon's default) or a whole number from LO to HI
function wholeIn(v, lo, hi) {
	if (v == null || v === '') return true;
	// a leading zero is no count to the daemon (lib/config.sh gatygo_cfg_count): it takes its default
	return /^[1-9][0-9]*$/.test(v) && +v >= lo && +v <= hi;
}

// the resolver outside the tunnel as typed: empty, or one host's IPv4 address written exactly as the
// daemon reads it (lib/dns.sh, addr.sh); a value the page would read only after tidying it the
// daemon passes over for the WAN's DNS
function resolverOk(v) {
	return !v || deviceIp(v) === v;
}

// the main page's words for a moment and a span of time (main.js)
function fmtDuration(sec) {
	sec = Math.max(0, Math.floor(sec));
	var d = Math.floor(sec / 86400), h = Math.floor(sec % 86400 / 3600), m = Math.floor(sec % 3600 / 60);
	if (d > 0) return _('%d d %d h').format(d, h);
	if (h > 0) return _('%d h %d min').format(h, m);
	return _('%d min').format(m);
}

function fmtAgo(epoch) {
	var s = Math.floor(Date.now() / 1000) - epoch, n;
	if (s < 60) return _('just now');
	if (s < 3600) { n = Math.floor(s / 60); return N_(n, '%d minute ago', '%d minutes ago').format(n); }
	if (s < 86400) { n = Math.floor(s / 3600); return N_(n, '%d hour ago', '%d hours ago').format(n); }
	n = Math.floor(s / 86400); return N_(n, '%d day ago', '%d days ago').format(n);
}

function fmtIn(epoch) {
	return fmtDuration(epoch - Math.floor(Date.now() / 1000));
}

// https://panel.example.com/sub/AbCdEfGhIjKl -> https://panel.example.com/sub/AbCd***IjKl:
// the server is readable, the secret part of the link is not
function maskUrl(u) {
	var b = /^(vmess|ss):\/\/([^?#@]+)(\?[^#@]*)?(#.*)?$/.exec(u);
	if (b) {
		// a key that is all base64: v2rayN's vmess, the older ss
		try {
			var text = new TextDecoder().decode(Uint8Array.from(atob(b[2].replace(/\/$/, '').replace(/-/g, '+').replace(/_/g, '/')), function(c) { return c.charCodeAt(0); }));
			var j = b[1] == 'vmess' ? JSON.parse(text) : null;
			if (j) return 'vmess://***@' + j.add + ':' + j.port + (j.ps ? ' ' + j.ps : '');
			if (text.indexOf('@') < 0) return 'ss://***';
			u = 'ss://***@' + text.slice(text.lastIndexOf('@') + 1) + (b[4] || '');
		} catch (e) { return b[1] + '://***'; }
	}
	// a key: the server and its name are readable, the user's ID or password and the rest are not
	var k = /^(vless|vmess|trojan|ss|hysteria2|hy2):\/\/[^?#]*@([^?#\/]+)[^#]*(#.*)?$/.exec(u);
	if (k) {
		var name = (k[3] || '').slice(1);
		try { name = decodeURIComponent(name); } catch (e) { }
		return k[1] + '://***@' + k[2] + (name ? ' ' + name : '');
	}
	var m = /^(https?:\/\/[^\/]+\/(?:.*\/)?)([^\/]*)$/.exec(u);
	if (!m) return u.slice(0, 8) + '***';
	return m[1] + (m[2].length > 10 ? m[2].slice(0, 4) + '***' + m[2].slice(-4) : '***');
}

// Delete the subscription. A fresh status picks the words: the VPN may have started or stopped
// since the page opened, and a VPN that failed may keep the LAN closed until the delete.
// Afterwards the main page shows the setup screen; the settings, rules and devices stay.
function confirmForget() {
	var main = L.url('admin/services/gatygo');
	return callStatus().then(function(st) {
		var live = st.running === true, wait = st.geo && st.geo.wait;
		// (crash.direct: the daemon gave the regular internet back)
		var closed = !live && ((st.refused && st.refused.block) || (wait && wait.block) || (st.crashed != null && !(st.crash && st.crash.direct)));
		var label = live ? _('Stop and delete') : _('Delete');
		var note = E('p', {});
		var cancel = E('button', { 'class': 'btn cbi-button cbi-button-neutral', 'click': ui.hideModal }, _('Cancel'));
		var go = E('button', { 'class': 'btn cbi-button cbi-button-negative important' }, label);
		var back = function(text) {
			dom.content(note, text);
			go.disabled = cancel.disabled = false;
			go.textContent = label;
		};
		// Deleted: only now drop this session's pending gatygo changes (Save without Apply), which
		// would put the old link back; a delete that did not happen leaves them as they were.
		var done = function() {
			return L.resolveDefault(callUciRevert('gatygo'), null).then(function() { window.location.href = main; });
		};
		// The request may give up (LuCI after 20 s, rpcd after 30 s) on a slow stop that still
		// completes: trust the status, not the error. forget holds the update lock while it works, so
		// `updating` says it is not over yet: ask again every 2 s, for up to 90 s.
		var afterError = function(text, left) {
			return L.resolveDefault(callStatus(), {}).then(function(now) {
				if (now.configured === false) return done();
				else if (now.updating === true && left > 0)
					return new Promise(function(resolve) { window.setTimeout(resolve, 2000); }).then(function() { return afterError(text, left - 1); });
				else back(text);
			});
		};
		// Busy: an update, or a delete pressed in another tab. While the modal stays open and idle,
		// follow the status for up to 90 s and go along when the subscription is gone.
		var watch = function(left) {
			window.setTimeout(function() {
				if (left <= 0 || !document.body.contains(note) || go.disabled) return;
				L.resolveDefault(callStatus(), {}).then(function(now) {
					if (now.configured === false && !go.disabled) done();
					else watch(left - 1);
				});
			}, 2000);
		};
		go.addEventListener('click', function() {
			go.disabled = cancel.disabled = true;
			go.textContent = _('Deleting…');
			dom.content(note, '');
			callForget().then(function(r) {
				if (r && r.result == 'ok') return done();
				else if (r && r.result == 'busy') {
					back(_('The subscription cannot be deleted now: the router is updating the subscription or applying settings. Try again in a minute.'));
					watch(45);
				}
				else return afterError([ _('The subscription could not be deleted.'), E('br'), whyFailed(r) ], 45);
			}).catch(function(e) {
				return afterError([ _('The subscription could not be deleted.'), E('br'), String((e && e.message) || e) ], 45);
			});
		});
		ui.showModal(_('Delete the subscription?'), [
			E('p', {}, (live ? _('The VPN will stop, the internet will go on working without the VPN.') + ' '
				: closed ? _('After the delete the internet will work without the VPN.') + ' ' : '') + _('The other gatygo settings stay.')),
			note,
			E('div', { 'class': 'right' }, [ cancel, ' ', go ])
		]);
	}).catch(function(e) {
		ui.addNotification(null, E('p', {}, [ _('The router did not answer: %s').format((e && e.message) || e) ]), 'error');
	});
}

// "https://Example.com:8443/x", "пример.рф", " example.com " -> the domain the router checks
// (lib/rules.sh): lowercase, punycode, no scheme, port or path; null when it is not one
function normDomain(s) {
	s = (s || '').trim();
	if (!s) return null;
	if (!/^[a-z][a-z0-9+.-]*:\/\//i.test(s)) s = 'http://' + s;
	var h;
	try { h = new URL(s).hostname; } catch (e) { return null; }
	h = h.replace(/\.$/, '');
	if (h.length > 253 || /\.\d+$/.test(h)
	    || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(h))
		return null;
	return h;
}

// " 203.0.113.7/24 ", "2001:DB8::1", "http://[2001:db8::1]/" -> the address or subnet in the one
// form the router stores and compares (lib/addr.sh): IPv4 without leading zeros, IPv6 per RFC 5952,
// host bits zeroed, no /32 or /128; null when it is not one. A link's host is taken as typed: the
// URL parser would read 010.1.1.1 as octal and 1.2.3 as 1.2.0.3.
function normAddr(s) {
	var dec = function(x, max) { return /^(0|[1-9]\d{0,2})$/.test(x) && +x <= max ? +x : -1; };
	s = (s || '').trim().toLowerCase();
	var link = /^[a-z][a-z0-9+.-]*:\/\/(?:[^@\/?#]*@)?(\[[^\]]*\]|[^:\/?#]*)/.exec(s);
	if (link) s = link[1].replace(/^\[(.*)\]$/, '$1');
	var p = s.split('/'), m = -1;
	if (p.length > 2) return null;
	if (p.length == 2 && (m = dec(p[1], 128)) < 0) return null;
	s = p[0];
	if (s.indexOf(':') < 0) {
		var q = s.split('.'), n = 0;
		if (q.length != 4 || m > 32) return null;
		for (var i = 0; i < 4; i++) {
			var o = dec(q[i], 255);
			if (o < 0) return null;
			n = n * 256 + o;
		}
		if (m < 0) m = 32;
		var b = Math.pow(2, 32 - m);
		n = Math.floor(n / b) * b;
		var a = [ Math.floor(n / 16777216), Math.floor(n / 65536) % 256, Math.floor(n / 256) % 256, n % 256 ].join('.');
		return m < 32 ? a + '/' + m : a;
	}
	if (!/^[0-9a-f:]+$/.test(s)) return null;
	var halves = s.split('::');
	if (halves.length > 2) return null;
	var groups = function(h) { return h == '' ? [] : h.split(':'); };
	var l = groups(halves[0]), r = halves.length == 2 ? groups(halves[1]) : [];
	if (halves.length == 2 ? l.length + r.length > 7 : l.length != 8) return null;
	if (l.concat(r).some(function(x) { return !/^[0-9a-f]{1,4}$/.test(x); })) return null;
	var g = l.concat(new Array(8 - l.length - r.length).fill('0'), r).map(function(x) { return parseInt(x, 16); });
	if (m < 0) m = 128;
	for (var k = 0; k < 8; k++) {
		var bits = m - k * 16;
		if (bits <= 0) g[k] = 0;
		else if (bits < 16) g[k] = Math.floor(g[k] / Math.pow(2, 16 - bits)) * Math.pow(2, 16 - bits);
	}
	// the longest run of two or more zero groups becomes "::", the first of equal ones
	var bs = -1, bl = 1;
	for (var j = 0, rs = -1; j <= 8; j++) {
		if (j < 8 && g[j] == 0) { if (rs < 0) rs = j; continue; }
		if (rs >= 0 && j - rs > bl) { bs = rs; bl = j - rs; }
		rs = -1;
	}
	var hex = function(a) { return a.map(function(x) { return x.toString(16); }).join(':'); };
	var out = bs < 0 ? hex(g) : hex(g.slice(0, bs)) + '::' + hex(g.slice(bs + bl));
	return m < 128 ? out + '/' + m : out;
}

// what is typed or pasted to find the categories that hold it -> the one address or site to ask the router
// for, or a subnet (it has a "/"); null for anything else. More than a rule takes: an address with a port, a
// path or in brackets, an IPv4 address written as ::ffff:1.2.3.4, a site as *.example.com
function normFind(s) {
	var m = /^\[?([\da-f:.]+?)\]?\/(\d*)$/i.exec(s = s.trim());
	s = (m ? m[1] : s).replace(/(^|\[)::ffff:(\d+\.\d+\.\d+\.\d+)/i, '$1$2').replace(/^([a-z]+:\/\/)?\*\./i, '$1');
	var found = normAddr(s) || normAddr('http://' + s) || normDomain(s);
	// a mask, one too long for the address too, makes a subnet of it; the mask of one address does not
	return (m && m[2] && normAddr(found) && +m[2] != (m[1].indexOf(':') < 0 ? 32 : 128)) ? found + '/' + m[2] : found;
}

// "8C-79-F5-1A-22-0B" -> "8c:79:f5:1a:22:0b": a device's MAC in the one form the router stores
// (lib/devices.sh): ':' or '-' (not both), any case; null for anything else, a multicast or an
// all-zero MAC included
function normMac(s) {
	s = (s || '').trim();
	if (/:.*-|-.*:/.test(s)) return null;
	s = s.toLowerCase().replace(/-/g, ':');
	if (!/^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/.test(s) || /^.[13579bdf]/.test(s) || s == '00:00:00:00:00:00') return null;
	return s;
}

// a device's own IPv4 address as the router takes it (lib/devices.sh): one address, outside
// 0.0.0.0/8, 127.0.0.0/8 and 224.0.0.0/3; null otherwise
function deviceIp(s) {
	var a = normAddr(s), o = a ? +a.split('.')[0] : 0;
	return a && /^\d+\.\d+\.\d+\.\d+$/.test(a) && o > 0 && o != 127 && o < 224 ? a : null;
}

// a MAC its device set itself (a phone's private Wi-Fi address): it may change
function privateMac(m) { return /^.[2367abef]/.test(m || ''); }

// a device in the list of the ones the router knows: by its MAC, or by its address when its MAC
// stands for several devices (a repeater)
function deviceKey(dv) { return dv.shared ? dv.ip : dv.mac; }

// what Add saves for V, a device's key in the list or a MAC or an address typed, of DEVICES the
// router knows: {mac, ip, name} to go by the MAC, {ip, name} by the address; null when V is
// neither. A typed address of a device the router knows goes by its MAC, with the router's name; a
// typed MAC that never reaches the router (a device behind a repeater, by its lease: lease_mac of
// lib/devices.sh) by the address of that lease.
function deviceRec(v, devices) {
	var dv = devices.filter(function(x) { return deviceKey(x) == v; })[0], mac, ip;
	var known = function(f) { return devices.filter(function(x) { return !x.shared && f(x); })[0]; };
	if (dv) return dv.shared ? { ip: dv.ip, name: dv.name } : { mac: dv.mac, ip: dv.ip, name: dv.name };
	if ((mac = normMac(v))) {
		if ((dv = known(function(x) { return x.mac == mac; }))) return { mac: mac, ip: dv.ip, name: dv.name };
		dv = devices.filter(function(x) { return x.shared && x.lease_mac == mac; })[0];
		return dv ? { ip: dv.ip, name: dv.name } : { mac: mac };
	}
	if ((ip = deviceIp(v))) {
		dv = known(function(x) { return x.ip == ip; });
		return dv ? { mac: dv.mac, ip: ip, name: dv.name } : { ip: ip };
	}
	return null;
}

// what is typed in the rules row or the check: {ip} for an address or subnet, else {domain}; null
// when it is neither
function normEntry(s) {
	var a = normAddr(s);
	if (a) return { ip: a };
	var d = normDomain(s);
	return d ? { domain: d } : null;
}

// proxy | direct | block, as the router answers (lib/route.sh)
function routeWord(to) {
	return { proxy: _('through the VPN'), direct: _('direct'), block: _('blocked') }[to];
}

// a rule's status, the router's line for it ({status, by}: lib/route.sh): [kind, text]. provider_…:
// the routing, whoever set it, came before the rule
function statusText(st) {
	switch (st && st.status) {
	case 'works': return [ 'works', _('✓ The rule works') ];
	case 'nochange': return [ 'nochange', _('— The rule changes nothing') ];
	case 'provider_direct': return [ 'bad', _('✗ The rule does not work: the routing sends it direct') ];
	case 'provider_proxy': return [ 'bad', _('✗ The rule does not work: the routing sends it through the VPN') ];
	case 'provider_block': return [ 'bad', _('✗ The rule does not work: the routing blocks it') ];
	case 'ipv6_blocked': return [ 'bad', _('✗ The rule does not work: IPv6 is off in the gatygo settings') ];
	case 'ipv6_bypass': return [ 'bad', _('✗ The rule does not work: IPv6 goes direct') ];
	case 'local': return [ 'bad', _('✗ The rule does not work: the local network always goes direct') ];
	case 'blocked_by': return [ 'bad', _('✗ The rule does not work: blocked by the rule %s').format(st.by) ];
	}
	return null;
}

// "xray: 2026/09/17 16:14:17.599658 [Warning] core: …" and "gatygo: 2026-09-17T16:14:50 [info] …" in
// their parts: {time 'HH:MM:SS' or '', src 'xray' | 'gatygo' | '', level 'error' | 'warn' | 'info' |
// 'debug' | '', msg}. A line without a time and a level (xray's start banner) keeps its source; a
// line that is neither gatygo's nor xray's is all message.
function parseLogLine(line) {
	var m = /^(xray|gatygo): (?:\d{4}[\/-]\d\d[\/-]\d\d[ T](\d\d:\d\d:\d\d)(?:\.\d+)? \[(\w+)\] )?(.*)$/.exec(line);
	if (!m) return { time: '', src: '', level: '', msg: line };
	var lvl = (m[3] || '').toLowerCase();
	if (lvl == 'warning') lvl = 'warn';
	if ([ 'error', 'warn', 'info', 'debug' ].indexOf(lvl) < 0) lvl = '';
	return { time: m[2] || '', src: m[1], level: lvl, msg: m[4] };
}

return view.extend({
	logBox: null,
	logLines: [],      // the log's last lines as the router gave them
	logFilter: 'all',  // 'all' | 'problems': warnings and errors
	rules: null,
	devices: [],
	apps: { requests: [], devices: [] },
	routing: null,     // the router's answer: whose routing is in force
	choice: null,      // the user's own as the page shows it: {source, rest, block, proxy, direct}
	choiceSaved: '',   // the same as the settings have it, as JSON
	lists: {},         // the lists of the author chosen: {state: 'downloading' | 'ready' | 'error', code, categories, count: {name: number or null}}
	picking: null,     // the group a category is being added to
	picked: [],        // the categories ticked for it
	pickText: null,    // what was typed to find one, while the lists are loaded again
	waitShown: false,  // Save & Apply was pressed too early: the lists are not here yet (routingWaits)
	routingMoved: false, // the router answers with another mode than the section was drawn for

	// The device of section SID as the router knows it now (lib/devices.sh): by its MAC (any of the
	// entries of a MAC with several addresses), or by its address; null when the router has not
	// seen it. {name, ip, mac, online}
	deviceOf: function(sid) {
		var x = uci.get('gatygo', sid) || {}, mac = normMac(x.mac), ip = deviceIp(x.ip);
		var all = (this.devices || []).filter(function(d) { return mac ? d.mac == mac : (ip && d.ip == ip); });
		if (!all.length) return null;
		var one = all.length == 1 ? all[0] : null;
		return { name: one ? one.name : '', ip: one ? one.ip : (ip || ''), mac: all[0].mac,
			online: all.some(function(d) { return d.online; }) };
	},

	load: function() {
		return Promise.all([
			callStatus(),
			L.resolveDefault(uci.load('gatygo'), null),
			L.resolveDefault(callRules(), null),
			L.resolveDefault(callDevices(), []),
			L.resolveDefault(callApps(), null),
			L.resolveDefault(callRouting(), null)
		]);
	},

	// What the router reads from section SID (lib/rules.sh): {domain} or {ip} in the form it
	// compares, and its direction (to), or null for a section it skips (both, neither, a bad value
	// or direction). A block section's direction is its type. The file may hold an address as
	// typed by hand.
	ruleOf: function(sid) {
		var x = uci.get('gatygo', sid) || {}, blk = x['.type'] == 'block';
		var d = x.domain, ip = x.ip, to = blk ? 'block' : x.to;
		if ((d && ip) || (!blk && to != 'proxy' && to != 'direct')) return null;
		if (d) return normDomain(d) === d ? { domain: d, to: to } : null;
		var a = normAddr(ip);
		return a ? { ip: a, to: to } : null;
	},

	// The router's line for the rule in section SID ({status, by}): only for a rule as saved and
	// applied (a direction changed on the page, or a row not applied yet, has none), and only while
	// xray can tell. Of a domain or an address listed twice the router keeps the first, reading
	// every block section before the rule sections: the repeat has none either.
	ruleStatus: function(sid) {
		var r = this.rules;
		if (!r || !r.available || !r.api || r.pending) return null;
		var same = function(a, b) { return a && b && a.domain == b.domain && a.ip == b.ip; };
		var mine = this.ruleOf(sid), self = this;
		if (!mine) return null;
		var first = uci.sections('gatygo', 'block').concat(uci.sections('gatygo', 'rule'))
			.filter(function(x) { return same(self.ruleOf(x['.name']), mine); })[0];
		if (first['.name'] != sid) return null;
		return (r.rules || []).filter(function(x) { return same({ domain: x.domain, ip: x.ip }, mine) && x.to == mine.to; })[0] || null;
	},

	paintStatus: function(el, sid, blank) {
		var s = blank ? null : statusText(this.ruleStatus(sid));
		el.className = 'gg-st' + (s ? ' is-' + s[0] : '');
		el.textContent = s ? s[1] : '';
	},

	// the Check row as the last answer allows: no answer at all, xray not running, its API silent
	paintCheck: function() {
		if (!this.checkBtn) return;
		var r = this.rules;
		var note = !r ? _('Could not check') : !r.available ? _('The check works while the VPN is on') : !r.api ? _('Could not check') : '';
		this.checkBtn.disabled = !!note;
		this.checkNote.textContent = note;
	},

	// ask again while the answer can still change by itself: the router is applying the saved
	// rules (Save & Apply, an update), xray's API is not up yet after a restart, or the call failed
	pollRules: function(left) {
		var r = this.rules;
		if (left <= 0 || (r && !r.pending && (!r.available || r.api))) return;
		window.setTimeout(L.bind(function() {
			L.resolveDefault(callRules(), null).then(L.bind(function(r) {
				if (r) {
					this.rules = r;
					document.querySelectorAll('[data-gg-rule]').forEach(L.bind(function(el) {
						this.paintStatus(el, el.getAttribute('data-gg-rule'));
					}, this));
				}
				this.paintCheck();
				this.pollRules(left - 1);
			}, this));
		}, this), 3000);
	},

	renderRules: function() {
		var self = this;
		var m = new form.Map('gatygo');
		var s = m.section(form.GridSection, 'rule');
		var o;
		s.anonymous = true;
		s.addremove = true;
		s.nodescriptions = true;

		// the rule and the block sections (lib/rules.sh) in one table: the domains, then the
		// addresses, each in the order they were added, under a heading of their own (none for a
		// group without rules)
		var isAddr = function(sid) { return !uci.get('gatygo', sid, 'domain') && !!uci.get('gatygo', sid, 'ip'); };
		var isBlock = function(sid) { return (uci.get('gatygo', sid) || {})['.type'] == 'block'; };
		s.cfgsections = function() {
			var all = uci.sections('gatygo').filter(function(x) { return x['.type'] == 'rule' || x['.type'] == 'block'; })
				.map(function(x) { return x['.name']; });
			return all.filter(function(sid) { return !isAddr(sid); }).concat(all.filter(isAddr));
		};
		s.renderSectionPlaceholder = function() {
			return E('em', { 'class': 'gg-empty' }, _('No rules yet. Enter a site above.'));
		};
		// after Add and Delete the side list counts again
		s.handleRemove = function(section_id, ev) {
			return Promise.resolve(form.GridSection.prototype.handleRemove.apply(this, arguments)).then(function() { self.refreshSide(); });
		};
		s.renderContents = function(cfgsections, nodes) {
			var el = form.GridSection.prototype.renderContents.apply(this, arguments);
			// the add bar goes on top of the list
			var add = el.querySelector('.gg-rules-add');
			if (add) el.insertBefore(add, el.firstChild);
			var heads = {};
			el.querySelectorAll('tbody > tr[data-sid]').forEach(function(tr) {
				var g = isAddr(tr.getAttribute('data-sid')) ? 'addr' : 'domain';
				if (heads[g]) return;
				heads[g] = true;
				tr.parentNode.insertBefore(E('tr', { 'class': 'tr gg-grp' },
					E('td', { 'class': 'td', 'colspan': tr.children.length }, g == 'addr' ? _('Addresses') : _('Sites'))), tr);
			});
			return el;
		};

		o = s.option(form.DummyValue, 'domain', _('Site or address'));
		o.textvalue = function(sid) {
			var d = uci.get('gatygo', sid, 'domain');
			return E('span', { 'class': 'gg-rule-d' + (d ? '' : ' is-ip') }, [ d || uci.get('gatygo', sid, 'ip') || '' ]);
		};

		o = s.option(form.ListValue, 'to', _('Route'));
		o.editable = true;
		o.value('proxy', _('through the VPN'));
		o.value('direct', _('direct'));
		o.value('block', _('block'));
		o.default = 'proxy';
		// the row's direction says whose it is to a screen reader (the column's heading is not shown)
		o.renderWidget = function(section_id) {
			var w = form.ListValue.prototype.renderWidget.apply(this, arguments);
			var sel = (w && w.tagName == 'SELECT') ? w : (w && w.querySelector ? w.querySelector('select') : null);
			if (sel) sel.setAttribute('aria-label', _('Where %s goes').format(uci.get('gatygo', section_id, 'domain') || uci.get('gatygo', section_id, 'ip') || ''));
			return w;
		};
		// a block section has no direction option: its type is the direction
		o.load = function(sid) {
			return isBlock(sid) ? 'block' : form.ListValue.prototype.load.apply(this, arguments);
		};
		// a rule section written by hand with `to 'block'` shows as a block, but the router skips it
		// (lib/rules.sh): Save makes it the block section it shows
		o.parse = function(sid) {
			if (!isBlock(sid) && uci.get('gatygo', sid, 'to') == 'block' && this.formvalue(sid) == 'block')
				return Promise.resolve(this.write(sid, 'block'));
			return form.ListValue.prototype.parse.apply(this, arguments);
		};
		// to block and back the rule changes its type: a section of the other one replaces it, at the
		// end of its group (LuCI does not reorder sections in a save that also deletes one)
		o.write = function(sid, v) {
			var blk = isBlock(sid);
			if ((v == 'block') == blk) {
				if (!blk) uci.set('gatygo', sid, 'to', v);
				return;
			}
			var key = uci.get('gatygo', sid, 'domain') ? 'domain' : 'ip';
			var nsid = uci.add('gatygo', v == 'block' ? 'block' : 'rule');
			uci.set('gatygo', nsid, key, uci.get('gatygo', sid, key));
			if (v != 'block') uci.set('gatygo', nsid, 'to', v);
			uci.remove('gatygo', sid);
		};
		// a row added from the add bar has no widget yet when the form is parsed: keep its value
		o.retain = true;
		// a direction not saved yet: the status shown is of the other one
		o.onchange = function(ev, sid) {
			var el = document.querySelector('[data-gg-rule="%s"]'.format(sid));
			if (el) self.paintStatus(el, sid, true);
		};

		// the rule's state in the current country, under the site (the country is in the section's line)
		o = s.option(form.DummyValue, '_status', '');
		o.textvalue = function(sid) {
			var el = E('span', { 'data-gg-rule': sid });
			self.paintStatus(el, sid);
			return el;
		};

		s.renderRowActions = function(sid) {
			var d = uci.get('gatygo', sid, 'domain') || uci.get('gatygo', sid, 'ip') || '';
			return E('td', { 'class': 'td cbi-section-table-cell nowrap cbi-section-actions' }, E('div', {},
				E('button', { 'class': 'btn cbi-button cbi-button-remove gg-rule-x', 'title': _('Delete'), 'aria-label': _('Delete %s').format(d), 'disabled': this.map.readonly || null,
					'click': ui.createHandlerFn(this, 'handleRemove', sid) }, '×')));
		};

		// the add bar, put on top of the list: the site or address, the direction, Add (GridSection's own Add opens a modal)
		s.renderSectionAdd = function() {
			var map = this.map, ro = map.readonly || null;
			var input = E('input', { 'class': 'cbi-input-text', 'type': 'text', 'disabled': ro, 'placeholder': _('site or address, for example youtube.com'), 'aria-label': _('Site or address') });
			var dir = segmented([ [ 'proxy', _('through the VPN') ], [ 'direct', _('direct') ], [ 'block', _('block') ] ], 'proxy', _('Route'));
			dir.node.querySelectorAll('button').forEach(function(b) { b.disabled = (ro != null); });
			var err = E('div', { 'class': 'gg-err' });
			var add = function() {
				var e = normEntry(input.value);
				if (!e) return dom.content(err, _('A site or an address is needed, for example youtube.com or 203.0.113.0/24'));
				var listed = uci.sections('gatygo', 'rule').concat(uci.sections('gatygo', 'block'));
				if (e.ip && listed.some(function(x) { return x.ip && normAddr(x.ip) == e.ip; }))
					return dom.content(err, _('This address is already listed'));
				if (e.domain && listed.some(function(x) { return x.domain == e.domain; }))
					return dom.content(err, _('This site is already listed'));
				var sid = uci.add('gatygo', dir.value() == 'block' ? 'block' : 'rule');
				uci.set('gatygo', sid, e.ip ? 'ip' : 'domain', e.ip || e.domain);
				if (dir.value() != 'block') uci.set('gatygo', sid, 'to', dir.value());
				return map.save(null, true).then(function() {
					self.refreshSide();
					var again = document.querySelector('#cbi-gatygo-rule .gg-rules-add input');
					if (again) again.focus();
				});
			};
			input.addEventListener('keydown', function(ev) { if (ev.key == 'Enter') { ev.preventDefault(); add(); } });
			return E('div', { 'class': 'cbi-section-create gg-rules-add' }, [
				input, dir.node, E('button', { 'class': 'cbi-button cbi-button-add', 'disabled': ro, 'click': ui.createHandlerFn(this, add) }, _('Add')), err ]);
		};

		return m.render();
	},

	// the whole devices' empty list: not all the devices use the VPN when the app has some
	noDevices: function() {
		return this.apps.devices.length ? _('The list is empty.') : _('The list is empty: all devices use the VPN.');
	},

	// The devices that go direct (lib/devices.sh): a section of the rules' form, so one Save takes
	// both. A device is saved by its MAC, or by its address when it was typed so or when its MAC
	// stands for several devices (a repeater); its name as seen when it was added.
	renderDevices: function() {
		var self = this, m = new form.Map('gatygo');
		var d = m.section(form.GridSection, 'device');
		var o;
		d.anonymous = true;
		d.addremove = true;
		d.nodescriptions = true;

		// a name and an address as text, in an array: E() puts a string as HTML (a name from a lease,
		// an address edited by hand)
		var label = function(name, mac, ip) {
			return [
				name ? E('span', { 'class': 'gg-dev-n' }, [ name ]) : E('span', { 'class': 'gg-dev-n gg-noname' }, _('no name')),
				privateMac(mac) ? E('span', { 'class': 'gg-tag' }, _('private MAC')) : '',
				E('span', { 'class': 'gg-dev-sub' }, [ [ ip, mac ].filter(Boolean).join(' · ') ])
			];
		};

		o = d.option(form.DummyValue, '_device', _('Device'));
		o.textvalue = function(sid) {
			var x = uci.get('gatygo', sid) || {}, live = self.deviceOf(sid) || {};
			var mac = normMac(x.mac) || live.mac || '', ip = x.mac ? live.ip : (deviceIp(x.ip) || x.ip || '');
			return E('span', {}, label(x.name || live.name, mac, ip));
		};

		o = d.option(form.DummyValue, '_now', _('Now'));
		o.textvalue = function(sid) {
			var live = self.deviceOf(sid), on = !!(live && live.online);
			return E('span', { 'class': 'gg-now' }, [ E('span', { 'class': 'gg-now-dot' + (on ? ' on' : '') }), on ? _('online') : _('offline') ]);
		};

		d.renderSectionPlaceholder = function() {
			return E('em', { 'class': 'gg-empty' }, self.noDevices());
		};
		// after Add and Delete the side list counts again
		d.handleRemove = function(section_id, ev) {
			return Promise.resolve(form.GridSection.prototype.handleRemove.apply(this, arguments)).then(function() { self.refreshSide(); });
		};
		// the add bar on top; a device that is not online now: its row greyed
		d.renderContents = function(cfgsections, nodes) {
			var el = form.GridSection.prototype.renderContents.apply(this, arguments);
			var add = el.querySelector('.gg-dev-add');
			if (add) el.insertBefore(add, el.firstChild);
			el.querySelectorAll('tr[data-sid]').forEach(function(tr) {
				var live = self.deviceOf(tr.getAttribute('data-sid'));
				if (!(live && live.online)) tr.classList.add('gg-off');
			});
			return el;
		};

		d.renderRowActions = function(sid) {
			var x = uci.get('gatygo', sid) || {}, live = self.deviceOf(sid) || {};
			var who = x.name || live.name || normMac(x.mac) || deviceIp(x.ip) || x.mac || x.ip || '';
			return E('td', { 'class': 'td cbi-section-table-cell nowrap cbi-section-actions' }, E('div', {},
				E('button', { 'class': 'btn cbi-button cbi-button-remove gg-rule-x', 'title': _('Delete'), 'aria-label': _('Delete %s').format(who), 'disabled': this.map.readonly || null,
					'click': ui.createHandlerFn(this, 'handleRemove', sid) }, '×')));
		};

		// the add bar, put on top of the list: the devices the router knows and none listed yet, or a
		// MAC or an address typed in the list's own field; then Add
		d.renderSectionAdd = function() {
			var map = this.map, ro = map.readonly || null, devices = self.devices || [];
			var listed = uci.sections('gatygo', 'device');
			// listed already: by this MAC, or by this address
			var has = function(mac, ip) {
				return listed.some(function(x) { return (mac && normMac(x.mac) == mac) || (ip && deviceIp(x.ip) == ip); });
			};
			var choices = {}, keys = [];
			devices.forEach(function(dv) {
				var k = deviceKey(dv);
				if (!k || choices[k] || has(dv.mac, dv.ip)) return;
				choices[k] = E('span', {}, label(dv.name, dv.mac, dv.ip));
				keys.push(k);
			});
			var combo = new ui.Combobox('', choices, { sort: keys, disabled: ro,
				select_placeholder: _('choose a device or enter a MAC or IP'), custom_placeholder: _('Not listed? Enter its MAC or IP') });
			var err = E('div', { 'class': 'gg-err' });
			var add = function() {
				var rec = deviceRec(String(combo.getValue() || '').trim(), devices);
				if (!rec) return dom.content(err, _('A device’s MAC or IP address is needed, for example 3c:22:fb:90:11:ae or 192.168.1.60'));
				if (has(rec.mac, rec.ip)) return dom.content(err, _('This device is already listed'));
				var sid = uci.add('gatygo', 'device');
				if (rec.mac) uci.set('gatygo', sid, 'mac', rec.mac); else uci.set('gatygo', sid, 'ip', rec.ip);
				if (rec.name) uci.set('gatygo', sid, 'name', rec.name);
				return map.save(null, true).then(function() {
					self.refreshSide();
					var again = document.querySelector('#cbi-gatygo-device .gg-dev-add .cbi-dropdown');
					if (again) again.focus();
				});
			};
			return E('div', { 'class': 'cbi-section-create gg-rules-add gg-dev-add' }, [
				combo.render(), E('button', { 'class': 'cbi-button cbi-button-add', 'disabled': ro, 'click': ui.createHandlerFn(this, add) }, _('Add')), err ]);
		};

		return m.render();
	},

	// the user's own routing as the settings have it, read as the router reads it (lib/routing.sh):
	// without a known author there are no lists; a malformed or repeated category is left out
	routingOf: function() {
		var x = uci.get('gatygo', 'routing') || {}, seen = {};
		var c = { source: AUTHORS.hasOwnProperty(x.source) ? x.source : null, rest: x.rest == 'direct' ? 'direct' : 'proxy' };
		GROUPS.forEach(function(g) {
			c[g] = c.source ? L.toArray(x[g]).filter(function(n) { return isCategory(n) && !seen[n] && (seen[n] = true); }) : [];
		});
		return c;
	},

	// The user's own routing goes to the settings with the forms, when it was changed
	stageRouting: function() {
		var c = this.choice, now = JSON.stringify(c);
		if (!c || now == this.choiceSaved || (!c.source && !JSON.parse(this.choiceSaved).source)) return;
		this.choiceSaved = now;
		if (!c.source) return uci.remove('gatygo', 'routing');
		if (!uci.get('gatygo', 'routing')) uci.add('gatygo', 'routing', 'routing');
		uci.set('gatygo', 'routing', 'source', c.source);
		uci.set('gatygo', 'routing', 'rest', c.rest);
		GROUPS.forEach(function(g) {
			if (c[g].length) uci.set('gatygo', 'routing', g, c[g]);
			else uci.unset('gatygo', 'routing', g);
		});
	},

	// The lists of the author chosen, downloaded by the router when it does not have them; THEN() once
	// they are here, its answer is the control to focus. Of another author than before (lists.other) the
	// categories he does not have leave the page then. Asked for every 2 s while they download; the
	// router tells an error once, the next call would download again: that is for Try again.
	loadLists: function(then) {
		var self = this, source = this.choice.source, mine = this.lists = { state: 'downloading', other: this.lists.other, then: then };
		var ask = function() {
			return L.resolveDefault(callRoutingLists(source), {}).then(function(r) {
				// another author was chosen
				if (self.lists !== mine) return;
				if (r.state == 'downloading') return void window.setTimeout(function() {
					if (self.lists === mine && document.body.contains(self.routingBox)) ask();
				}, 2000);
				mine.state = (r.state == 'ready' && Array.isArray(r.categories)) ? 'ready' : 'error';
				mine.code = r.code;
				if (mine.state == 'ready') {
					mine.categories = r.categories.filter(function(c) { return isCategory(c.name); });
					mine.count = {};
					mine.categories.forEach(function(c) { mine.count[c.name] = c.count; });
					if (mine.other) GROUPS.forEach(function(g) { self.choice[g] = self.choice[g].filter(function(n) { return n in mine.count; }); });
					return self.paintRouting(then && then());
				}
				self.paintRouting();
			});
		};
		this.paintRouting();
		ask();
	},

	// the lists of the author the router has are read when the section is shown, never downloaded for it.
	// (The settings may hold another one: saved, but not applied.)
	openLists: function() {
		var c = this.choice;
		if (c && c.source && !this.lists.state && !this.routingReadonly && this.routing.files.where
		    && c.source == this.routing.source) this.loadLists();
	},

	handleSource: function(source) {
		this.choice.source = source;
		this.picking = null;
		this.lists = { other: true };
		if (!source) return this.paintRouting('src:');
		this.loadLists();
		this.paintRouting('source');
	},

	// The choice cannot be saved yet: the categories another author does not have are still in it, or what
	// was asked for waits for the lists. A choice back as it was saved can.
	routingWaits: function() {
		var l = this.lists, c = this.choice;
		return !!(c && c.source && JSON.stringify(c) != this.choiceSaved && l.other && l.state != 'ready')
			|| !!(c && c.source && l.then && l.state == 'downloading');
	},

	// the ticked categories go to their group, the list closes
	addPicked: function() {
		if (this.picking) this.choice[this.picking] = this.choice[this.picking].concat(this.picked);
		this.picking = null;
		this.picked = [];
	},

	// what needs the lists: RUN now, or once they are here
	withLists: function(run) {
		if (this.lists.state == 'ready') this.paintRouting(run());
		else this.loadLists(run);
	},

	// what is said beside a category: how many sites or addresses, as far as it is known
	countText: function(cat, words) {
		var n = (this.lists.count || {})[cat];
		if (cat.indexOf('geoip:') == 0) return n == null ? _('addresses') : _('addresses · %s').format(fmtNum(n));
		return n == null ? '' : words ? N_(n, '%d site', '%d sites').format(n) : fmtNum(n);
	},

	// the list to choose categories for group TO from; one that has its place already says where. The field
	// finds by name here; which categories hold a site or an address the router is asked, when the
	// typing pauses or at Enter, one question at a time. When the lists have gone from the router meanwhile
	// (an hour unused), they are loaded again, and the new list goes on with this.picked and this.pickText.
	renderPicker: function(to) {
		var self = this, c = this.choice, place = {}, back = this.pickText;
		this.pickText = null;
		var word = { block: _('already blocked'), proxy: _('already through the VPN'), direct: _('already direct') };
		GROUPS.forEach(function(g) { c[g].forEach(function(n) { place[n] = g; }); });
		this.picked = this.picked.filter(function(n) { return !place[n] && n in self.lists.count; });
		var cats = this.lists.categories, close = function() { self.picking = null; self.paintRouting('add:' + to); };
		var rows = cats.filter(function(x) { return !place[x.name]; }).concat(cats.filter(function(x) { return place[x.name]; })).map(function(x) {
			var at = place[x.name], name = x.name.replace(/^[^:]*:/, '');
			// as text, never as HTML: the names come from the author's files
			return { name: name, cat: x.name, node: E('label', { 'class': 'gg-pick-o' + (at ? ' is-off' : '') }, [
				E('input', { 'type': 'checkbox', 'checked': at || self.picked.indexOf(x.name) >= 0 ? '' : null, 'disabled': at ? '' : null, 'change': function(ev) {
					self.picked = self.picked.filter(function(n) { return n != x.name; }).concat(ev.currentTarget.checked ? x.name : []);
					paint();
				} }),
				E('b', {}, [ name ]), E('em', {}, [ at ? word[at] : self.countText(x.name, true) ])
			]) };
		});
		var said = E('p', { 'role': 'status' });
		var go = E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-action important', 'click': function() {
			self.addPicked();
			close();
		} });
		var paint = function() {
			go.disabled = !self.picked.length;
			go.textContent = self.picked.length ? _('Add: %d').format(self.picked.length) : _('Add');
		};
		// what the router is asked now: {text, state: wait, done or error, cats: its answer}, or
		// a subnet, which is not asked for (state: subnet); null: nothing
		var look = null, asking = false, timer;
		var show = function() {
			var q = find.value.trim().toLowerCase(), n = 0;
			rows.forEach(function(r) {
				var on = r.name.indexOf(q) >= 0 || !!look && look.cats.indexOf(r.cat) >= 0;
				r.node.style.display = on ? '' : 'none';
				n += on;
			});
			var state = look ? look.state : 'done';
			said.className = state == 'error' ? 'gg-err' : 'gg-empty';
			said.style.display = state == 'done' && n ? 'none' : '';
			dom.content(said, state == 'wait' ? E('span', { 'class': 'spinning' }, _('Searching…'))
				: state == 'error' ? _('The search failed. Press Enter to try again.')
				: state == 'subnet' ? _('Enter one address, without a subnet mask.') : n ? '' : _('Nothing found.'));
		};
		var ask = function() {
			timer = window.clearTimeout(timer);
			if (asking || !look || look.state != 'wait' || !document.body.contains(find)) return;
			var mine = look;
			asking = true;
			L.resolveDefault(callRoutingFind(c.source, mine.text), {}).then(function(r) {
				asking = false;
				// something else was typed meanwhile
				if (look !== mine) return timer ? null : ask();
				// (once: gone again right after they came, it is an error)
				if (r.code == 'no_lists' && !mine.again && document.body.contains(find)) {
					self.pickText = find.value;
					return self.loadLists(function() { return 'find'; });
				}
				mine.state = (r.state == 'ready' && Array.isArray(r.categories)) ? 'done' : 'error';
				if (mine.state == 'done') mine.cats = r.categories;
				show();
			});
		};
		var typed = function(pause) {
			var text = normFind(find.value);
			if (text != (look && look.text)) {
				timer = window.clearTimeout(timer);
				look = text ? { text: text, state: text.indexOf('/') < 0 ? 'wait' : 'subnet', cats: [] } : null;
				if (look) timer = window.setTimeout(ask, pause);
			}
			show();
		};
		var find = E('input', { 'class': 'cbi-input-text', 'type': 'text', 'data-key': 'find', 'placeholder': _('Category, site or IP address'), 'aria-label': _('Category, site or IP address'),
			'input': function() { typed(600); },
			'keydown': function(ev) {
				if (ev.key != 'Enter') return;
				ev.preventDefault();
				if (look && look.state == 'error') { look.state = 'wait'; look.again = false; }
				show();
				ask();
			} });
		if (back) find.value = back;
		typed(0);
		if (look) look.again = true;
		paint();
		return E('div', { 'class': 'gg-pick', 'role': 'group', 'aria-label': _('Find a category'),
			'keydown': function(ev) { if (ev.key == 'Escape') close(); } }, [
			find, E('div', { 'class': 'gg-pick-l' }, [ said ].concat(rows.map(function(r) { return r.node; }))),
			E('div', { 'class': 'gg-pick-f' }, [ E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-neutral', 'click': close }, _('Cancel')), go ])
		]);
	},

	// The section drawn from what the router said and what was chosen. FOCUS: the control to go to; else
	// the one in use keeps the focus.
	paintRouting: function(focus) {
		var self = this, box = this.routingBox, c = this.choice, r = this.routing, l = this.lists, ro = this.routingReadonly ? '' : null;
		var cur = document.activeElement;
		focus = focus || (box.contains(cur) ? cur.getAttribute('data-key') : null);
		dom.content(this.panes.routing.querySelector('.gg-meta'), (r.mode == 'own' ? _('Your VPN provider sent no routing rules.') + ' ' : '')
			+ _('To set up split routing, choose a source of lists.'));
		this.waitShown = this.waitShown && this.routingWaits();
		if (!c.source) {
			var card = function(source, name, size, desc) {
				var on = (c.source == source);
				return E('div', { 'class': 'gg-src-c' + (on ? ' is-on' : '') }, [
					E('span', { 'class': 'gg-src-dot' }),
					E('button', { 'type': 'button', 'class': 'gg-src-b', 'aria-pressed': on ? 'true' : 'false', 'disabled': ro, 'data-key': 'src:' + (source || ''),
						'click': function() { if (!on) self.handleSource(source); } }, [ name ]),
					E('span', { 'class': 'gg-src-s' }, [ size ]), E('span', { 'class': 'gg-src-d' }, [ desc ])
				]);
			};
			dom.content(box, E('div', { 'class': 'gg-src', 'role': 'group', 'aria-label': _('Lists') }, [
				card(null, _('No routing'), '', _('All traffic goes through the VPN.'))
			].concat(Object.keys(AUTHORS).map(function(k) {
				var a = AUTHORS[k];
				return card(k, a.name, fmtMb(a.mb) + ' · ' + (a.ram ? 'RAM' : 'Flash'), authorLink(k));
			}))));
		}
		else {
			var a = AUTHORS[c.source], f = r.files, here = (c.source == r.source && f.where);
			var wait = (l.state == 'downloading') ? '' : ro;
			var about = (l.state == 'downloading') ? E('span', { 'class': 'spinning' }, _('Downloading the lists…'))
				: (l.state == 'error') ? E('span', {}, [ E('span', { 'class': 'gg-err' }, [
					(l.code == 'download_failed') ? _('The lists could not be downloaded. Check the router’s internet connection.')
					: (l.code == 'no_room') ? _('The router has too little memory for these lists.')
					: (l.code == 'damaged') ? _('The downloaded lists are damaged.') : _('The lists could not be loaded.') ]),
					E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-neutral', 'data-key': 'source-again', 'click': function() { self.loadLists(l.then); } }, _('Try again')) ])
				: E('span', {}, [ (here || l.state == 'ready') ? [
					l.state == 'ready' ? N_(l.categories.length, '%d category', '%d categories').format(l.categories.length) : '',
					fmtMb(here ? f.size / 1048576 : a.mb), (here ? f.where == 'ram' : a.ram) ? 'RAM' : 'Flash'
				].filter(String).join(', ') + '.' : '', here ? ' ' + _('Checked on %s, updated together with the subscription.').format(fmtDate(f.time)) : '' ]);
			var select = E('select', { 'id': 'gg-rt-source', 'class': 'cbi-input-select', 'data-key': 'source', 'disabled': ro,
				'change': function(ev) { self.handleSource(ev.currentTarget.value || null); } },
				[ E('option', { 'value': '' }, _('No routing')) ].concat(Object.keys(AUTHORS).map(function(k) { return E('option', { 'value': k }, [ AUTHORS[k].name ]); })));
			select.value = c.source;
			var rest = segmented([ [ 'proxy', _('Through the VPN') ], [ 'direct', _('Directly') ] ], c.rest, _('Everything else'), function(v) {
				c.rest = v;
				if (self.waitShown) self.paintRouting('rest:' + v);
			});
			rest.node.querySelectorAll('button').forEach(function(b) { b.disabled = (ro != null); b.setAttribute('data-key', 'rest:' + b.getAttribute('data-value')); });
			var chip = function(g, n) {
				var name = n.replace(/^[^:]*:/, ''), count = self.countText(n);
				var missing = l.state == 'ready' ? !(n in l.count) : c.source == r.source && r.missing.indexOf(n) >= 0;
				return E('span', { 'class': 'gg-chip' }, [ E('span', {}, [ name ]),
					missing ? E('span', { 'class': 'gg-tag' }, _('not in the lists')) : count ? E('em', {}, [ count ]) : '',
					E('button', { 'type': 'button', 'class': 'gg-chip-x', 'disabled': ro, 'data-key': 'x:' + n, 'title': _('Remove'), 'aria-label': _('Remove %s').format(name), 'click': function() {
						c[g] = c[g].filter(function(x) { return x != n; });
						self.picking = null;
						self.paintRouting('add:' + g);
					} }, '✕') ]);
			};
			var title = { block: _('Block'), proxy: _('Through the VPN'), direct: _('Directly') };
			dom.content(box, [
				E('div', { 'class': 'gg-rt-f' }, [ E('label', { 'for': 'gg-rt-source' }, _('Lists')), E('div', {}, [
					E('div', { 'class': 'gg-rt-line' }, [ select, authorLink(c.source) ]), E('div', { 'class': 'gg-rt-small', 'role': 'status' }, about),
					E('div', { 'class': 'gg-err gg-field-err', 'role': 'alert' }, !this.waitShown ? '' : l.state == 'error' ? _('The lists are not downloaded. Press Try again or Reset.')
						: _('The lists are not downloaded yet. Wait for the download to end or press Reset.')) ]) ]),
				E('div', { 'class': 'gg-rt-f' }, [ E('span', { 'class': 'gg-rt-l' }, _('Everything else')), E('div', {}, [
					rest.node, E('div', { 'class': 'gg-rt-small' }, _('The route for traffic that is in none of the categories.')) ]) ]),
				E('div', { 'class': 'gg-rt-h' }, [ E('p', {}, _('The categories apply in order, from top to bottom. My rules work only for sites outside the categories. Blocks in My rules have the highest priority.')),
					E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-neutral', 'disabled': wait, 'data-key': 'set', 'click': function() {
						self.withLists(function() {
							self.picking = null;
							c.rest = a.set.rest;
							GROUPS.forEach(function(g) { c[g] = a.set[g].filter(function(n) { return n in self.lists.count; }); });
							return 'set';
						});
					} }, _('Recommended set')) ])
			].concat(GROUPS.map(function(g, i) {
				return E('div', { 'class': 'gg-rt-g' }, [ E('h4', {}, [ E('i', {}, [ String(i + 1) ]), title[g] ]),
					E('div', { 'class': 'gg-chips' }, c[g].map(function(n) { return chip(g, n); }).concat(
						E('button', { 'type': 'button', 'class': 'gg-chip-add', 'disabled': wait, 'data-key': 'add:' + g, 'aria-label': _('Add') + ': ' + title[g],
							'aria-expanded': (self.picking == g && l.state == 'ready') ? 'true' : 'false', 'click': function() {
								if (self.picking != g) { self.picking = g; self.picked = []; self.pickText = null; }
								self.withLists(function() { return 'find'; });
							} }, [ '+ ' + _('Add') ]))),
					(self.picking == g && l.state == 'ready') ? self.renderPicker(g) : '' ]);
			})));
		}
		var to = focus && Array.prototype.filter.call(box.querySelectorAll('[data-key]'), function(el) { return el.getAttribute('data-key') == focus; })[0];
		if (to) to.focus();
	},

	// what stands above the routing: it is another's now, the provider's could not be read, or the choice
	// saved is not in force yet
	paintRoutingNotes: function() {
		var r = this.routing, note = function(text, warn) { return E('p', { 'class': 'gg-rt-note' + (warn ? ' is-warn' : ''), 'role': 'status' }, text); };
		dom.content(this.routingNotes, this.routingMoved ? note(_('The routing has changed. Reload the page.'), true) : r.mode == 'provider' ? '' : [
			(r.mode != 'unreadable') ? '' : note(_('The VPN provider’s rules could not be read.') + ((r.pending || !r.source) ? '' : ' ' + _('Your settings apply.')), true),
			!r.pending ? '' : note((r.source && !r.files.where) ? _('The settings are saved and come into force once the geo files are downloaded.')
				: _('The settings are saved but are not in force yet.')) ]);
	},

	// Ask again while the routing is on its way into force and the section is looked at: every 3 s for
	// the first N = 40 times, then every 10 s
	pollRouting: function(n) {
		if (!this.routing.pending || this.routingMoved) return;
		window.setTimeout(L.bind(function() {
			if (!document.body.contains(this.routingBox)) return;
			if (document.hidden || this.section != 'routing') return this.pollRouting(n);
			L.resolveDefault(callRouting(), null).then(L.bind(function(r) {
				if (r && r.mode && r.mode != this.routing.mode) {
					this.routingMoved = true;
					this.paintRoutingNotes();
				}
				else if (r && r.mode && JSON.stringify(r) != JSON.stringify(this.routing)) {
					this.routing = r;
					if (r.mode == 'provider') dom.content(this.routingBox, this.renderProvider());
					else if (!this.picking || this.lists.state != 'ready') this.paintRouting();
					this.paintRoutingNotes();
					this.openLists();
				}
				this.pollRouting(n - 1);
			}, this));
		}, this), n > 0 ? 3000 : 10000);
	},

	// The provider's rules, to look at: the same groups. Categories and rules of several conditions as
	// they are; of many single sites and addresses only how many, the list unfolds.
	renderProvider: function() {
		var self = this, r = this.routing, text = _('The routing rules come from your VPN provider and cannot be changed. To block a site, or to add a rule for a site that is not here, use “[My rules]”.').split(/[\[\]]/);
		var line = function(t) { return E('p', { 'class': 'gg-meta' }, t); };
		var chip = function(x) {
			// as text, never as HTML: the names come from the subscription
			return E('span', { 'class': 'gg-chip' }, [ x.kind == 'address' ? _('addresses: %s').format(x.name) : x.kind == 'protocol' ? _('protocol %s').format(x.name)
				: x.kind == 'port' ? _('port %s').format(x.name) : x.name ]);
		};
		var group = function(title, items, more) {
			var kinds = { domain: [], ip: [] }, chips = [], fold = [];
			items.forEach(function(x) { (kinds[x.kind] || chips).push(x); });
			[ kinds.domain, kinds.ip ].forEach(function(k) {
				// a group of nothing but many sites still shows a few
				var n = k.length <= 5 ? 5 : chips.length ? 0 : 3;
				chips = chips.concat(k.slice(0, n));
				fold = fold.concat(k.slice(n));
			});
			var row = E('div', { 'class': 'gg-chips' }, chips.map(chip)), n = fold.length + more;
			if (!n) return E('div', { 'class': 'gg-rt-g is-view' }, [ E('h4', {}, title), row ]);
			var only = function(kind) { return !more && fold.every(function(x) { return x.kind == kind; }); };
			var label = only('domain') ? N_(n, '%d more site', '%d more sites') : only('ip') ? N_(n, '%d more address', '%d more addresses') : N_(n, '%d more item', '%d more items');
			var list = E('div', { 'class': 'gg-chip-list' }, [ fold.map(function(x) { return x.name; }).join(', '),
				more ? (fold.length ? '. ' : '') + _('%d more are not shown here.').format(more) : '' ]);
			var btn = E('button', { 'type': 'button', 'class': 'gg-chip-more', 'click': function() { open(!list.parentNode); } });
			var open = function(on) {
				btn.textContent = on ? _('Collapse') : label.format(n);
				btn.setAttribute('aria-expanded', on ? 'true' : 'false');
				if (on) row.appendChild(list); else if (list.parentNode) row.removeChild(list);
			};
			row.appendChild(btn);
			open(false);
			return E('div', { 'class': 'gg-rt-g is-view' }, [ E('h4', {}, title), row ]);
		};
		var title = { block: _('Blocked'), proxy: _('Through the VPN'), direct: _('Directly') };
		return [
			E('div', { 'class': 'gg-rt-note' }, [ text[0], E('a', { 'href': '#', 'click': function(ev) {
				ev.preventDefault();
				self.showSection('rules');
				self.rows.rules.focus();
			} }, [ text[1] ]), text[2] ]),
			r.pending ? line(_('The rules are not in force yet.')) : '',
			r.saved ? line(_('Your settings are saved and come into force if your VPN provider stops sending rules.')) : '',
			r.mixed ? line(_('The order of the rules is set by your VPN provider.')) : ''
		].concat(GROUPS.filter(function(g) { return r.groups[g].length || r.more[g]; }).map(function(g) { return group(title[g], r.groups[g], r.more[g]); }),
			E('div', { 'class': 'gg-rt-g is-view' }, [ E('h4', {}, _('Everything else')), E('div', { 'class': 'gg-rt-rest' }, [ title[r.rest] ]) ]));
	},

	renderCheck: function() {
		var input = E('input', { 'class': 'cbi-input-text', 'type': 'text', 'placeholder': 'example.com', 'aria-label': _('Site or address') });
		var res = E('div', { 'class': 'gg-check-res' });
		var check = function() {
			var e = normEntry(input.value);
			if (!e) return dom.content(res, E('span', { 'class': 'gg-err' }, _('A site or an address is needed, for example youtube.com or 203.0.113.0/24')));
			var d = e.ip || e.domain;
			// why: the address never reaches the VPN (lib/route.sh)
			return callRoute(d).then(function(a) {
				dom.content(res, [ !(a && a.to) ? _('Could not check')
					: a.why == 'ipv6_blocked' ? _('%s → IPv6 is off in the gatygo settings').format(d)
					: a.why == 'ipv6_bypass' ? _('%s → IPv6 goes direct').format(d)
					: a.why == 'local' ? _('%s → direct (local network)').format(d)
					: d + ' → ' + routeWord(a.to) ]);
			}).catch(function() { dom.content(res, _('Could not check')); });
		};
		var btn = this.checkBtn = E('button', { 'class': 'cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, check) }, _('Check'));
		this.checkNote = E('span', { 'class': 'gg-muted' });
		this.paintCheck();
		input.addEventListener('keydown', function(ev) { if (ev.key == 'Enter' && !btn.disabled) { ev.preventDefault(); btn.click(); } });
		return E('div', { 'class': 'cbi-section gg-check' }, [
			E('h4', {}, _('Where will a site go?')),
			E('div', { 'class': 'gg-check-row' }, [ input, btn, this.checkNote ]),
			res
		]);
	},

	// the router's last 200 lines
	renderLog: function() {
		return callLog(200).then(L.bind(function(text) {
			this.logLines = (text || '').split('\n').filter(String);
			this.paintLog();
		}, this));
	},

	// the lines the filter lets through, as the router wrote them
	shownLog: function() {
		var problems = (this.logFilter == 'problems');
		return this.logLines.filter(function(l) { var v = parseLogLine(l).level; return !problems || v == 'warn' || v == 'error'; });
	},

	paintLog: function() {
		var lines = this.shownLog();
		dom.content(this.logBox, lines.length ? lines.map(function(line) {
			var l = parseLogLine(line);
			// as text, never as HTML: the log holds what others sent
			return E('div', { 'class': 'gg-ll' + (l.level ? ' is-' + l.level : '') }, [
				E('span', { 'class': 'gg-ll-t' }, [ l.time ]),
				E('span', { 'class': 'gg-ll-s' + (l.src == 'gatygo' ? ' is-g' : '') }, [ l.src ]),
				E('span', { 'class': 'gg-ll-l' }, [ l.level ]),
				E('span', { 'class': 'gg-ll-m' }, [ l.msg ])
			]);
		}) : E('p', { 'class': 'gg-empty' }, this.logLines.length ? _('No warnings or errors.') : _('The log is empty.')));
		this.logBox.scrollTop = this.logBox.scrollHeight;
	},

	// Copy: the lines shown, as text. A router's page is plain http, where the browser has no
	// clipboard API: a hidden field and the copy command do it.
	handleCopy: function(ev) {
		var btn = ev.currentTarget, ta = E('textarea', { 'readonly': '', 'style': 'position:fixed;top:0;left:0;width:1px;height:1px;opacity:0' });
		ta.value = this.shownLog().join('\n');
		document.body.appendChild(ta);
		ta.focus();
		ta.select();
		ta.setSelectionRange(0, ta.value.length);
		var ok = false;
		try { ok = document.execCommand('copy'); } catch (e) {}
		document.body.removeChild(ta);
		btn.focus();
		btn.textContent = ok ? _('Copied') : _('Could not copy');
		window.setTimeout(function() { btn.textContent = _('Copy'); }, 2000);
	},

	// The settings as a file and back. The file is made by the router from what is saved there.
	renderBackup: function(readonly) {
		var ro = readonly ? true : null;
		var file = E('input', { 'type': 'file', 'accept': '.json,application/json', 'style': 'display:none', 'change': L.bind(this.handleRestoreFile, this) });
		return [
			E('div', { 'class': 'gg-bk' }, [
				E('div', {}, [ E('h4', {}, _('Save to a file')),
					E('p', {}, _('The file contains the subscription link or key. Do not give it to others.')) ]),
				E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-action', 'disabled': ro, 'click': ui.createHandlerFn(this, 'handleBackup') }, _('Download'))
			]),
			E('div', { 'class': 'gg-bk' }, [
				E('div', {}, [ E('h4', {}, _('Restore from a file')),
					E('p', {}, _('The current gatygo settings will be replaced with those in the file. Files from other routers work too.')) ]),
				file,
				E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-neutral', 'disabled': ro, 'click': function() { file.click(); } }, _('Choose a file'))
			])
		];
	},

	handleBackup: function(ev) {
		return callBackup().then(function(b) {
			if (!b || b.gatygo_backup != 1) throw new Error(_('no backup came'));
			var url = URL.createObjectURL(new Blob([ JSON.stringify(b, null, 2) + '\n' ], { type: 'application/json' }));
			// the day where the browser is, as the question before a restore shows it
			var t = new Date((+b.time || 0) * 1000), day = new Date(t - t.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
			var a = E('a', { 'href': url, 'download': 'gatygo-backup-' + day + '.json' });
			document.body.appendChild(a);
			a.click();
			document.body.removeChild(a);
			window.setTimeout(function() { URL.revokeObjectURL(url); }, 1000);
		}).catch(function(e) {
			ui.addNotification(null, E('p', {}, [ _('The router did not answer: %s').format((e && e.message) || e) ]), 'error');
		});
	},

	handleRestoreFile: function(ev) {
		var input = ev.currentTarget, f = input.files[0];
		if (!f) return;
		var refuse = function() { ui.addNotification(null, E('p', {}, [ _('%s is not a gatygo backup.').format(f.name) ]), 'error'); };
		if (f.size > 1048576) { input.value = ''; return refuse(); }
		var reader = new FileReader();
		reader.onload = function() {
			// the same file may be chosen again
			input.value = '';
			var b = null;
			try { b = JSON.parse(reader.result); } catch (e) {}
			if (!b || b.gatygo_backup != 1 || !b.main || typeof b.main != 'object') return refuse();
			confirmRestore(b, reader.result);
		};
		reader.onerror = refuse;
		reader.readAsText(f);
	},

	// The settings in two forms of the main section, one per section of the page: the subscription,
	// and the advanced ones, first what the home has when the VPN fails.
	renderSettings: function(st) {
		var maps = {}, o;
		// a switch says its field's name to a screen reader: LuCI's label points at another element
		var named = function(opt) {
			opt.renderWidget = function() {
				var w = form.Flag.prototype.renderWidget.apply(this, arguments);
				var cb = w && w.querySelector && w.querySelector('input[type="checkbox"]');
				if (cb) cb.setAttribute('aria-label', this.title);
				return w;
			};
			return opt;
		};
		// a typed value counts without the spaces around it, at the check and at what is saved
		var trimmed = function(opt, check) {
			opt.validate = function(section_id, value) { return check((value || '').trim()); };
			opt.formvalue = function() { return (form.Value.prototype.formvalue.apply(this, arguments) || '').trim(); };
		};
		var part = function(key) {
			maps[key] = new form.Map('gatygo');
			return maps[key].section(form.NamedSection, 'main', 'gatygo');
		};
		var s = part('subscription');

		o = named(s.option(form.Flag, 'enabled', _('Autostart'), _('Turn the VPN on when the router boots.')));
		o.rmempty = false;

		o = s.option(form.Value, 'sub_url', _('Subscription link or key'), _('A subscription link or a key (vless, vmess, trojan, ss or hysteria2).'));
		o.placeholder = _('Paste a link or key');
		trimmed(o, function(value) {
			return /^(https?:\/\/\S+|(vless|trojan|hysteria2|hy2):\/\/[^\s#@]+@[^\s#]+(#.*)?|(vmess|ss):\/\/[^\s#]+(#.*)?)$/.test(value) || _('Error. A subscription link starts with https://, and a key with its protocol, for example vless:// or trojan://');
		});
		// A stored link is shown masked, in a field of its own; Change swaps in the real, empty field.
		o.renderWidget = function(section_id, option_index, cfgvalue) {
			var field = form.Value.prototype.renderWidget.apply(this, arguments);
			if (!cfgvalue) return field;
			var input = field.querySelector('input'), ro = this.map.readonly || null;
			var swap = function(edit) {
				shown.style.display = edit ? 'none' : '';
				editing.style.display = edit ? '' : 'none';
				input.value = edit ? '' : cfgvalue;
				// an empty field is no mistake until the user leaves it; going back clears a complaint
				if (edit) input.focus();
				else [ 'keyup', 'blur', 'change' ].forEach(function(t) { input.dispatchEvent(new Event(t, { bubbles: true })); });
			};
			var shown = E('div', { 'class': 'gg-url-row' }, [
				E('input', { 'class': 'cbi-input-text', 'type': 'text', 'readonly': '', 'value': maskUrl(cfgvalue), 'aria-label': _('Subscription link or key, masked') }),
				E('button', { 'class': 'cbi-button cbi-button-neutral', 'disabled': ro, 'click': function(ev) { ev.preventDefault(); swap(true); } }, _('Change')),
				E('button', { 'class': 'cbi-button cbi-button-negative', 'disabled': ro, 'click': function(ev) { ev.preventDefault(); confirmForget(); } }, _('Delete'))
			]);
			var editing = E('div', { 'class': 'gg-url-row', 'style': 'display:none' }, [
				field,
				E('button', { 'class': 'cbi-button cbi-button-neutral', 'click': function(ev) { ev.preventDefault(); swap(false); } }, _('Cancel'))
			]);
			return E('div', {}, [ shown, editing ]);
		};

		o = named(s.option(form.Flag, 'send_hwid', _('Device ID'), _('Give the ID to your VPN provider. Without it the list of countries may not load.')));
		o.default = '1';
		o.rmempty = false;
		// the provider wants it on every request (subscription-always-hwid-enable): shown on and
		// locked; the user's own send_hwid is left as it is
		if (st && st.hwid_flags && st.hwid_flags.always == '1') {
			o.readonly = true;
			o.cfgvalue = function() { return '1'; };
			o.write = o.remove = function() {};
		}

		var flag = o.renderWidget;
		o.renderWidget = function(section_id) {
			var id = uci.get('gatygo', section_id, 'hwid');
			return E('div', { 'class': 'gg-hwid' }, [ flag.apply(this, arguments),
				E(id ? 'code' : 'span', { 'class': 'gg-hwid-id' }, [ id || _('generated on the first update') ]) ]);
		};

		// a fixed choice: a free number invites 0 or a year. off: only by hand (the hourly relay check stays)
		var every = uci.get('gatygo', 'main', 'update_interval') || '', manual = (every == 'off');
		o = s.option(form.ListValue, 'update_interval', _('Subscription updates'), _('How often the subscription is updated.'));
		o.value('', (every && !manual) ? _('As the subscription suggests') : _('As the subscription suggests (%d h)').format(st.update_interval || 12));
		[ '1', '3', '6', '12', '24' ].concat(manual ? [] : every).filter(function(h, i, all) { return h && all.indexOf(h) == i; })
			.sort(function(a, b) { return a - b; })
			.forEach(function(h) { o.value(h, (h == '1') ? _('Every hour') : _('Every %d hours').format(+h)); });
		o.value('off', _('Only by hand'));

		s = part('advanced');
		o = s.option(form.ListValue, 'on_crash', _('Internet when the VPN fails'),
			_('What happens to the internet if the VPN stops by itself: because of a failure, too little memory or a refusal of your VPN provider. “Block”: nothing goes around the VPN, but there is no internet until the VPN works again. “Go directly”: the internet stays, but sites see your real IP address.'));
		o.value('block', _('Block the internet'));
		o.value('direct', _('Go online directly'));
		o.default = 'direct';

		o = named(s.option(form.Flag, 'ipv6_block', _('Block IPv6'), _('gatygo does not send IPv6 through the VPN. When this is off, sites with IPv6 may open directly, without the VPN.')));
		o.default = '1';
		o.rmempty = false;

		// empty = the default the daemon uses (lib/config.sh)
		o = s.option(form.Value, 'conn_per_device', _('Connection limit per device'),
			_('Keeps one device from taking all the memory of the router. New connections over the limit are refused.'));
		trimmed(o, function(value) { return wholeIn(value, 1, 65535) || _('Enter a whole number from 1 to 65535'); });
		o.placeholder = '600';

		o = s.option(form.Value, 'conn_total', _('Connection limit in all'),
			_('How many connections all the devices together can open through the VPN. The more memory the router has, the higher the limit can be: 1000 suits 256 MB.'));
		trimmed(o, function(value) { return wholeIn(value, 1, 65535) || _('Enter a whole number from 1 to 65535'); });
		o.placeholder = '1000';

		o = s.option(form.Value, 'direct_dns', _('DNS for direct connections'), _('For the sites and devices that go direct. If empty, the DNS of your internet provider is used.'));
		// one host's IPv4 address, as the daemon takes it (lib/dns.sh, addr.sh): it goes into the firewall's rules
		trimmed(o, function(value) { return resolverOk(value) || _('Enter one IPv4 address, for example 9.9.9.9'); });
		o.placeholder = _('for example, 9.9.9.9');

		o = s.option(form.ListValue, 'loglevel', _('Log level'), _('For everyday use warning is right. To find the cause of a failure, choose info or debug.'));
		o.value('warning'); o.value('info'); o.value('debug'); o.value('error'); o.value('none');
		o.default = 'warning';

		return Promise.all([ maps.subscription.render(), maps.advanced.render() ]).then(function(n) {
			return { subscription: n[0], advanced: n[1] };
		});
	},

	// The settings and the rules are two forms of one config sharing the uci state. LuCI saves the
	// forms of a page at once: each would send what the other staged, and a section the rules form
	// creates (a rule turned into a block or back) would be added twice. One after the other.
	handleSave: function(ev) {
		this.stageRouting();
		return Array.prototype.reduce.call(document.getElementById('maincontent').querySelectorAll('.cbi-map'), function(p, el) {
			return p.then(function() { return dom.callClassMethod(el, 'save'); });
		}, Promise.resolve());
	},

	// The field BAD does not pass: what its check says goes under it, above the hint, until its value is right
	showFieldError: function(bad) {
		var box = bad.closest('.cbi-value-field'), err = box.querySelector('.gg-field-err');
		if (!err) {
			err = E('div', { 'class': 'gg-err gg-field-err', 'role': 'alert' });
			box.insertBefore(err, box.querySelector('.cbi-value-description'));
			box.addEventListener('validation-success', function() { err.textContent = ''; });
			// (LuCI's tooltip would cover it with the same words)
			box.addEventListener('validation-failure', function(ev) { if (err.textContent) ev.target.removeAttribute('data-tooltip'); });
		}
		err.textContent = bad.getAttribute('data-tooltip') || err.textContent;
		bad.removeAttribute('data-tooltip');
	},

	// Every field is checked before anything is saved: the forms save one after the other, and one
	// that does not pass would leave the ones before it staged. Each that does not pass says so under
	// it, the first of them is shown in its section and focused; nothing is saved.
	checkFields: function() {
		var root = document.getElementById('maincontent');
		root.querySelectorAll('.cbi-map').forEach(function(el) {
			var m = dom.findClassInstance(el);
			if (m && m.checkDepends) m.checkDepends();
		});
		root.querySelectorAll('.gg-pane .cbi-input-invalid').forEach(this.showFieldError);
		if (this.routingWaits()) {
			this.waitShown = true;
			this.paintRouting();
		}
		var err = root.querySelector('.gg-field-err:not(:empty)');
		if (!err) return true;
		this.showSection(err.closest('.gg-pane').getAttribute('data-section'));
		err.closest('.cbi-value, .gg-rt-f').scrollIntoView({ block: 'center' });
		err.parentNode.querySelector('.cbi-input-invalid, select').focus({ preventScroll: true });
		return false;
	},

	// The red notice that a change was not written, one at a time for each KIND (save: Save & Apply, apps: Allow and
	// Forget); without TEXT, after a success of that kind, it goes
	failed: function(kind, text) {
		var notes = this.failNotes = this.failNotes || {};
		if (notes[kind]) notes[kind].remove();
		notes[kind] = text ? ui.addNotification(null, E('p', {}, [ text ]), 'error') : null;
	},

	handleSaveApply: function(ev, mode) {
		// categories ticked and not added yet are meant to be saved too
		if (this.picking) { this.addPicked(); this.paintRouting(); }
		if (!this.checkFields()) return Promise.resolve();
		// rpcd would cut the config short on a full flash and report success. The changes are in RAM by now, and
		// stay there and in the fields; an engine that cannot tell does not stop the save
		return this.handleSave(ev).then(function() { return L.resolveDefault(callRoom(rpc.getSessionID()), null); }).then(L.bind(function(r) {
			var full = (r && r.room === false);
			this.failed('save', full ? noRoom() : null);
			if (!full) ui.changes.apply(mode == '0');
		}, this));
	},

	// LuCI's footer (Save & Apply, Save, Reset) is not drawn: each section has its own bar
	addFooter: function() {
		return E([]);
	},

	// the save bar of a section: HINT on the left; Reset, then Save & Apply as LuCI's own button
	// does it ('0': applied with the rollback when the router stops answering)
	saveBar: function(hint, readonly) {
		var ro = readonly ? true : null;
		return E('div', { 'class': 'gg-savebar' }, [
			E('span', { 'class': 'gg-savebar-hint' }, [ hint || '' ]),
			E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-neutral', 'disabled': ro,
				'click': ui.createHandlerFn(this, 'handleResetAll') }, _('Reset')),
			E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-apply important', 'disabled': ro,
				'click': ui.createHandlerFn(this, function(ev) { return this.handleSaveApply(ev, '0'); }) }, _('Save & Apply'))
		]);
	},

	// Reset: every gatygo change not applied yet goes, the field edits and the rules and devices that
	// Add and Delete have staged already; the page is drawn again from the router's settings
	handleResetAll: function(ev) {
		return L.resolveDefault(callUciRevert('gatygo'), null).then(function() { location.reload(); });
	},

	// NODES go into section KEY's pane under its title; META (a node or text) is the line under the title
	fill: function(key, nodes, meta) {
		var pane = this.panes[key];
		dom.append(pane.querySelector('.gg-pane-body'), nodes);
		if (meta != null) dom.content(pane.querySelector('.gg-meta'), meta);
	},

	// A row of the side list. On a phone the row of the section shown folds and unfolds the list;
	// choosing another section folds it.
	handleRow: function(key, ev) {
		if (this.narrow && this.narrow.matches && key == this.section) {
			this.listOpen = !this.listOpen;
			return this.paintFold();
		}
		this.showSection(key);
	},

	paintFold: function() {
		var narrow = !!(this.narrow && this.narrow.matches);
		this.list.classList.toggle('is-folded', narrow && !this.listOpen);
		this.list.classList.toggle('is-open', narrow && !!this.listOpen);
		SECTION_KEYS.forEach(function(k) {
			if (narrow && k == this.section) this.rows[k].setAttribute('aria-expanded', this.listOpen ? 'true' : 'false');
			else this.rows[k].removeAttribute('aria-expanded');
		}, this);
	},

	// show section KEY only, mark its row, and remember it in the browser tab (not in the address:
	// LuCI reloads the page without its hash after Save & Apply)
	showSection: function(key) {
		key = sectionKey(key);
		this.section = key;
		SECTION_KEYS.forEach(function(k) {
			this.panes[k].hidden = (k != key);
			this.rows[k].classList.toggle('is-on', k == key);
			if (k == key) this.rows[k].setAttribute('aria-current', 'page');
			else this.rows[k].removeAttribute('aria-current');
		}, this);
		try { window.sessionStorage.setItem('gatygo-advanced-section', key); } catch (e) {}
		if (key == 'routing') this.openLists();
		// drawn while hidden, the log could not scroll to its latest lines
		if (key == 'log' && this.logBox) this.logBox.scrollTop = this.logBox.scrollHeight;
		this.listOpen = false;
		this.paintFold();
	},

	// the side list's counts as the settings stand now, saved or not: how many rules and devices
	refreshSide: function() {
		var set = L.bind(function(key, n) {
			this.rows[key].querySelector('.gg-row-n').textContent = n ? String(n) : '';
		}, this);
		set('rules', uci.sections('gatygo', 'rule').length + uci.sections('gatygo', 'block').length);
		var a = this.apps, n = a.requests.length, el = this.rows.devices.querySelector('.gg-row-n');
		set('devices', uci.sections('gatygo', 'device').length + a.devices.length);
		if (n) el.textContent = N_(n, '%d request', '%d requests').format(n);
		el.classList.toggle('is-req', n > 0);
	},

	// The gatygo app's group of Devices drawn again from this.apps: the requests, then the devices,
	// the newest first in both (the router adds a device at the end): an allowed request becomes the
	// row under those still waiting. Without any, where to get the app. The list is built anew only
	// when more than the requests' age changed, and the focus comes back to the same button.
	paintApps: function() {
		var self = this, a = this.apps, any = a.requests.length + a.devices.length > 0;
		if (!this.appsBox) return;
		// one button at a time, the list still till its answer. A failed write is said; a request or
		// device gone meanwhile (another tab) just leaves the list
		var press = function(call, id) {
			return ui.createHandlerFn(self, function(ev) {
				self.appsBusy = true;
				self.appsPressed = ev.currentTarget;
				self.appsBox.querySelectorAll('button').forEach(function(b) { b.disabled = true; });
				return call(id).then(function(r) {
					// (a Reject writes nothing to the flash)
					if (r.ok ? call != callAppsReject : r.error != 'not_found')
						self.failed('apps', r.ok ? null : (r.error == 'no_room') ? noRoom() : _('The router could not save the change. Try again.'));
				}, function(e) {
					self.failed('apps', _('The router did not answer: %s').format((e && e.message) || e));
				}).then(function() {
					self.appsBusy = false;
					return self.refreshApps();
				});
			});
		};
		// an account that may only read sees the buttons, as the save bar's, but cannot press them
		var ro = this.appsReadonly ? true : null;
		var requests = a.requests.slice().sort(function(x, y) { return x.age - y.age; }).map(function(r) {
			return E('div', { 'class': 'gg-req' }, [
				E('div', { 'class': 'gg-req-t' }, [
					E('span', { 'class': 'gg-dev-n' }, [ _('%s asks for access for its apps').format(r.name) ]),
					E('span', { 'class': 'gg-dev-sub' }, [ r.ip + ' · ' + r.mac + ' · ',
						E('span', { 'class': 'gg-ago' }, [ fmtAgo(Math.floor(Date.now() / 1000) - (+r.age || 0)) ]) ])
				]),
				E('button', { 'class': 'cbi-button cbi-button-action important', 'data-key': 'allow:' + r.id, 'aria-label': _('Allow') + ': ' + r.name, 'disabled': ro,
					'click': press(callAppsAllow, r.id) }, _('Allow')),
				E('button', { 'class': 'cbi-button cbi-button-neutral', 'data-key': 'reject:' + r.id, 'aria-label': _('Reject') + ': ' + r.name, 'disabled': ro,
					'click': press(callAppsReject, r.id) }, _('Reject'))
			]);
		});
		var devices = a.devices.slice().reverse().map(function(d) {
			var apps = Array.isArray(d.apps) ? d.apps.filter(function(x) { return typeof x == 'string' && x; }) : [];
			return E('div', { 'class': 'gg-app' + (d.online ? '' : ' gg-off') }, [
				E('div', { 'class': 'gg-app-t' }, [
					d.name ? E('span', { 'class': 'gg-dev-n' }, [ d.name ]) : E('span', { 'class': 'gg-dev-n gg-noname' }, _('no name')),
					E('span', { 'class': 'gg-dev-sub' }, [ [ d.ip, d.mac ].filter(Boolean).join(' · ') ]),
					apps.length ? E('span', { 'class': 'gg-app-p' }, [ _('Direct: %s').format(apps.join(', ')) ]) : ''
				]),
				E('span', { 'class': 'gg-now' }, [ E('span', { 'class': 'gg-now-dot' + (d.online ? ' on' : '') }), d.online ? _('online') : _('offline') ]),
				E('button', { 'class': 'cbi-button cbi-button-remove', 'data-key': 'forget:' + d.id, 'aria-label': _('Forget') + ': ' + (d.name || d.mac || d.ip || ''), 'disabled': ro,
					'click': press(callAppsForget, d.id) }, _('Forget'))
			]);
		});
		var box = E('div', {}, [
			E('div', { 'class': 'gg-dgrp-h' }, [ E('h4', { 'class': 'gg-dgrp' }, [ _('Separate apps') ]), any && ACCOUNT ? accountLink(15) : '' ]),
			any ? E('div', { 'class': 'gg-apps' }, requests.concat(devices)) : E('div', { 'class': 'gg-acct-c' }, [
				E('div', { 'class': 'gg-acct-t' }, [ _('Install gatygo on a device and choose the apps in it.'),
					E('span', {}, [ _('Download it and manage the devices in your account.') ]) ]),
				accountLink(18)
			]),
			any ? E('p', { 'class': 'gg-app-note' }, [ _('Allow, Reject and Forget work at once.') ]) : ''
		]);
		var ages = box.querySelectorAll('.gg-ago');
		this.appsBox.querySelectorAll('.gg-ago').forEach(function(el, i) {
			if (ages[i] && el.textContent != ages[i].textContent) el.textContent = ages[i].textContent;
		});
		if (box.innerHTML != this.appsBox.innerHTML) {
			// LuCI takes the focus off a pressed button: it is given back unless it went elsewhere
			var act = document.activeElement;
			var was = this.appsBox.contains(act) ? act : (!act || act == document.body) ? this.appsPressed : null;
			dom.content(this.appsBox, Array.from(box.childNodes));
			var again = was && this.appsBox.querySelector('[data-key="%s"]'.format(was.getAttribute('data-key')));
			if (again) again.focus({ preventScroll: true });
		}
		this.appsPressed = null;
		this.appsBox.hidden = !any && !ACCOUNT;
		var empty = this.panes.devices.querySelector('#cbi-gatygo-device .gg-empty');
		if (empty) empty.textContent = this.noDevices();
		this.refreshSide();
	},

	// ask the router again: a request comes from the home network at any time. An answer that a
	// button or a later question overtook is dropped.
	refreshApps: function() {
		var turn = this.appsTurn = (this.appsTurn || 0) + 1;
		return L.resolveDefault(callApps(), null).then(L.bind(function(a) {
			if (this.appsBusy || turn != this.appsTurn) return;
			if (a && Array.isArray(a.requests) && Array.isArray(a.devices)) this.apps = a;
			this.paintApps();
		}, this));
	},

	render: function(data) {
		var st = data[0], haveUci = (data[1] !== null), self = this;
		this.status = st;
		this.rules = data[2];
		this.devices = Array.isArray(data[3]) ? data[3] : [];
		if (data[4] && Array.isArray(data[4].requests) && Array.isArray(data[4].devices)) this.apps = data[4];
		if (data[5] && data[5].mode) this.routing = data[5];
		this.panes = {};
		this.rows = {};

		// [icon, name, the line under it]
		var info = {
			subscription: [ 'link', _('Subscription'), _('link and updates') ],
			routing: [ 'route', _('Routing'), _('how traffic is split') ],
			rules: [ 'listCheck', _('My rules'), _('rules for single sites') ],
			devices: [ 'devices', _('Devices'), _('exceptions from the VPN') ],
			log: [ 'log', _('Log'), _('xray and gatygo events') ],
			advanced: [ 'tune', _('Advanced'), _('VPN failure, IPv6, limits, DNS') ],
			backup: [ 'save', _('Backup'), _('export and import settings') ]
		};
		var list = this.list = E('nav', { 'class': 'gg-list', 'aria-label': _('Sections') }), main = E('div', { 'class': 'gg-main' });
		var more = N_(SECTION_KEYS.length - 1, '%d more section', '%d more sections').format(SECTION_KEYS.length - 1);
		// a phone's layout (the main page's breakpoint): the list folds to the section shown
		this.narrow = window.matchMedia('(max-width: 860px)');
		var relayout = L.bind(this.paintFold, this);
		if (this.narrow.addEventListener) this.narrow.addEventListener('change', relayout); else this.narrow.addListener(relayout);
		SECTION_KEYS.forEach(function(k) {
			var i = info[k];
			this.rows[k] = E('button', { 'type': 'button', 'class': 'gg-row', 'data-key': k, 'click': L.bind(this.handleRow, this, k) }, [
				E('span', { 'class': 'gg-row-ic' }, icon(i[0], 20)),
				E('span', { 'class': 'gg-row-text' }, [ E('span', { 'class': 'gg-row-name' }, [ i[1] ]), E('span', { 'class': 'gg-row-desc' }, [ i[2] ]),
					E('span', { 'class': 'gg-row-more' }, [ more ]) ]),
				E('span', { 'class': 'gg-row-n' }),
				E('span', { 'class': 'gg-row-chev' }, [ icon('chevronDown', 18), icon('chevronUp', 18) ])
			]);
			list.appendChild(this.rows[k]);
			this.panes[k] = E('section', { 'class': 'gg-pane', 'data-section': k }, [
				E('h3', { 'class': 'gg-title' }, [ i[1] ]),
				E('p', { 'class': 'gg-meta' }),
				E('div', { 'class': 'gg-pane-body' })
			]);
			main.appendChild(this.panes[k]);
		}, this);

		this.logBox = E('div', { 'class': 'gg-log' }, E('p', { 'class': 'gg-empty' }, _('Loading…')));
		var versions = [ st.version ? 'gatygo ' + st.version : '', st.xray_version ? 'xray ' + st.xray_version : '' ].filter(String).join(' · ');
		// a newer release: this link opens the page of the upgrade
		var up = st.upgrade || {}, upgrade = (up.available && !(up.run && up.run.state == 'running'))
			? E('a', { 'class': 'gg-upgrade', 'href': L.url('admin/services/gatygo/upgrade') },
				[ icon('download', 13), _('Update'), E('span', { 'class': 'gg-upgrade-sep' }), E('span', { 'class': 'gg-upgrade-v' }, [ up.latest ]) ]) : '';
		var card = E('div', { 'class': 'gg-card has-side' }, [
			E('div', { 'class': 'gg-side' }, [
				E('a', { 'class': 'gg-home', 'href': L.url('admin/services/gatygo') }, [
					mark(22), E('span', { 'class': 'gg-home-w' }, 'gatygo'),
					E('span', { 'class': 'gg-home-to' }, [ icon('back', 14), _('to the main page') ])
				]),
				list,
				E('div', { 'class': 'gg-side-foot' }, [ E('span', {}, [ versions ]), upgrade ])
			]),
			main
		]);
		var page = E('div', { 'class': 'gg-adv' }, [ E('style', {}, CSS), E('h2', { 'class': 'gg-sr' }, 'gatygo'), card ]);

		return Promise.all([
			haveUci ? this.renderSettings(st) : null,
			haveUci ? this.renderRules() : null,
			haveUci ? this.renderDevices() : null
		]).then(function(nodes) {
			var noUci = E('div', { 'class': 'alert-message notice' }, _('Your account cannot read the gatygo settings.'));
			var lu = st.last_update || {}, set = nodes[0] || {};
			self.fill('subscription', set.subscription || noUci, [
				(lu.time && lu.result != 'error') ? _('Updated %s.').format(fmtAgo(+lu.time)) + ' ' : '',
				(st.auto_update === false) ? _('Automatic updates are off.')
					: st.next_update ? _('Next update in %s.').format(fmtIn(st.next_update)) : '' ]);
			self.fill('advanced', set.advanced || noUci.cloneNode(true));
			var r = self.rules || {}, note = _('Routing comes before My rules, except for blocks: they come first of all. A rule for a site covers its subdomains.');
			self.fill('rules', nodes[1] ? [ nodes[1], self.renderCheck() ] : noUci.cloneNode(true),
				[ r.profile ? _('Now, in %s').format(r.profile) + '. ' + note : note ]);
			self.appsBox = E('div', {});
			self.fill('devices', [ self.appsBox, E('h4', { 'class': 'gg-dgrp' }, [ _('Whole devices') ]), nodes[2] || noUci.cloneNode(true) ],
				_('The devices and apps in this list go online directly, without the VPN. My rules do not apply to them.'));
			var filter = segmented([ [ 'all', _('All') ], [ 'problems', _('Only problems') ] ], 'all', _('Log'),
				function(v) { self.logFilter = v; self.paintLog(); });
			self.fill('log', [
				E('div', { 'class': 'gg-logbar' }, [ filter.node,
					E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-neutral', 'click': L.bind(self.handleCopy, self) }, _('Copy')),
					E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-neutral', 'click': ui.createHandlerFn(self, 'renderLog') }, _('Refresh')) ]),
				self.logBox ], _('Last 200 xray and gatygo lines of the system log'));
			var hint = haveUci ? _('Save & Apply updates the subscription with the new settings.') : '';
			// read-only as LuCI's own footer would be: every form read-only (an account that may only read)
			var forms = Array.prototype.map.call(page.querySelectorAll('.cbi-map'), function(el) { return dom.findClassInstance(el); }).filter(Boolean);
			var ro = forms.length ? forms.every(function(m) { return m.readonly; }) : true;
			var theirs = !self.routing || self.routing.mode == 'provider';
			SECTION_KEYS.forEach(function(k) {
				if (k != 'log' && k != 'backup' && (k != 'routing' || (!theirs && haveUci))) self.panes[k].appendChild(self.saveBar(k == 'rules' ? _('New rules start working once saved.')
					: k == 'devices' ? _('Changes start working once saved.') : k == 'routing' ? '' : hint, ro));
			});
			if (!self.routing) self.fill('routing', E('p', { 'class': 'gg-empty' }, _('The routing settings could not be loaded. Reload the page.')));
			else if (!theirs && !haveUci) self.fill('routing', noUci.cloneNode(true));
			else {
				self.fill('routing', [ self.routingNotes = E('div', {}), self.routingBox = E('div', {}) ]);
				if (theirs) dom.content(self.routingBox, self.renderProvider());
				else {
					self.routingReadonly = ro;
					self.choice = self.routingOf();
					self.choiceSaved = JSON.stringify(self.choice);
					self.paintRoutingNotes();
					self.paintRouting();
				}
				self.pollRouting(40);
			}
			self.appsReadonly = ro;
			self.fill('backup', self.renderBackup(ro), _('All gatygo settings in one file: the subscription, the country, the routing, My rules and the devices.'));
			self.paintApps();
			poll.add(L.bind(self.refreshApps, self), 10);
			var saved = null;
			try { saved = window.sessionStorage.getItem('gatygo-advanced-section'); } catch (e) {}
			self.showSection(sectionKey(saved));
			self.renderLog();
			self.pollRules(40);
			return page;
		});
	}
});
