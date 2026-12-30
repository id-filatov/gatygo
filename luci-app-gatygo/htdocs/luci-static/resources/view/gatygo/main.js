'use strict';
'require view';
'require dom';
'require poll';
'require rpc';
'require uci';
'require ui';

// The main page: one block. On a wide screen every profile of the subscription is a row of a side
// list (its flag, name, the provider's description, the response time); the rest is beside it:
// the connection state with the country in it and the on/off and update buttons, the subscription
// facts, whether the usual services open through the tunnel. On a phone it is one column with the
// list folded to the profile in use. Settings and the log live on the Advanced page behind the gear.

var callStatus = rpc.declare({ object: 'gatygo', method: 'status', expect: { } });
var callUpdate = rpc.declare({ object: 'gatygo', method: 'update', expect: { started: false } });
var callSelect = rpc.declare({ object: 'gatygo', method: 'select', params: [ 'profile' ], expect: { } });
var callConnect = rpc.declare({ object: 'gatygo', method: 'connect', params: [ 'url' ], expect: { } });
var callCheck = rpc.declare({ object: 'gatygo', method: 'check', params: [ 'fresh' ], expect: { } });
var callPing = rpc.declare({ object: 'gatygo', method: 'ping', params: [ 'fresh' ], expect: { } });
var callInitAction = rpc.declare({ object: 'luci', method: 'setInitAction', params: [ 'name', 'action' ], expect: { result: false } });
var callNewurlDismiss = rpc.declare({ object: 'gatygo', method: 'newurl_dismiss', expect: { } });

var CSS = [
	'.gg { --gg-ink:var(--text-color-highest); --gg-ink-2:hsl(0 0% 32%); --gg-ink-3:hsl(0 0% 45%); --gg-line:hsl(0 0% 86%); --gg-line-2:hsl(0 0% 92%);',
	'  --gg-accent:var(--primary-color-high); --gg-accent-tint:hsl(210 80% 96%); --gg-on:var(--success-color-medium); --gg-off:hsl(0 0% 62%); --gg-bad:hsl(0 72% 50%); --gg-good:hsl(150 60% 27%); --gg-slow:hsl(30 85% 31%);',
	'  --gg-warn-ink:hsl(32 90% 26%); --gg-warn-tint:hsl(42 95% 93%); --gg-warn-line:hsl(40 75% 76%);',
	'  --gg-bad-ink:hsl(0 70% 38%); --gg-bad-tint:hsl(0 85% 96%); --gg-bad-line:hsl(0 65% 84%); --gg-heart:hsl(350 70% 45%); --gg-heart-tint:hsl(350 90% 95%);',
	'  --gg-side:color-mix(in srgb, var(--gg-line-2) 45%, var(--background-color-low));',
	'  --gg-info-ink:hsl(210 80% 36%); --gg-info-tint:hsl(210 85% 96%); --gg-info-line:hsl(210 70% 84%);',
	'  --gg-ease:cubic-bezier(.23,1,.32,1); font-variant-numeric:tabular-nums; min-width:0; overflow-wrap:anywhere; }',
	'[data-darkmode="true"] .gg { --gg-ink-2:hsl(0 0% 74%); --gg-ink-3:hsl(0 0% 62%); --gg-line:hsl(0 0% 27%); --gg-line-2:hsl(0 0% 21%);',
	'  --gg-accent-tint:hsl(210 30% 20%); --gg-off:hsl(0 0% 48%); --gg-bad:hsl(0 75% 58%); --gg-good:hsl(150 45% 62%); --gg-slow:hsl(38 75% 62%);',
	'  --gg-warn-ink:hsl(40 85% 68%); --gg-warn-tint:hsl(38 45% 15%); --gg-warn-line:hsl(38 40% 28%);',
	'  --gg-bad-ink:hsl(0 85% 76%); --gg-bad-tint:hsl(0 40% 16%); --gg-bad-line:hsl(0 40% 30%); --gg-heart:hsl(350 85% 74%); --gg-heart-tint:hsl(350 35% 19%);',
	'  --gg-info-ink:hsl(210 85% 72%); --gg-info-tint:hsl(210 35% 17%); --gg-info-line:hsl(210 35% 30%); }',
	'.gg-sr { position:absolute; width:1px; height:1px; overflow:hidden; clip-path:inset(50%); }',
	'.gg-card { margin-top:14px; padding:20px 24px 24px; border:1px solid var(--border-color-medium); border-radius:8px; background:var(--background-color-low); }',
	'.gg-card.has-side { display:grid; grid-template-columns:350px minmax(0,1fr); padding:0; overflow:hidden; }',
	'.gg-main { position:relative; min-width:0; padding:20px 24px 24px; }',
	'.gg-card-head { display:grid; grid-template-columns:minmax(0,1fr) auto; grid-template-areas:"main gear"; gap:16px 40px; align-items:start; }',
	'.gg-card-main { grid-area:main; min-width:0; }',
	'.gg-state { display:flex; flex-wrap:wrap; align-items:baseline; gap:4px 10px; margin:0 0 8px; font-size:22px; line-height:1.25; font-weight:600; letter-spacing:-.01em; color:var(--gg-ink); }',
	'.gg-state small { font-size:15px; font-weight:400; letter-spacing:0; color:var(--gg-ink-2); }',
	'.gg-dot { flex:none; align-self:center; width:10px; height:10px; border-radius:50%; background:var(--gg-off); }',
	'.gg-dot.on { background:var(--gg-on); box-shadow:0 0 0 4px color-mix(in srgb, var(--gg-on) 24%, transparent); }',
	'.gg-dot.bad { background:var(--gg-bad); box-shadow:0 0 0 4px color-mix(in srgb, var(--gg-bad) 22%, transparent); }',
	'.gg-dot.warn { background:var(--warn-color-high); animation:gg-pulse 1s ease-in-out infinite; }',
	'@keyframes gg-pulse { 50% { opacity:.35; } }',
	'.gg-state-sep { color:var(--gg-ink-3); font-weight:400; }',
	'.gg-state-country { display:inline-flex; align-items:center; gap:8px; min-width:0; }',
	// Firefox counts the flag's width with the letter-spacing and draws it without: 0.2 px short, the name broke inside the word
	'.gg-state-country > span { letter-spacing:0; }',
	'.gg-state-country.is-idle { color:var(--gg-ink-2); font-weight:500; }',
	'.gg-meta { margin:0; max-width:72ch; font-size:13px; line-height:1.5; color:var(--gg-ink-2); }',
	'.gg-facts { display:flex; flex-direction:column; gap:8px; margin:16px 0 0; padding-top:14px; border-top:1px solid var(--gg-line); min-width:0; }',
	'.gg-facts div { display:flex; gap:12px; align-items:baseline; }',
	'.gg-facts dt { flex:none; width:96px; font-size:13px; font-weight:400; color:var(--gg-ink-3); }',
	'.gg-facts dd { margin:0; font-size:13px; color:var(--gg-ink); }',
	'.gg-facts dd.bad { color:var(--gg-bad-ink); font-weight:600; }',
	'.gg-facts dd.gg-sub { display:flex; flex-wrap:wrap; align-items:center; gap:4px 0; }',
	'.gg-ilink { display:inline-grid; place-items:center; width:26px; height:26px; margin-left:6px; border-radius:6px; background:var(--gg-info-tint); color:var(--gg-accent); }',
	'.gg-ilink:hover { color:var(--gg-accent); filter:brightness(.97); } .gg-ilink:focus-visible, .gg-moved button:focus-visible { outline:2px solid var(--gg-accent); outline-offset:2px; }',
	'.gg-moved { display:inline-flex; align-items:center; gap:2px; height:22px; margin-left:8px; padding:0 2px 0 9px; border-radius:11px; background:var(--gg-info-tint); color:var(--gg-accent); font-size:11px; font-weight:600; line-height:1; white-space:nowrap; }',
	'.gg-moved button { display:grid; place-items:center; width:18px; height:18px; margin:0; padding:0; border:0; border-radius:50%; background:none; color:inherit; cursor:pointer; }',
	'.gg-gear { grid-area:gear; justify-self:end; display:grid; place-items:center; width:36px; height:36px; margin:-6px -8px 0 0; border-radius:6px; color:var(--gg-ink-2); transition:background-color 150ms var(--gg-ease), transform 120ms var(--gg-ease); }',
	'.gg-gear svg { transition:transform 400ms var(--gg-ease); }',
	'@media (hover:hover) and (pointer:fine) { .gg-gear:hover { background:var(--gg-line-2); color:var(--gg-ink); } .gg-gear:hover svg { transform:rotate(60deg); } .gg-row:not(:disabled):not(.is-on):hover { border-color:var(--gg-ink-3); } .gg-icon-btn:not(:disabled):hover { background:var(--gg-line-2); color:var(--gg-ink); } .gg-donate:hover { filter:brightness(.96) saturate(1.1); } }',
	'.gg-gear:active { transform:scale(.94); }',
	'.gg-gear:focus-visible, .gg-row:focus-visible, .gg-icon-btn:focus-visible, .gg-donate:focus-visible, .gg .cbi-button:focus-visible { outline:2px solid var(--gg-accent); outline-offset:2px; }',
	'.gg-alert { display:flex; align-items:flex-start; gap:12px; margin-top:16px; padding:12px 14px; border:1px solid var(--gg-warn-line); border-radius:6px; background:var(--gg-warn-tint); }',
	'.gg-alert.bad { border-color:var(--gg-bad-line); background:var(--gg-bad-tint); }',
	'.gg-alert-icon { flex:none; margin-top:1px; color:var(--gg-warn-ink); }',
	'.gg-alert.bad .gg-alert-icon { color:var(--gg-bad-ink); }',
	'.gg-alert.good { border-color:color-mix(in srgb, var(--gg-on) 40%, transparent); background:color-mix(in srgb, var(--gg-on) 10%, transparent); }',
	'.gg-alert.good .gg-alert-icon { color:var(--gg-good); }',
	'.gg-alert.info { border-color:var(--gg-info-line); background:var(--gg-info-tint); } .gg-alert.info .gg-alert-icon { color:var(--gg-info-ink); }',
	'.gg-alert.plain { border-color:var(--gg-line); background:var(--gg-side); } .gg-alert.plain .gg-alert-icon { color:var(--gg-ink-3); }',
	'.gg-alert .is-pre { white-space:pre-line; } .gg-alert-title + .gg-alert-text.is-pre, .gg-alert-text.is-pre:first-child { margin-top:0; color:var(--gg-ink); }',
	'.gg-alert-body { flex:1 1 0; min-width:0; }',
	'.gg-alert-title { margin:0; font-size:14px; line-height:1.4; font-weight:600; color:var(--gg-ink); }',
	'.gg-alert-text { margin:2px 0 0; max-width:80ch; font-size:13px; line-height:1.5; color:var(--gg-ink-2); }',
	'.gg-detail { margin:6px 0 0; font:12px/1.5 ui-monospace,Menlo,Consolas,monospace; color:var(--gg-ink-2); white-space:pre-wrap; }',
	'.gg-alert-actions { flex:none; align-self:center; }',
	'.gg-alert-actions a { text-decoration:none; } .gg-alert-actions .cbi-button + .cbi-button { margin-left:8px; }',
	'.gg-card-check { display:grid; grid-template-columns:minmax(0,1fr) auto; align-items:center; gap:4px 24px; margin-top:20px; padding-top:16px; border-top:1px solid var(--gg-line); }',
	'.gg-checks { display:flex; flex-wrap:wrap; gap:6px 8px; margin:0; padding:0; list-style:none; }',
	'.gg-check { display:inline-flex; align-items:center; gap:7px; padding:3px 9px 3px 4px; border:1px solid var(--gg-line); border-radius:7px; background:var(--background-color-high); font-size:13px; line-height:1.5; color:var(--gg-ink); }',
	'.gg-check.is-none { border-style:dashed; }',
	'.gg-badge { display:grid; place-items:center; flex:none; width:20px; height:20px; border-radius:5px; background:color-mix(in srgb, var(--brand) 14%, transparent); color:var(--brand); }',
	'.gg-check.is-none .gg-badge, .gg-check.is-wait .gg-badge { background:var(--gg-line-2); color:var(--gg-ink-3); }',
	'.gg-check { white-space:nowrap; } .gg-check-ms .gg-narrow { display:none; }',
	'.gg-check-ms { display:inline-flex; align-items:center; min-width:44px; font-size:12px; color:var(--gg-ink-3); }',
	'.gg-check-ms.good { color:var(--gg-good); } .gg-check-ms.slow { color:var(--gg-slow); } .gg-check-ms.bad, .gg-check-ms.none { color:var(--gg-bad-ink); }',
	'.gg-check-ms.wait::before { content:""; width:34px; height:8px; border-radius:4px; background:linear-gradient(90deg, var(--gg-line-2) 25%, var(--gg-line) 50%, var(--gg-line-2) 75%) 0 0 / 200% 100%; animation:gg-shimmer 1.1s linear infinite; }',
	'@keyframes gg-shimmer { to { background-position:-200% 0; } }',
	'.gg-checked { display:inline-flex; align-items:center; gap:6px; margin:0; justify-self:end; font-size:12px; color:var(--gg-ink-2); }',
	'.gg-icon-btn { display:grid; place-items:center; width:28px; height:28px; margin:0; padding:0; border:0; border-radius:6px; background:none; color:var(--gg-ink-2); cursor:pointer; transition:background-color 150ms var(--gg-ease), transform 120ms var(--gg-ease); }',
	'.gg-icon-btn:disabled { cursor:default; } .gg-icon-btn:disabled svg { animation:gg-spin .9s linear infinite; }',
	'.gg-icon-btn:not(:disabled):active { transform:scale(.94); }',
	'.gg-check-hint { grid-column:1 / -1; margin:2px 0 0; font-size:12px; line-height:1.5; color:var(--gg-warn-ink); }',
	'.gg-side { display:flex; flex-direction:column; min-width:0; min-height:0; background:var(--gg-side); border-right:1px solid var(--gg-line); }',
	'.gg-list { position:relative; display:flex; flex-direction:column; gap:6px; flex:1 1 0; min-height:420px; overflow:auto; padding:10px; overscroll-behavior:contain; }',
	'.gg-side-foot { display:flex; flex-direction:column; gap:2px; padding:9px 16px 10px; border-top:1px solid var(--gg-line); font-size:12px; line-height:1.5; color:var(--gg-ink-2); }',
	'.gg-side-foot p { margin:0; } .gg-measure { display:inline-flex; align-items:center; justify-content:space-between; gap:6px; } .gg-measure.bad { color:var(--gg-warn-ink); }',
	'.gg-row { position:relative; display:flex; align-items:center; gap:12px; flex:none; width:100%; min-height:52px; margin:0; padding:7px 12px 7px 10px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); color:var(--gg-ink); font:inherit; font-size:13px; text-align:left; cursor:pointer; transition:border-color 150ms var(--gg-ease), background-color 150ms var(--gg-ease), transform 120ms var(--gg-ease); }',
	'.gg-row-flag { flex:none; width:24px; font-size:20px; line-height:1; text-align:center; }',
	'.gg-row-text { display:flex; flex-direction:column; gap:1px; flex:1 1 0; min-width:0; line-height:1.3; }',
	'.gg-row-name { font-size:14px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }',
	'.gg-row-desc { font-size:12px; color:var(--gg-ink-3); white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }',
	'.gg-row-chev { flex:none; color:var(--gg-ink-3); }',
	'.gg-row:not(:disabled):not(.is-on):active { transform:scale(.98); }',
	'.gg-row.is-on { border-color:var(--gg-accent); background:var(--gg-accent-tint); box-shadow:inset 0 0 0 1px var(--gg-accent); } .gg-row.is-on .gg-row-name { font-weight:600; }',
	'.gg-row:disabled { cursor:default; color:var(--gg-ink); opacity:1; } .gg-row:disabled:not(.is-on) { opacity:.5; }',
	'.gg-row.is-busy:not(.has-ms) { padding-right:34px; }',
	'.gg-row.is-busy:not(.has-ms)::after { content:""; position:absolute; right:12px; width:12px; height:12px; border-radius:50%; border:2px solid var(--gg-accent); border-right-color:transparent; animation:gg-spin .7s linear infinite; }',
	'@keyframes gg-spin { to { transform:rotate(360deg); } }',
	'.gg-row-ms { display:inline-flex; align-items:center; justify-content:flex-end; flex:none; min-width:44px; font-size:12px; font-weight:400; color:var(--gg-ink-3); }',
	'.gg-row-ms.good { color:var(--gg-good); } .gg-row-ms.slow { color:var(--gg-slow); }',
	'.gg-row-ms.wait::before { content:""; width:30px; height:8px; border-radius:4px; background:linear-gradient(90deg, var(--gg-line-2) 25%, var(--gg-line) 50%, var(--gg-line-2) 75%) 0 0 / 200% 100%; animation:gg-shimmer 1.1s linear infinite; }',
	'.gg-row.is-busy .gg-row-ms { position:relative; color:transparent; } .gg-row.is-busy .gg-row-ms.wait::before { display:none; }',
	'.gg-row.is-busy .gg-row-ms::after { content:""; position:absolute; right:0; width:12px; height:12px; border-radius:50%; border:2px solid var(--gg-accent); border-right-color:transparent; animation:gg-spin .7s linear infinite; }',
	'.gg-told { flex:none; padding:10px 12px; border:1px solid var(--gg-line); border-radius:8px; background:var(--background-color-high); font-size:14px; line-height:1.4; color:var(--gg-ink); }',
	'.gg-pick { margin-top:16px; padding-top:16px; border-top:1px solid var(--gg-line); }',
	'.gg-pick .gg-list { flex:none; min-height:0; overflow:visible; padding:0; }',
	'.gg-pick.is-open .gg-list { margin:0 -24px; padding:10px 24px; background:var(--gg-side); border-block:1px solid var(--gg-line); }',
	'.gg-pick .gg-side-foot { padding:8px 0 0; border-top:0; }',
	'.gg-card-foot { display:flex; flex-wrap:wrap; align-items:center; gap:8px 16px; margin-top:18px; padding-top:12px; border-top:1px solid var(--gg-line); }',
	'.gg-actions { display:flex; flex-wrap:wrap; gap:8px; margin-top:14px; }',
	'.gg .cbi-button { transition:transform 120ms var(--gg-ease); }',
	'.gg .cbi-button:not(:disabled):active { transform:scale(.97); }',
	'.gg-sign { margin:0 0 0 auto; font-size:13px; line-height:1.5; color:var(--gg-ink-2); }',
	'.gg-mark { margin-right:7px; vertical-align:middle; }',
	'.gg-sign b { margin-right:6px; font-weight:700; letter-spacing:-.01em; color:var(--gg-ink); }',
	'.gg-upgrade { display:inline-flex; align-items:center; gap:6px; height:26px; margin:0 0 0 10px; padding:0 10px; border:1px solid var(--gg-warn-line); border-radius:6px; background:var(--gg-warn-tint); color:var(--gg-warn-ink); font:inherit; font-size:12px; font-weight:600; line-height:1; white-space:nowrap; vertical-align:middle; text-decoration:none; transition:transform 120ms var(--gg-ease); }',
	'.gg-upgrade:hover { border-color:rgb(82 168 236 / .8); box-shadow:0 0 8px rgb(82 168 236 / .6); color:var(--gg-warn-ink); text-decoration:none; }',
	'.gg-upgrade:active { transform:scale(.97); } .gg-upgrade:focus-visible { outline:2px solid var(--gg-accent); outline-offset:2px; }',
	'.gg-upgrade-sep { width:1px; align-self:stretch; margin:0 2px; background:currentColor; opacity:.3; } .gg-upgrade-v { font-weight:400; opacity:.75; }',
	'.gg-donate { display:inline-flex; align-items:center; gap:6px; height:26px; padding:0 9px 0 8px; border-radius:13px; background:var(--gg-heart-tint); color:var(--gg-heart); font-size:13px; font-weight:600; line-height:1; white-space:nowrap; text-decoration:none; transition:filter 150ms var(--gg-ease), transform 120ms var(--gg-ease); }',
	'.gg-donate:hover { color:var(--gg-heart); text-decoration:none; } .gg-donate:active { transform:scale(.97); } .gg-donate .gg-ext { opacity:.7; }',
	'.gg-field { display:flex; gap:8px; align-items:center; max-width:640px; margin:16px 0 0; }',
	'.gg-field input { flex:1 1 0; width:0; min-width:0; height:40px; padding:0 12px; font-size:15px; }',
	'.gg-field .cbi-button { font-size:15px; line-height:2.7em; padding:0 22px; }',
	'.gg-field.is-bad input { border-color:var(--gg-bad); box-shadow:0 0 0 1px var(--gg-bad); }',
	'.gg-field-error { margin:10px 0 0; max-width:72ch; font-size:13px; line-height:1.5; color:var(--gg-bad-ink); }',
	'@media (max-width:860px) {',
	'  .gg-card { position:relative; }',
	'  .gg-card-head { grid-template-columns:minmax(0,1fr); grid-template-areas:"main"; gap:8px; }',
	'  .gg-card-main { padding-right:40px; }',
	'  .gg-gear { position:absolute; top:8px; right:8px; margin:0; grid-area:auto; }',
	'  .gg-card-check { grid-template-columns:minmax(0,1fr); } }',
	'@media (max-width:640px) {',
	'  .gg-card { padding:16px 16px 20px; }',
	'  .gg-facts { gap:10px; } .gg-facts div { flex-direction:column; gap:1px; } .gg-facts dt { width:auto; font-size:12px; }',
	'  .gg-pick.is-open .gg-list { margin:0 -16px; padding:10px 16px; }',
	'  .gg-checks { gap:5px; } .gg-check { gap:5px; padding:3px 7px 3px 3px; } .gg-check-ms { min-width:0; } .gg-check-ms.wait::before { width:26px; }',
	'  .gg-check-ms .gg-wide { display:none; } .gg-check-ms .gg-narrow { display:inline; }',
	'  .gg-state { font-size:20px; } .gg-state-sep { display:none; } .gg-state-country { flex-basis:100%; order:3; }',
	'  .gg-gear { width:44px; height:44px; }',
	'  .gg-alert { flex-wrap:wrap; } .gg-alert-body { flex-basis:calc(100% - 32px); } .gg-alert-actions { flex-basis:100%; padding-left:32px; }',
	'  .gg-actions .cbi-button { flex:1 1 auto; }',
	'  .gg-field { flex-direction:column; align-items:stretch; } .gg-field input { width:auto; flex:none; }',
	'  .gg-upgrade { display:flex; width:fit-content; margin:6px 0 0 auto; } }',
	'@media (prefers-reduced-motion:reduce) { .gg *, .gg *::after { transition-duration:0ms !important; } .gg-dot.warn, .gg-check-ms.wait::before, .gg-row-ms.wait::before { animation:none; } .gg-gear:hover svg { transform:none; } }'
].join('\n');

// Tabler icons (MIT). width/height are attributes: an icon never grows when the styles are missing.
var ICONS = {
	gear: [ 18, 1.8, 'M10.325 4.317c.426 -1.756 2.924 -1.756 3.35 0a1.724 1.724 0 0 0 2.573 1.066c1.543 -.94 3.31 .826 2.37 2.37a1.724 1.724 0 0 0 1.065 2.572c1.756 .426 1.756 2.924 0 3.35a1.724 1.724 0 0 0 -1.066 2.573c.94 1.543 -.826 3.31 -2.37 2.37a1.724 1.724 0 0 0 -2.572 1.065c-.426 1.756 -2.924 1.756 -3.35 0a1.724 1.724 0 0 0 -2.573 -1.066c-1.543 .94 -3.31 -.826 -2.37 -2.37a1.724 1.724 0 0 0 -1.065 -2.572c-1.756 -.426 -1.756 -2.924 0 -3.35a1.724 1.724 0 0 0 1.066 -2.573c-.94 -1.543 .826 -3.31 2.37 -2.37c1 .608 2.296 .07 2.572 -1.065', 'M9 12a3 3 0 1 0 6 0a3 3 0 0 0 -6 0' ],
	warn: [ 20, 2, 'M12 9v4', 'M10.363 3.591l-8.106 13.534a1.914 1.914 0 0 0 1.636 2.871h16.214a1.914 1.914 0 0 0 1.636 -2.87l-8.106 -13.536a1.914 1.914 0 0 0 -3.274 0', 'M12 16h.01' ],
	bad: [ 20, 2, 'M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0', 'M12 8v4', 'M12 16h.01' ],
	refresh: [ 15, 2, 'M20 11a8.1 8.1 0 0 0 -15.5 -2m-.5 -4v4h4', 'M4 13a8.1 8.1 0 0 0 15.5 2m.5 4v-4h-4' ],
	youtube: [ 13, 1.9, 'M2 8a4 4 0 0 1 4 -4h12a4 4 0 0 1 4 4v8a4 4 0 0 1 -4 4h-12a4 4 0 0 1 -4 -4v-8', 'M10 9l5 3l-5 3l0 -6' ],
	instagram: [ 13, 1.9, 'M4 8a4 4 0 0 1 4 -4h8a4 4 0 0 1 4 4v8a4 4 0 0 1 -4 4h-8a4 4 0 0 1 -4 -4l0 -8', 'M9 12a3 3 0 1 0 6 0a3 3 0 0 0 -6 0', 'M16.5 7.5v.01' ],
	telegram: [ 13, 1.9, 'M15 10l-4 4l6 6l4 -16l-18 7l4 2l2 6l3 -4' ],
	whatsapp: [ 13, 1.9, 'M3 21l1.65 -3.8a9 9 0 1 1 3.4 2.9l-5.05 .9', 'M9 10a.5 .5 0 0 0 1 0v-1a.5 .5 0 0 0 -1 0v1a5 5 0 0 0 5 5h1a.5 .5 0 0 0 0 -1h-1a.5 .5 0 0 0 0 1' ],
	world: [ 13, 1.9, 'M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0', 'M3.6 9h16.8', 'M3.6 15h16.8', 'M11.5 3a17 17 0 0 0 0 18', 'M12.5 3a17 17 0 0 1 0 18' ],
	download: [ 13, 2.2, 'M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2 -2v-2', 'M7 11l5 5l5 -5', 'M12 4l0 12' ],
	heart: [ 13, 2.2, 'M19.5 12.572l-7.5 7.428l-7.5 -7.428a5 5 0 1 1 7.5 -6.566a5 5 0 1 1 7.5 6.572' ],
	arrow: [ 12, 2.2, 'M17 7l-10 10', 'M8 7l9 0l0 9' ],
	chevronDown: [ 18, 2, 'M6 9l6 6l6 -6' ],
	message: [ 14, 1.9, 'M3 20l1.3 -3.9c-2.324 -3.437 -1.426 -7.872 2.1 -10.374c3.526 -2.501 8.59 -2.296 11.845 .48c3.255 2.777 3.695 7.266 1.029 10.501c-2.666 3.235 -7.615 4.215 -11.574 2.293l-4.7 1' ],
	speakerphone: [ 20, 1.8, 'M18 8a3 3 0 0 1 0 6', 'M10 8v11a1 1 0 0 1 -1 1h-1a1 1 0 0 1 -1 -1v-5', 'M12 8h0l4.524 -3.77a.9 .9 0 0 1 1.476 .692v12.156a.9 .9 0 0 1 -1.476 .692l-4.524 -3.77h-8a1 1 0 0 1 -1 -1v-4a1 1 0 0 1 1 -1h8' ],
	info: [ 20, 2, 'M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0', 'M12 9h.01', 'M11 12h1v4h1' ],
	clock: [ 20, 2, 'M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0', 'M12 7v5l3 3' ],
	x: [ 12, 2.4, 'M18 6l-12 12', 'M6 6l12 12' ],
	chevronUp: [ 18, 2, 'M6 15l6 -6l6 6' ]
};

// The services check shows each service with its brand icon on a tint of its colour; a service
// gatygo does not know gets the world.
var BRANDS = {
	youtube: [ 'youtube', '#ff0000' ], instagram: [ 'instagram', '#e4405f' ], telegram: [ 'telegram', '#26a5e4' ], whatsapp: [ 'whatsapp', '#25d366' ]
};

function brand(name) {
	return BRANDS[String(name).toLowerCase().replace(/\s+/g, '')] || [ 'world', 'var(--gg-ink-2)' ];
}

function icon(name, cls) {
	var i = ICONS[name], ns = 'http://www.w3.org/2000/svg', svg = document.createElementNS(ns, 'svg');
	var attrs = { 'width': i[0], 'height': i[0], 'viewBox': '0 0 24 24', 'fill': 'none', 'stroke': 'currentColor', 'stroke-width': i[1],
		'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true' };
	for (var k in attrs) svg.setAttribute(k, attrs[k]);
	if (cls) svg.setAttribute('class', cls);
	i.slice(2).forEach(function(d) { var p = document.createElementNS(ns, 'path'); p.setAttribute('d', d); svg.appendChild(p); });
	return svg;
}

// The gatygo mark (docs/logo), drawn as the small-size cut: an amber tile, three routes that start
// at different points, merge and leave through the right wall. Centred on the x-height, as in the logo.
function mark() {
	var ns = 'http://www.w3.org/2000/svg', svg = document.createElementNS(ns, 'svg');
	var el = function(tag, attrs) {
		var n = document.createElementNS(ns, tag);
		for (var k in attrs) n.setAttribute(k, attrs[k]);
		return svg.appendChild(n);
	};
	[ [ 'width', 16 ], [ 'height', 16 ], [ 'viewBox', '20 20 216 216' ], [ 'class', 'gg-mark' ], [ 'aria-hidden', 'true' ] ]
		.forEach(function(a) { svg.setAttribute(a[0], a[1]); });
	el('rect', { 'x': 20, 'y': 20, 'width': 216, 'height': 216, 'rx': 52, 'fill': '#ffb020' });
	var line = { 'fill': 'none', 'stroke': '#16181d', 'stroke-width': 32, 'stroke-linecap': 'round' };
	[ 'M104 72H114C143 72 143 128 172 128', 'M54 184H114C143 184 143 128 172 128', 'M78 128H176' ]
		.forEach(function(d) { line.d = d; el('path', line); });
	line.d = 'M172 128H236'; line['stroke-linecap'] = 'butt';
	el('path', line);
	return svg;
}

// numbers and dates as LuCI's language writes them, not the browser's
var LANG = (document.documentElement.lang || '').replace(/_/g, '-') || undefined;
function fmtNum(n) { return n.toLocaleString(LANG, { minimumFractionDigits: 1, maximumFractionDigits: 1 }); }
function fmtDate(epoch) { return new Date(epoch * 1000).toLocaleDateString(LANG); }

function fmtDuration(sec) {
	sec = Math.max(0, Math.floor(sec));
	var d = Math.floor(sec / 86400), h = Math.floor(sec % 86400 / 3600), m = Math.floor(sec % 3600 / 60);
	if (d > 0) return _('%d d %d h').format(d, h);
	if (h > 0) return _('%d h %d min').format(h, m);
	return _('%d min').format(m);
}

function fmtBytes(n) {
	n = +n || 0;
	var units = [ _('%s B'), _('%s KB'), _('%s MB'), _('%s GB'), _('%s TB') ], i = 0;
	while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
	return units[i].format(i == 0 ? String(n) : fmtNum(n));
}

function fmtAgo(epoch) {
	var s = Math.floor(Date.now() / 1000) - epoch;
	if (s < 60) return _('just now');
	var n;
	if (s < 3600) { n = Math.floor(s / 60); return N_(n, '%d minute ago', '%d minutes ago').format(n); }
	if (s < 86400) { n = Math.floor(s / 3600); return N_(n, '%d hour ago', '%d hours ago').format(n); }
	n = Math.floor(s / 86400); return N_(n, '%d day ago', '%d days ago').format(n);
}

function fmtIn(epoch) {
	return fmtDuration(epoch - Math.floor(Date.now() / 1000));
}

// Panels put a flag or another emoji in front of the profile name: show it as the flag.
function splitFlag(remarks) {
	var m = /^((?:[\u{1F1E6}-\u{1F1FF}]){2}|\p{Extended_Pictographic}\uFE0F?)\s*(.+)$/u.exec(remarks || '');
	return m ? { flag: m[1], name: m[2] } : { flag: '', name: remarks || '' };
}

function country(remarks, idle) {
	var p = splitFlag(remarks);
	return E('span', { 'class': 'gg-state-country' + (idle ? ' is-idle' : '') }, [ p.flag ? E('span', {}, p.flag) : '', p.name ]);
}

// Why there is no xray core and what to do about it: button is the label of the one to press
function coreText(cause, button) {
	switch (cause) {
	case 'no_build': return _('gatygo does not work on routers with this processor.');
	case 'no_room': return _('The VPN does not work without it. The flash memory is probably full: about 35 MB are needed. Remove packages you do not need and press “%s”.').format(button);
	case 'no_memory': return _('The router ran out of memory. Reboot the router and try again.');
	case 'damaged': return _('The VPN does not work without it. The downloaded file is damaged or does not suit this router. Press “%s”.').format(button);
	// 'download', and a failure recorded before there were causes
	default: return _('The VPN does not work without it. Check whether the router has internet and GitHub opens, then press “%s”.').format(button);
	}
}

// The provider gives no servers without a device ID it accepts. The status has the setting of now, not
// what the refused request had: nothing is said of the ID while the update that sends it may be running
function hwidText(st, button) {
	return (st.send_hwid || +(st.hwid_flags || {}).always)
		? st.updating ? '' : _('Your VPN provider did not accept the ID of this router. Contact your VPN provider’s support.')
		: _('Without it your VPN provider does not send the list of countries. Turn on sending the device ID in Settings, section “Subscription”, and press “%s”.').format(button);
}

return view.extend({
	status: null,
	busy: null,            // 'select' | 'update' | 'init' | 'connect' while an action runs
	busyProfile: null,     // the profile being switched to
	urlError: null,        // the first-run link did not look like a link
	draft: null,           // what is typed in the first-run form: an update hides the form for a while
	link: null,            // the stored subscription link, shown again in the first-run form after a failed try
	painted: null,         // what the panel was last painted from
	check: null,           // the last services check: {available, tunnel, time, services}
	checking: false,       // a check is running
	checkedTunnel: null,   // the tunnel (profile and xray pid) the last check was started for; null = page just opened
	ping: null,            // the countries' response times: {time, measuring, profiles: [{remarks, ms}]}; null = not asked yet
	pinging: false,        // a ping call is on its way
	pingFor: null,         // the countries (their names) the last ping call was made for
	panel: null,
	narrow: null,          // matchMedia of the phone layout: one column, the list folded
	listOpen: false,       // the phone's list is unfolded
	sideScroll: null,      // where the side list was scrolled to; null = not shown yet

	// no form on this page: no Save & Apply footer
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load: function() {
		return Promise.all([ callStatus(), L.resolveDefault(uci.load('gatygo'), null) ]);
	},

	// Repaint only when something visible changed (times are shown to the minute), and keep what
	// the user holds: the focused control and a half-typed link.
	repaint: function() {
		var st = this.status;
		var key = JSON.stringify([ st, this.busy, this.busyProfile, this.urlError, this.check, this.checking, this.ping,
			!!(this.narrow && this.narrow.matches), this.listOpen, Math.floor(Date.now() / 60000) ],
			function(k, v) { return (k == 'uptime' && v != null) ? Math.floor(v / 60) : v; });
		if (key == this.painted) return;
		this.painted = key;

		var active = document.activeElement, focus = (active && this.panel.contains(active)) ? active.getAttribute('data-key') : null;
		var url = this.panel.querySelector('.gg-url');
		if (url) this.draft = url.value;
		// not placed yet (the first paint waits for the page): placeSide still has to do it
		var list = this.panel.querySelector('.gg-side .gg-list');
		if (list && list.isConnected && this.sideScroll != null) this.sideScroll = list.scrollTop;
		dom.content(this.panel, this.renderPanel(st));
		url = this.panel.querySelector('.gg-url');
		if (url && this.draft != null) url.value = this.draft;
		this.placeSide();
		if (focus) {
			var el = this.panel.querySelector('[data-key="' + focus.replace(/["\\]/g, '\\$&') + '"]');
			// no scrolling: the side list and the page keep where they were
			if (el && !el.disabled) el.focus({ preventScroll: true });
		}
	},

	// The side list keeps its scroll through a repaint; the first time it shows the profile in use.
	// Before the panel is on the page it has no size: then once it is.
	placeSide: function() {
		var list = this.panel.querySelector('.gg-side .gg-list');
		if (!list) return;
		if (!list.isConnected) return window.requestAnimationFrame(L.bind(this.placeSide, this));
		if (this.sideScroll != null) { list.scrollTop = this.sideScroll; return; }
		var on = list.querySelector('.gg-row.is-on');
		if (on) list.scrollTop = Math.max(0, on.offsetTop - list.clientHeight / 3);
		this.sideScroll = list.scrollTop;
	},

	refresh: function() {
		// (an answer asked for before the notice came knows nothing of it)
		var note = this.dnsNote;
		return callStatus().then(L.bind(function(st) {
			this.status = st;
			if (this.toUpgrade()) return;
			if (note && note == this.dnsNote && !st.dns_left) { this.dnsNote.remove(); this.dnsNote = null; }
			this.syncCheck();
			this.syncPing();
			this.repaint();
		}, this));
	},

	// An upgrade has a page of its own (upgrade.js): this one gives way to it while the upgrade runs
	// and until its outcome is seen there (a success is news for 5 minutes). An account that cannot
	// close the outcome is sent only to a running one. True: on the way there.
	toUpgrade: function() {
		var run = (this.status.upgrade && this.status.upgrade.run) || {};
		var news = run.state == 'failed' || (run.state == 'ok' && Date.now() / 1000 - (+run.time || 0) <= 300);
		if (run.state != 'running' && !(news && L.hasViewPermission())) return false;
		location.replace(L.url('admin/services/gatygo/upgrade'));
		return true;
	},

	// The services check belongs to one tunnel. A tunnel the page has not checked yet (the page
	// just opened, another country, a start, an update that restarted xray) gets a check by
	// itself: the daemon's recent result when the page opens, a new run after a change, once the
	// tunnel had a moment to come up.
	syncCheck: function() {
		var st = this.status;
		if (st.running !== true || !st.profile_used) { this.check = null; if (this.checkedTunnel != null) this.checkedTunnel = ''; return; }
		var tunnel = st.profile_used + ':' + st.pid;
		if (this.busy || this.checking || tunnel == this.checkedTunnel) return;
		var first = (this.checkedTunnel == null);
		this.checkedTunnel = tunnel;
		if (first) return this.runCheck(false);
		// the numbers on the page are another tunnel's: blank them now, measure in a moment
		this.checking = true;
		window.setTimeout(L.bind(this.runCheck, this, true), 2000);
	},

	runCheck: function(fresh) {
		this.checking = true;
		this.repaint();
		return callCheck(!!fresh).then(L.bind(function(r) { this.check = r; }, this), L.bind(function() { this.check = null; }, this))
			.then(L.bind(function() { this.checking = false; this.repaint(); }, this));
	},

	handleCheck: function(ev) {
		return this.runCheck(true);
	},

	// The response times belong to the subscription, not to the tunnel. Asked for once there are
	// countries to show: the daemon answers at once with what it has and measures again by itself
	// when that is older than 5 minutes or another subscription's. While it measures, the page asks
	// again. Other countries (an update or a moved subscription brought them) are asked about anew.
	syncPing: function() {
		if (this.ping != null && !this.pinging && this.pingFor != this.countryNames()) this.ping = null;
		if (this.ping == null && !this.pinging && this.status.profile_used) this.runPing(false);
	},

	countryNames: function() {
		return (this.status.profiles || []).map(function(p) { return p.remarks; }).join('\n');
	},

	runPing: function(fresh) {
		if (this.pinging) return;
		this.pinging = true;
		this.pingFor = this.countryNames();
		// a daemon from before there was a ping: no times, and no asking again
		return callPing(!!fresh).then(L.bind(function(r) { this.ping = r; }, this), L.bind(function() { this.ping = {}; }, this))
			.then(L.bind(function() {
				this.pinging = false;
				if (this.ping.measuring === true) window.setTimeout(L.bind(this.runPing, this, false), 2000);
				this.repaint();
			}, this));
	},

	handlePing: function(ev) {
		return this.runPing(true);
	},

	run: function(kind, promise) {
		this.busy = kind;
		this.repaint();
		return promise.catch(function(e) { ui.addNotification(null, E('p', {}, [ e.message ]), 'error'); })
			.then(L.bind(function() { this.busy = null; this.busyProfile = null; return this.refresh(); }, this));
	},

	handleSelect: function(profile, ev) {
		// the country in use: nothing to switch, unless the saved one is another (gone from the
		// subscription, or a switch to it failed)
		var st = this.status;
		if (profile == st.profile_used && (!st.profile || st.profile == st.profile_used)) return;
		this.busyProfile = profile;
		return this.run('select', callSelect(profile).then(function(r) {
			if (r && r.result == 'busy')
				ui.addNotification(null, E('p', _('The country cannot be changed now: the router is updating the subscription or applying settings. Try again in a minute.')), 'warning');
			else if (r && r.code == 'no_memory')
				ui.addNotification(null, E('p', _('The router ran out of memory. Reboot the router and try again.')), 'error');
		}));
	},

	// A profile in the list. On a phone the fold opens and closes the list; choosing another
	// profile closes it too.
	handleRow: function(profile, chev, ev) {
		if (chev) {
			this.listOpen = (chev == 'down');
			return this.repaint();
		}
		this.listOpen = false;
		return this.handleSelect(profile, ev);
	},

	// the "new address" notice: gone for every browser once hidden
	handleMovedDismiss: function(ev) {
		return this.run('dismiss', callNewurlDismiss());
	},

	handleUpdate: function(ev) {
		return this.run('update', callUpdate().then(function(started) {
			if (!started)
				ui.addNotification(null, E('p', _('The subscription is already being updated.')), 'warning');
		}));
	},

	handleInit: function(action, ev) {
		return this.run('init', callInitAction('gatygo', action).then(L.bind(function(ok) {
			// the VPN is off, the router's own DNS settings could not be put back (lib/dns.sh): said until they are
			if (action == 'stop' && !ok)
				this.dnsNote = ui.addNotification(null, E('p', _('The router ran out of memory. Reboot the router and try again.')), 'error');
			// procd needs a moment before the instance shows up or disappears
			return new Promise(function(resolve) { window.setTimeout(resolve, 3000); });
		}, this)));
	},

	// First run: the daemon stores the link, enables the service and starts it; the first start
	// downloads the subscription. The page then follows the status: Setting up, then Connected,
	// or the form again with what went wrong, or what the provider sent when it refuses.
	handleConnect: function(ev) {
		ev.preventDefault();
		var url = this.panel.querySelector('.gg-url').value.trim();
		// a subscription link, or the key of one server (its name, after the #, may have spaces)
		if (!/^(https?:\/\/\S+|(vless|trojan|hysteria2|hy2):\/\/[^\s#@]+@[^\s#]+(#.*)?|(vmess|ss):\/\/[^\s#]+(#.*)?)$/.test(url)) {
			this.urlError = _('Error. A subscription link starts with https://, and a key with its protocol, for example vless:// or trojan://');
			this.repaint();
			return;
		}
		this.urlError = null;
		this.link = url;
		return this.run('connect', callConnect(url).then(L.bind(function(r) {
			if (r.code == 'no_memory') {
				this.urlError = _('The router ran out of memory. Reboot the router and try again.');
				return;
			}
			if (r.started === false) {
				this.urlError = (r.code == 'no_room') ? _('The router’s flash memory is probably full. Remove packages you do not need and try again.')
					: _('gatygo could not set up the connection.');
				return;
			}
			if (r.error) throw new Error(r.error);
			// the download shows up in the status a moment after the start
			return new Promise(function(resolve) { window.setTimeout(resolve, 3000); });
		}, this)));
	},

	// What went wrong, in the user's words. The daemon's own message goes below as the detail.
	problem: function(st, running) {
		var info = st.userinfo || {}, ls = st.last_select || {};
		// a failed switch goes first: it is the latest thing done here; a failed update shows again after it
		// (while the provider refuses there is nothing to switch)
		var lu = (!st.refused && (ls.result == 'error' || ls.result == 'warning')) ? ls : (st.last_update || {});
		var exp = +info.expire || 0, total = +info.total || 0, used = (+info.upload || 0) + (+info.download || 0);
		var kept = (running && lu.result == 'error') ? ' ' + _('You stay connected with the previous settings.') : '';
		var retry = { label: _('Try again'), handler: 'handleUpdate' };

		// xray quit and procd no longer restarts it (or is about to). What the home network has now
		// is the "Internet when the VPN fails" setting: no way out (the firewall rules stay), or the
		// regular internet (the daemon took them back and says so in st.crash.direct). The daemon
		// also notes the moment and the last lines of xray's log.
		if (!running && st.crashed != null) {
			var crash = st.crash || {}, direct = (crash.direct === true);
			return { bad: !direct, crashed: true, state: _('Stopped by itself'),
				title: crash.time ? _('The VPN stopped by itself %s').format(fmtAgo(+crash.time)) : _('The VPN stopped by itself'),
				// not noted yet: procd is still trying to restart it
				text: !st.crash ? _('There is no internet now. The router is trying to start the VPN again, this takes up to a minute.')
					: direct ? _('The internet works, but without the VPN. Start turns the VPN on. If you press Turn off, the internet keeps working without the VPN.')
					: _('There is no internet now: it is blocked until the VPN starts. Start turns the VPN on, Turn off brings the internet back without the VPN.'),
				detail: [ (st.crashed == 137) ? _('Probable cause: the router ran out of memory (xray was killed, exit code 137).')
					: _('xray quit with an error (exit code %d).').format(st.crashed), crash.log ].filter(Boolean).join('\n'),
				action: { label: _('Turn off'), handler: 'handleInit', arg: 'stop' } };
		}
		// what the provider says in a refusal goes before what its numbers say;
		// the provider's own expiry notice (sub-expire) takes the place of this one
		if (!st.refused && exp && exp * 1000 < Date.now() && !(st.provider && st.provider.expire_notice))
			return { bad: true, state: _('Subscription expired'), title: _('Your subscription ended on %s').format(fmtDate(exp)),
				text: _('Pay for the subscription with your VPN provider and press Update now to get the VPN working again.') };
		if (!st.refused && total && used >= total)
			return { bad: true, state: _('Traffic used up'), title: _('You have used all %s of this period').format(fmtBytes(total)),
				text: _('Buy more traffic from your VPN provider or wait until the counter is reset, and press Update now to get the VPN working again.') };
		if (lu.result != 'error' && lu.result != 'warning')
			return null;

		var p = { detail: lu.message };
		switch (lu.code) {
		case 'fetch_failed':
			p.title = _('Couldn’t update the subscription');
			p.text = _('Your VPN provider’s server did not answer %s.').format(fmtAgo(+lu.time)) + kept +
				(st.next_update ? ' ' + _('gatygo tries again in %s.').format(fmtIn(st.next_update)) : '');
			p.action = retry;
			break;
		case 'device_limit':
			p.title = _('Too many devices on this subscription');
			p.text = _('Your VPN provider limits the number of devices and the limit is reached. Remove a device in your account, then try again.') + kept;
			p.action = retry;
			break;
		case 'hwid_required':
			p.title = _('Your VPN provider needs the device ID');
			p.text = hwidText(st, _('Update now'));
			break;
		case 'not_recognised':
			p.title = _('Your VPN provider’s server did not recognise this router');
			p.text = _('It answered, but not with a list of countries. Ask your VPN provider whether routers are supported.') + kept;
			p.action = retry;
			break;
		case 'key_unsupported':
			p.title = _('gatygo cannot use this key');
			p.text = _('Check that you copied the whole key, or ask your VPN provider for another one.') + kept;
			break;
		case 'provider_message':
			// what the provider says in place of the servers, as it wrote it
			p = { title: _('Your VPN provider sent a message instead of countries'), text: _('It says: “%s”.').format(lu.text) + kept, action: retry };
			break;
		case 'test_failed':
			// with lists of the user's own the fault may be theirs
			if (uci.get('gatygo', 'routing', 'source')) {
				p.title = _('The new settings did not fit');
				p.text = running ? _('xray does not start with them, so the VPN works with the previous ones. Try other categories or another source of the lists.')
					: _('xray does not start with them. Try other categories or another source of the lists.');
			}
			else {
				p.title = _('The new settings from your VPN provider did not fit');
				p.text = running ? _('xray does not start with them, so the VPN works with the previous ones. Try to update the subscription later or write to your VPN provider’s support.')
					: _('xray does not start with them. Try to update the subscription later or write to your VPN provider’s support.');
			}
			p.action = retry;
			break;
		case 'write_failed':
			p.title = _('Couldn’t save the subscription update');
			p.text = ((lu.text == 'no_memory') ? _('The router ran out of memory. Reboot the router and try again.')
				: _('The router’s flash memory is probably full. Remove packages you do not need and press Try again.')) +
				(running ? ' ' + _('The VPN works with the previous settings.') : '');
			p.action = retry;
			// a country chosen that could not be saved
			if (lu === ls) {
				p.title = _('Couldn’t switch to %s').format(splitFlag(ls.profile).name);
				p.action = { label: _('Try again'), handler: 'handleSelect', arg: ls.profile };
			}
			break;
		case 'geo_wait':
			// a country chosen meanwhile is saved; an update could build nothing
			if (lu === ls) {
				p.title = _('The country will change a little later');
				p.text = _('Your choice is saved and comes into force once the geo files are downloaded.');
				break;
			}
			p.title = _('The geo files are not downloaded yet');
			p.text = _('The routing needs them, so the new settings cannot be used yet.') + kept;
			p.action = retry;
			break;
		case 'lists_pending':
			p.title = _('The new routing is not in force yet');
			p.text = _('The subscription is updated, but the geo files could not be downloaded or do not fit. The next update tries again.');
			p.action = retry;
			break;
		case 'settings_failed':
			// updates only by hand: no download follows Save & Apply to report what went wrong
			p.title = _('The changes were not applied');
			p.text = (lu.text == 'no_memory') ? _('The router ran out of memory. Reboot the router and try again.') : running ? _('xray does not start with the new settings, so the VPN works with the previous ones. Undo the last change and press Save & Apply.')
				: _('xray does not start with the new settings. Undo the last change and press Save & Apply.');
			break;
		case 'profile_missing':
			if (!st.profile || st.profile == st.profile_used) return null;
			p.title = _('%s is no longer in your subscription').format(splitFlag(st.profile).name);
			p.text = (running ? _('The VPN is switched to %s. Keep it or choose another one.') : _('Now %s is selected. Keep it or choose another one.')).format(splitFlag(st.profile_used).name);
			// choosing the replacement makes it the saved country, so the warning does not come back
			p.action = { label: _('Keep this country'), handler: 'handleSelect', arg: st.profile_used };
			break;
		case 'apply_failed':
			p.title = _('Couldn’t switch to %s').format(splitFlag(st.profile).name);
			p.text = _('The country in use is still %s.').format(splitFlag(st.profile_used).name);
			p.action = { label: _('Try again'), handler: 'handleSelect', arg: st.profile };
			break;
		case 'core_failed':
			p.title = _('Couldn’t install the xray core');
			p.text = coreText(lu.text, retry.label);
			if (lu.text != 'no_build') p.action = retry;
			break;
		case 'no_cache':
			p.title = _('The subscription needs an update');
			p.text = _('There is no list of countries on the router. Press Update now to download it.');
			p.action = { label: _('Update now'), handler: 'handleUpdate' };
			break;
		default:
			p.title = (lu.result == 'error') ? _('The last update failed') : _('The last update finished with a warning');
			p.text = kept.trim();
		}
		return p;
	},

	// p: {title, text, detail, action: {label, handler, arg} | {label, href, external}}; bad, or
	// kind ('' warn, 'bad', 'good', 'info', 'plain') with its icon; pre keeps the line breaks of a
	// text from the provider
	renderAlert: function(p, dis) {
		var action = '', kind = (p.kind != null) ? p.kind : (p.bad ? 'bad' : '');
		// labels as text, never as HTML: a provider's button says what the provider sent
		if (p.action && p.action.href)
			action = E('a', { 'class': 'cbi-button ' + (p.action.external ? 'cbi-button-action' : 'cbi-button-neutral'), 'href': p.action.href,
				'target': p.action.external ? '_blank' : null, 'rel': p.action.external ? 'noopener noreferrer' : null, 'data-key': 'alert-link' }, [ p.action.label ]);
		else if (p.action)
			action = E('button', { 'class': 'cbi-button cbi-button-neutral', 'type': 'button', 'disabled': dis, 'data-key': 'alert-action',
				'click': (p.action.arg != null) ? ui.createHandlerFn(this, p.action.handler, p.action.arg) : ui.createHandlerFn(this, p.action.handler) }, [ p.action.label ]);
		return E('div', { 'class': 'gg-alert' + (kind ? ' ' + kind : ''), 'role': (kind == 'bad') ? 'alert' : 'status' }, [
			icon(p.icon || ((kind == 'bad') ? 'bad' : 'warn'), 'gg-alert-icon'),
			E('div', { 'class': 'gg-alert-body' }, [
				// as text, never as HTML: country names, messages and xray's log come from outside
				p.title ? E('p', { 'class': 'gg-alert-title' }, [ p.title ]) : '',
				p.text ? E('p', { 'class': 'gg-alert-text' + (p.pre ? ' is-pre' : '') }, [ p.text ]) : '',
				p.detail ? E('p', { 'class': 'gg-detail' }, [ p.detail ]) : ''
			]),
			action ? E('div', { 'class': 'gg-alert-actions' }, action) : ''
		]);
	},

	// Do the usual services open through the tunnel? A tile per service with its brand icon; the
	// number says how fast (the time to the end of the TLS handshake) and its colour how good,
	// a dashed tile with a grey icon did not answer. Plain items: only ↻ is a button. When nothing
	// opens, another country is suggested only if one answers (silent: none does, the line under
	// the countries says so; others: another one does).
	renderCheck: function(silent, others) {
		var c = this.check, busy = this.checking;
		if (!c || !c.available || !Array.isArray(c.services) || !c.services.length) return '';
		// the icon tells the service: its name is in the tooltip and for screen readers. On a phone
		// a dash stands for no reply, so the four fit in one line.
		var items = c.services.map(function(sv) {
			var ms = sv.ms, st = busy ? 'wait' : (ms == null) ? 'none' : 'ok', b = brand(sv.name);
			var said = busy ? '' : (ms == null) ? _('no reply') : (ms < 1000) ? _('%d ms').format(ms) : _('%s s').format(fmtNum(ms / 1000));
			return E('li', { 'class': 'gg-check is-' + st, 'style': '--brand:' + b[1], 'title': said ? sv.name + ': ' + said : sv.name }, [
				E('span', { 'class': 'gg-badge' }, icon(b[0])), E('span', { 'class': 'gg-sr' }, [ sv.name ]),
				E('span', { 'class': 'gg-check-ms ' + (busy ? 'wait' : ms == null ? 'none' : ms < 1000 ? 'good' : ms < 2000 ? 'slow' : 'bad') },
					(ms == null && !busy) ? [ E('span', { 'class': 'gg-wide' }, [ said ]), E('span', { 'class': 'gg-narrow', 'aria-hidden': 'true' }, [ '—' ]) ] : [ said ]) ]);
		});
		var none = !busy && c.services.every(function(sv) { return sv.ms == null; });
		return E('div', { 'class': 'gg-card-check' }, [
			E('ul', { 'class': 'gg-checks', 'title': _('Checked through the VPN'), 'aria-live': 'polite' }, items),
			E('p', { 'class': 'gg-checked' }, [ busy ? _('Checking…') : _('Checked %s').format(fmtAgo(+c.time)),
				E('button', { 'class': 'gg-icon-btn', 'type': 'button', 'disabled': busy ? '' : null, 'title': _('Check again'), 'aria-label': _('Check again'),
					'data-key': 'recheck', 'click': ui.createHandlerFn(this, 'handleCheck') }, icon('refresh')) ]),
			(none && !silent) ? E('p', { 'class': 'gg-check-hint' }, others ? _('Nothing opens through this country. Try another one.')
				: _('Nothing opens through this country.')) : ''
		]);
	},

	// the first-run form: paste the link, press Connect. After a failed try the stored link stays
	// in the field and the button says Update: fix the link or the settings and try again
	renderSetup: function(st, dis) {
		var lu = st.last_update || {}, failed = st.configured && lu.result == 'error', error = this.urlError, detail = null;
		if (!error && failed) {
			// the provider's message is told whole above it
			detail = (lu.code == 'provider_message') ? null : lu.message;
			error = (lu.code == 'fetch_failed') ? _('This link did not work. Check that you copied the whole link from your VPN provider.')
				: (lu.code == 'not_recognised') ? _('The server answered, but not with a list of countries. Ask your VPN provider whether routers are supported.')
				: (lu.code == 'key_unsupported') ? _('gatygo cannot use this key. Check that you copied the whole key, or ask your VPN provider for another one.')
				: (lu.code == 'provider_message') ? _('Your VPN provider sent a message instead of countries: “%s”.').format(lu.text)
				: (lu.code == 'device_limit') ? _('Too many devices on this subscription. Remove a device in your VPN provider’s account and try again.')
				: (lu.code == 'hwid_required') ? _('Your VPN provider needs the device ID') + '. ' + hwidText(st, _('Update'))
				: (lu.code == 'core_failed') ? _('Couldn’t install the xray core') + '. ' + coreText(lu.text, _('Update'))
				: (lu.code == 'write_failed') ? ((lu.text == 'no_memory') ? _('The router ran out of memory. Reboot the router and try again.')
					: _('The router’s flash memory is probably full. Remove packages you do not need and try again.'))
				: _('gatygo could not set up the connection.');
		}
		return [
			E('p', { 'class': 'gg-state' }, [ E('span', { 'class': 'gg-dot' }), _('Not set up yet') ]),
			E('p', { 'class': 'gg-meta' }, _('Paste a subscription link or a key (vless, vmess, trojan, ss or hysteria2).')),
			E('form', { 'class': 'gg-field' + (error ? ' is-bad' : ''), 'novalidate': '', 'submit': ui.createHandlerFn(this, 'handleConnect') }, [
				E('input', { 'class': 'cbi-input-text gg-url', 'type': 'url', 'placeholder': _('Paste a link or key'), 'aria-label': _('Subscription link or key'), 'autocomplete': 'off', 'data-key': 'url', 'value': failed ? this.link : null }),
				E('button', { 'class': 'cbi-button cbi-button-action important', 'type': 'submit', 'disabled': dis, 'data-key': 'connect' }, failed ? _('Update') : _('Connect'))
			]),
			error ? E('p', { 'class': 'gg-field-error' }, [ error ]) : '',
			detail ? E('p', { 'class': 'gg-detail' }, [ detail ]) : ''
		];
	},

	renderPanel: function(st) {
		var updating = st.updating === true, hasConfig = !!st.profile_used;
		var profiles = Array.isArray(st.profiles) ? st.profiles : [], lu = st.last_update || {};
		var up = st.upgrade || {};
		// the provider refuses to give servers: no countries and no VPN, in their place the names it sent
		// (none when the last update ended otherwise: they are of the answer before it)
		var refused = hasConfig ? null : (st.refused || null);
		var told = (refused && refused.code == lu.code && Array.isArray(refused.rows)) ? refused.rows : [];
		// nothing was ever set up, and nothing to show or to turn off: the form with the link and the error
		if (refused && refused.first && !refused.block && !(refused.rows || []).length) refused = null;
		var ready = hasConfig || !!refused;
		if (ready) this.draft = null;
		// (at a refusal xray goes a moment after the countries)
		var running = st.running === true && !refused;
		// after a reboot the VPN waits for the default geo files (they are kept in RAM)
		var geoWait = (!running && st.geo && st.geo.wait) || null;
		// E() writes every non-null attribute, so a boolean false would still disable the control
		var dis = (!!this.busy || updating) ? '' : null;
		var problem = (ready && this.busy != 'select') ? this.problem(st, running) : null;
		var main = [];

		if (!ready && (updating || this.busy == 'connect')) {
			main.push(E('p', { 'class': 'gg-state' }, [ E('span', { 'class': 'gg-dot warn' }), _('Setting up') ]));
			main.push(E('p', { 'class': 'gg-meta' }, E('span', { 'class': 'spinning' }, _('Downloading the subscription…'))));
		}
		else if (!ready) {
			main = this.renderSetup(st, dis);
		}
		else if (this.busy == 'select' && running) {
			main.push(E('p', { 'class': 'gg-state' }, [ E('span', { 'class': 'gg-dot warn' }), _('Switching'),
				E('span', { 'class': 'gg-state-sep' }, '·'), country(this.busyProfile) ]));
			main.push(E('p', { 'class': 'gg-meta' }, _('Connections drop for a few seconds.')));
		}
		else if (running) {
			main.push(E('p', { 'class': 'gg-state' }, (problem && problem.state)
				? [ E('span', { 'class': 'gg-dot bad' }), problem.state, E('span', { 'class': 'gg-state-sep' }, '·'), country(st.profile_used, true) ]
				: [ E('span', { 'class': 'gg-dot on' }), _('Connected'), E('span', { 'class': 'gg-state-sep' }, '·'), country(st.profile_used),
					(st.uptime != null) ? E('small', {}, fmtDuration(st.uptime)) : '' ]));
			if (updating || this.busy == 'update')
				main.push(E('p', { 'class': 'gg-meta' }, E('span', { 'class': 'spinning' }, _('Updating the subscription…'))));
			else
				main.push(E('p', { 'class': 'gg-meta' }, [
					(lu.time && lu.result != 'error') ? _('Updated %s.').format(fmtAgo(+lu.time)) + ' ' : '',
					(st.auto_update === false) ? _('Automatic updates are off.')
						: st.next_update ? _('Next update in %s.').format(fmtIn(st.next_update)) : '' ]));
		}
		else if (geoWait) {
			main.push(E('p', { 'class': 'gg-state' }, [ E('span', { 'class': 'gg-dot ' + (geoWait.block ? 'bad' : 'warn') }), (geoWait.state == 'unfit') ? _('The VPN is not running') : _('Starting the VPN'),
				E('span', { 'class': 'gg-state-sep' }, '·'), country(st.profile_used, true) ]));
			main.push(E('p', { 'class': 'gg-meta' + ((geoWait.state == 'unfit' || geoWait.state == 'failed') ? '' : ' spinning') }, [
				(geoWait.state == 'unfit')
					? _('The new geo files do not fit the routing rules. Press Update now to update the subscription.')
				: (geoWait.state == 'failed')
					? _('Couldn’t download the geo files. gatygo tries again by itself.')
					: _('The router was rebooted. The geo files are downloading, then the VPN starts by itself.'),
				' ', geoWait.block ? _('Until it starts there is no internet access.') : _('Until it starts traffic goes directly, without the VPN.') ]));
		}
		else {
			var state = (problem && problem.crashed) ? problem.state : null;
			main.push(E('p', { 'class': 'gg-state' }, [ E('span', { 'class': 'gg-dot' + ((state || (refused && refused.block)) ? ' bad' : '') }), state || _('Disconnected') ]
				.concat(refused ? [] : [ E('span', { 'class': 'gg-state-sep' }, '·'), country(this.busyProfile || st.profile_used, true) ])));
			main.push(E('p', { 'class': 'gg-meta' }, (updating || this.busy == 'update')
				? E('span', { 'class': 'spinning' }, _('Updating the subscription…'))
				: state ? '' : (refused && refused.block) ? _('There is no internet now: it is blocked until the VPN starts.')
				// the refusal is over and xray is about to start (updates are planned only for a VPN that is
				// on): the home network may still be closed
				: (!refused && st.next_update) ? '' : _('The VPN is off, devices go online directly.')));
		}

		// the response time of a profile: its fastest server, from the router and not through the VPN
		var pg = (!refused && this.ping) || {}, measuring = (pg.measuring === true), times = Object.create(null);
		(Array.isArray(pg.profiles) ? pg.profiles : []).forEach(function(p) { times[p.remarks] = p.ms; });

		var selected = (this.busy == 'select') ? this.busyProfile : st.profile_used;
		// one profile of the subscription: its flag, name, the provider's description and the
		// response time; chev ('down' | 'up') makes it the phone's fold of the list
		var row = L.bind(function(p, chev) {
			var f = splitFlag(p.remarks), on = (p.remarks == selected), ms = times[p.remarks], hasMs = measuring || (p.remarks in times);
			var desc = (p.description != null) ? String(p.description) : '';
			return E('button', { 'class': 'gg-row' + (on ? ' is-on' : '') + (on && this.busy == 'select' ? ' is-busy' : '') + (hasMs ? ' has-ms' : ''), 'type': 'button',
				// the fold opens and closes the list: a disclosure, and usable during an update
				'aria-pressed': chev ? null : (on ? 'true' : 'false'), 'aria-expanded': chev ? String(chev == 'up') : null, 'disabled': chev ? null : dis,
				'title': desc ? f.name + '\n' + desc : f.name, 'data-key': 'chip:' + p.remarks,
				'click': ui.createHandlerFn(this, 'handleRow', p.remarks, chev || '') }, [
				E('span', { 'class': 'gg-row-flag' }, [ f.flag ]),
				// as text, never as HTML: names and descriptions come from the subscription
				E('span', { 'class': 'gg-row-text' }, [ E('span', { 'class': 'gg-row-name' }, [ f.name ]), desc ? E('span', { 'class': 'gg-row-desc' }, [ desc ]) : '' ]),
				hasMs ? E('span', { 'class': 'gg-row-ms' + (measuring ? ' wait' : ms == null ? '' : ms <= 60 ? ' good' : ms >= 120 ? ' slow' : ''),
					'title': measuring ? null : (ms == null) ? _('No reply from this server') : _('Response time from your router to this server') },
					[ measuring ? '' : (ms == null) ? '—' : _('%d ms').format(ms) ]) : '',
				chev ? icon((chev == 'up') ? 'chevronUp' : 'chevronDown', 'gg-row-chev') : '' ]);
		}, this);

		var measure = '';
		var silent = !measuring && pg.time != null && profiles.length > 0 && profiles.every(function(p) { return times[p.remarks] == null; });
		var others = !measuring && profiles.some(function(p) { return p.remarks != st.profile_used && times[p.remarks] != null; });
		if (measuring || pg.time != null) {
			measure = E('p', { 'class': 'gg-measure' + (silent ? ' bad' : '') }, [
				E('span', {}, measuring ? _('Measuring response time…') : silent ? _('No server answered: the router has no internet, or your VPN provider has an outage.')
					: _('Response time measured %s').format(fmtAgo(+pg.time))),
				E('button', { 'class': 'gg-icon-btn', 'type': 'button', 'disabled': measuring ? '' : null, 'title': _('Measure again'), 'aria-label': _('Measure again'),
					'data-key': 'remeasure', 'click': ui.createHandlerFn(this, 'handlePing') }, icon('refresh')) ]);
		}
		var sideFoot = measure ? E('div', { 'class': 'gg-side-foot' }, [ measure ]) : '';

		// the list: a panel of its own on a wide screen; on a phone, folded to the profile in use
		// under the buttons (open when that profile is not in the list)
		var list = (hasConfig && profiles.length) ? profiles : [], narrow = !!(this.narrow && this.narrow.matches), side = '', pick = '';
		if (list.length && !narrow) {
			side = E('div', { 'class': 'gg-side' }, [
				E('div', { 'class': 'gg-list', 'role': 'group', 'aria-label': _('Country') }, list.map(function(p) { return row(p); })), sideFoot ]);
		}
		else if (list.length) {
			var cur = list.filter(function(p) { return p.remarks == selected; })[0], open = this.listOpen || !cur;
			pick = E('div', { 'class': 'gg-pick' + (open ? ' is-open' : '') }, open
				? [ E('div', { 'class': 'gg-list', 'role': 'group', 'aria-label': _('Country') },
					list.map(function(p) { return row(p, (cur && p.remarks == cur.remarks) ? 'up' : null); })), sideFoot ]
				// folded, the outage sentence stays: the services check leaves it to this line
				: [ row(cur, 'down'), silent ? E('div', { 'class': 'gg-side-foot' }, [ measure ]) : '' ]);
		}
		else if (told.length) {
			// as text, never as HTML, and as sent: these are not countries, nothing to choose or measure
			var tiles = E('div', { 'class': 'gg-list', 'role': 'list' }, told.map(function(t) { return E('div', { 'class': 'gg-told', 'role': 'listitem' }, [ t ]); }));
			if (narrow) pick = E('div', { 'class': 'gg-pick is-open' }, [ tiles ]);
			else side = E('div', { 'class': 'gg-side' }, [ tiles ]);
		}

		var button = L.bind(function(cls, label, handler, arg) {
			return E('button', { 'class': 'cbi-button ' + cls, 'type': 'button', 'disabled': dis, 'data-key': 'act:' + label,
				'click': (arg != null) ? ui.createHandlerFn(this, handler, arg) : ui.createHandlerFn(this, handler) }, label);
		}, this);
		// the on/off button keeps its place whatever the state; Stop then Start is the restart
		if (ready) {
			var update = button('cbi-button-action', _('Update now'), 'handleUpdate');
			// while the geo files download the update would only wait for them
			if (geoWait && geoWait.state != 'unfit') update.disabled = true;
			main.push(E('div', { 'class': 'gg-actions' }, [
				refused ? (refused.block ? button('cbi-button-negative', _('Turn off'), 'handleInit', 'stop') : '')
				: (running || geoWait) ? button('cbi-button-negative', _('Stop'), 'handleInit', 'stop') : button('cbi-button-apply', _('Start'), 'handleInit', 'start'),
				update ]));
		}

		var body = [
			E('div', { 'class': 'gg-card-head' }, [
				E('div', { 'class': 'gg-card-main' }, main),
				E('a', { 'class': 'gg-gear', 'href': L.url('admin/services/gatygo/advanced'), 'title': _('Advanced: settings, my rules, log'),
					'aria-label': _('Advanced: settings, my rules, log'), 'data-key': 'gear' }, icon('gear'))
			]),
			problem ? this.renderAlert(problem, dis) : '',
			ready ? this.renderProviderAlert(st, dis) : '',
			pick,
			ready ? this.renderFacts(st) : '',
			ready ? this.renderAnnounce(st) : '',
			(hasConfig && running && this.busy != 'select') ? this.renderCheck(silent, others) : '',
			E('div', { 'class': 'gg-card-foot' }, [
				E('a', { 'class': 'gg-donate', 'href': 'https://filatov.page', 'target': '_blank', 'rel': 'noopener', 'data-key': 'donate' }, [ icon('heart'), _('Donate'), icon('arrow', 'gg-ext') ]),
				E('p', { 'class': 'gg-sign' }, [ mark(), E('b', {}, 'gatygo'), st.version || '',
					up.available ? E('a', { 'class': 'gg-upgrade', 'href': L.url('admin/services/gatygo/upgrade'), 'data-key': 'upgrade' }, [ icon('download'), _('Update'), E('span', { 'class': 'gg-upgrade-sep' }), E('span', { 'class': 'gg-upgrade-v' }, [ up.latest ]) ]) : '' ])
			])
		];
		return side ? E('section', { 'class': 'gg-card has-side' }, [ side, E('div', { 'class': 'gg-main' }, body) ])
			: E('section', { 'class': 'gg-card' }, body);
	},

	// The provider's coloured announcement (sub-info), or in its place the provider's notice that
	// the subscription ends within 3 days or has ended (sub-expire)
	renderProviderAlert: function(st, dis) {
		var pv = st.provider || {}, exp = +(st.userinfo || {}).expire || 0, left = exp - Date.now() / 1000;
		var link = function(url, label) { return (label && /^https?:\/\//i.test(url || '')) ? { href: url, label: label, external: true } : null; };
		if (pv.expire_notice && exp && left <= 3 * 86400) {
			var d = Math.floor(left / 86400);
			return this.renderAlert({ kind: (left <= 0) ? 'bad' : '', icon: 'clock',
				title: (left <= 0) ? _('Your subscription has ended') : (d >= 1) ? N_(d, 'Your subscription ends in %d day', 'Your subscription ends in %d days').format(d)
					: _('Your subscription ends in less than a day'),
				action: link(pv.expire_notice.link, _('Renew')) }, dis);
		}
		var info = pv.info;
		if (!info || !info.text) return '';
		return this.renderAlert({ kind: { red: 'bad', green: 'good' }[info.color] || 'info', icon: 'info', text: info.text, pre: true,
			action: link(info.button_link, info.button_text) }, dis);
	},

	// The provider's announcement, as it was sent
	renderAnnounce: function(st) {
		var a = (st.provider || {}).announce;
		return a ? this.renderAlert({ kind: 'plain', icon: 'speakerphone', text: a, pre: true }, null) : '';
	},

	// The subscription: its name, how much traffic is used and until when it runs
	renderFacts: function(st) {
		var info = st.userinfo || {}, used = (+info.upload || 0) + (+info.download || 0), total = +info.total || 0, exp = +info.expire || 0, facts = [];
		// the provider's name, its site and support, and that it moved the subscription (hidden by ×)
		var pv = st.provider || {}, sub = [];
		var web = function(url) { return /^https?:\/\//i.test(url || ''); };
		var ilink = function(url, ic, label, key) {
			return E('a', { 'class': 'gg-ilink', 'href': url, 'target': '_blank', 'rel': 'noopener noreferrer', 'title': label, 'aria-label': label, 'data-key': key }, icon(ic));
		};
		if (st.title) sub.push(E('span', {}, [ st.title ]));
		if (web(pv.site)) sub.push(ilink(pv.site, 'world', _('VPN provider’s website'), 'site'));
		if (web(pv.support)) sub.push(ilink(pv.support, 'message', _('Support'), 'support'));
		if (st.url_moved)
			sub.push(E('span', { 'class': 'gg-moved', 'title': _('On %s your VPN provider moved the subscription to a new address').format(fmtDate(st.url_moved)) }, [
				_('new address'), E('button', { 'type': 'button', 'title': _('Hide'), 'aria-label': _('Hide'), 'data-key': 'moved-dismiss',
					'click': ui.createHandlerFn(this, 'handleMovedDismiss') }, icon('x')) ]));
		if (sub.length) facts.push(E('div', {}, [ E('dt', {}, _('Subscription')), E('dd', { 'class': 'gg-sub' }, sub) ]));
		if (used || total)
			facts.push(E('div', {}, [ E('dt', {}, _('Traffic')), E('dd', { 'class': (total && used >= total) ? 'bad' : null },
				total ? _('%s of %s used').format(fmtBytes(used), fmtBytes(total)) : _('%s used, no limit').format(fmtBytes(used))) ]));
		if (exp) {
			var days = Math.floor((exp - Date.now() / 1000) / 86400);
			facts.push(E('div', {}, [ E('dt', {}, _('Expires')), E('dd', { 'class': (days < 0) ? 'bad' : null },
				fmtDate(exp) + ', ' + ((days > 0) ? N_(days, 'in %d day', 'in %d days').format(days) : (days < 0) ? _('expired %s').format(fmtAgo(exp))
					: (fmtDate(exp) == fmtDate(Date.now() / 1000)) ? _('today') : _('in less than a day'))) ]));
		}
		return facts.length ? E('dl', { 'class': 'gg-facts' }, facts) : '';
	},

	render: function(data) {
		var st = data[0];
		this.status = st;
		this.link = uci.get('gatygo', 'main', 'sub_url') || null;
		this.panel = E('div', {});
		// the phone layout follows the width: a turn of the phone or a resize repaints
		this.narrow = window.matchMedia('(max-width: 860px)');
		var relayout = L.bind(function() { this.painted = null; this.repaint(); }, this);
		if (this.narrow.addEventListener) this.narrow.addEventListener('change', relayout); else this.narrow.addListener(relayout);
		if (this.toUpgrade()) return this.panel;
		this.syncCheck();
		this.syncPing();
		this.repaint();
		poll.add(L.bind(this.refresh, this), 5);
		return E('div', { 'class': 'gg' }, [ E('style', {}, CSS), E('h2', { 'class': 'gg-sr' }, 'gatygo'), this.panel ]);
	}
});
