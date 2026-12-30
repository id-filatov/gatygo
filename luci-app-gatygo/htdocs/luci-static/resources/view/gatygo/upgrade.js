'use strict';
'require view';
'require dom';
'require rpc';
'require ui';

// The upgrade of gatygo, and nothing else: the question, the progress, the outcome. Both Update
// buttons lead here, and the main page sends here while an upgrade runs or its outcome was not
// seen. The router upgrades by itself: the page only follows it from the status.

var callStatus = rpc.declare({ object: 'gatygo', method: 'status', expect: { } });
var callUpgrade = rpc.declare({ object: 'gatygo', method: 'upgrade', params: [ 'action' ], expect: { } });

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
	'.gg .cbi-button { transition:transform 120ms var(--gg-ease); }',
	'.gg .cbi-button:not(:disabled):active { transform:scale(.97); }',
	'.gg-up { display:flex; flex-direction:column; min-height:370px; padding:0; }',
	'.gg-up-top { display:flex; align-items:center; justify-content:space-between; padding:14px 20px; border-bottom:1px solid var(--gg-line); font-size:15px; color:var(--gg-ink); }',
	'.gg-up-top b { display:inline-flex; align-items:center; gap:8px; } .gg-up-top a { font-size:13px; text-decoration:none; }',
	'.gg-up-body { box-sizing:border-box; width:100%; max-width:400px; margin:auto; padding:28px 20px; }',
	'.gg-up-title { margin:0 0 8px; padding:0; border:0; font-size:22px; line-height:1.25; font-weight:600; letter-spacing:-.01em; color:var(--gg-ink); }',
	'.gg-up-ver { display:flex; flex-wrap:wrap; gap:0 8px; margin:0 0 14px; font-size:14px; line-height:1.5; color:var(--gg-ink-2); } .gg-up-ver b { color:var(--gg-ink); }',
	'.gg-up-text { margin:0; font-size:14px; line-height:1.5; color:var(--gg-ink-2); }',
	'.gg-up-actions { display:flex; flex-wrap:wrap; gap:8px; margin-top:20px; }',
	'.gg-steps { margin:14px 0; padding:0; list-style:none; font-size:15px; line-height:1.5; }',
	'.gg-step { display:flex; align-items:center; gap:10px; padding:5px 0; color:var(--gg-ink-3); }',
	'.gg-step.ok, .gg-step.skip, .gg-step.warn { color:var(--gg-ink); } .gg-step.now { color:var(--gg-ink); font-weight:600; } .gg-step.fail { color:var(--gg-bad-ink); font-weight:600; }',
	'.gg-step-ic { flex:none; display:grid; place-items:center; box-sizing:border-box; width:18px; height:18px; border-radius:50%; font-size:10px; font-weight:800; line-height:1; color:#fff; }',
	'.gg-step.ok .gg-step-ic { background:var(--gg-on); } .gg-step.warn .gg-step-ic { background:var(--warn-color-high); } .gg-step.fail .gg-step-ic { background:var(--gg-bad); }',
	'.gg-step.now .gg-step-ic { border:2px solid var(--warn-color-high); border-right-color:transparent; animation:gg-spin .8s linear infinite; }',
	'.gg-step.todo .gg-step-ic { border:1.5px solid var(--gg-off); } .gg-step.skip .gg-step-ic { border:1.5px dashed var(--gg-ink-3); }',
	'.gg-step-note { font-weight:400; color:var(--gg-ink-2); }',
	'.gg-alert { display:flex; align-items:flex-start; gap:12px; margin-top:16px; padding:12px 14px; border:1px solid var(--gg-warn-line); border-radius:6px; background:var(--gg-warn-tint); }',
	'.gg-alert.bad { border-color:var(--gg-bad-line); background:var(--gg-bad-tint); }',
	'.gg-alert-body { flex:1 1 0; min-width:0; }',
	'.gg-alert-title { margin:0; font-size:14px; line-height:1.4; font-weight:600; color:var(--gg-ink); }',
	'.gg-alert-text { margin:2px 0 0; max-width:80ch; font-size:13px; line-height:1.5; color:var(--gg-ink-2); }',
	'@keyframes gg-spin { to { transform:rotate(360deg); } }',
	'@media (max-width:640px) { .gg-up { min-height:0; } .gg-up-actions .cbi-button { flex:1 1 0; justify-content:center; text-align:center; } }',
	'@media (prefers-reduced-motion:reduce) { .gg * { transition-duration:0ms !important; } .gg-step.now .gg-step-ic { animation:none; } }'
].join('\n');

// The gatygo mark (docs/logo), drawn as the small-size cut: an amber tile, three routes that start
// at different points, merge and leave through the right wall. Centred on the x-height, as in the logo.
function mark() {
	var ns = 'http://www.w3.org/2000/svg', svg = document.createElementNS(ns, 'svg');
	var el = function(tag, attrs) {
		var n = document.createElementNS(ns, tag);
		for (var k in attrs) n.setAttribute(k, attrs[k]);
		return svg.appendChild(n);
	};
	[ [ 'width', 22 ], [ 'height', 22 ], [ 'viewBox', '20 20 216 216' ], [ 'aria-hidden', 'true' ] ]
		.forEach(function(a) { svg.setAttribute(a[0], a[1]); });
	el('rect', { 'x': 20, 'y': 20, 'width': 216, 'height': 216, 'rx': 52, 'fill': '#ffb020' });
	var line = { 'fill': 'none', 'stroke': '#16181d', 'stroke-width': 32, 'stroke-linecap': 'round' };
	[ 'M104 72H114C143 72 143 128 172 128', 'M54 184H114C143 184 143 128 172 128', 'M78 128H176' ]
		.forEach(function(d) { line.d = d; el('path', line); });
	line.d = 'M172 128H236'; line['stroke-linecap'] = 'butt';
	el('path', line);
	return svg;
}

return view.extend({
	status: null,
	before: null,          // the progress file as it was when Update was pressed: until it changes, the start is under way
	startedAt: 0,
	seen: false,           // this page saw the upgrade run: its success reloads the page (the new version's one)
	timer: null,
	painted: null,
	panel: null,

	// no form on this page: no Save & Apply footer
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load: function() {
		return callStatus();
	},

	// the progress of the upgrade ($GATYGO_RUN/upgrade.json), {} when there is none
	run: function() {
		return (this.status && this.status.upgrade && this.status.upgrade.run) || {};
	},

	// ask | running | ok | failed, null: nothing to show here. A success is news for 5 minutes, as
	// on the main page, which sends here.
	state: function() {
		var run = this.run();
		if (this.before != null) return 'running';
		if (run.state == 'running' || run.state == 'failed') return run.state;
		if (run.state == 'ok' && Date.now() / 1000 - (+run.time || 0) <= 300) return 'ok';
		return (this.status && this.status.upgrade && this.status.upgrade.available) ? 'ask' : null;
	},

	toMain: function() {
		location.replace(L.url('admin/services/gatygo'));
	},

	// asked every 2 s while the upgrade runs; rpcd restarts while the packages install: the last
	// progress stays, without a word
	tick: function() {
		if (this.timer) return;
		this.timer = window.setTimeout(L.bind(function() {
			this.timer = null;
			return callStatus().then(L.bind(function(st) {
				if (st != null && typeof st == 'object') this.status = st;
			}, this), function() {}).then(L.bind(this.update, this));
		}, this), 2000);
	},

	update: function() {
		// the run writes its first step a moment after the start; one that never does is given up on
		if (this.before != null && (JSON.stringify(this.run()) != this.before || Date.now() - this.startedAt > 15000))
			this.before = null;
		var state = this.state();
		if (state == 'running') {
			this.seen = true;
			this.tick();
		}
		else if (this.seen && state == 'ok') {
			location.reload();
			return;
		}
		else if (state == null) {
			this.toMain();
			return;
		}
		this.repaint(state);
	},

	repaint: function(state) {
		var key = JSON.stringify([ state, this.before != null, this.status.upgrade ]);
		if (key == this.painted) return;
		this.painted = key;
		dom.content(this.panel, this.renderPanel(state));
	},

	handleStart: function(ev) {
		var before = JSON.stringify(this.run());
		return callUpgrade('start').then(L.bind(function(r) {
			// /tmp is full: nothing was launched, and there is no progress file to say so
			if (r && r.code == 'no_memory') return ui.addNotification(null, E('p', _('The router ran out of memory. Reboot the router and try again.')), 'error');
			this.before = before;
			this.startedAt = Date.now();
			this.update();
		}, this)).catch(function(e) { ui.addNotification(null, E('p', {}, [ e.message ]), 'error'); });
	},

	// the outcome was seen: the main page no longer sends here
	handleDone: function(ev) {
		return callUpgrade('dismiss').then(L.bind(this.toMain, this))
			.catch(function(e) { ui.addNotification(null, E('p', {}, [ e.message ]), 'error'); });
	},

	// Why an upgrade failed, in the user's words: [ what happened, what to do ]; args fill in the
	// numbers and names
	upgradeReason: function(run) {
		var a = Array.isArray(run.args) ? run.args : [];
		switch (run.code) {
		case 'busy': return [ _('Another action is running: a subscription update or a country switch.'), _('Try again in a minute.') ];
		case 'no_release': return [ _('Couldn’t get the new version from GitHub.'), _('Try again later.') ];
		case 'no_answer': return [ _('GitHub did not answer.'), _('Check the router\'s internet connection and try again.') ];
		case 'no_rollback': return [ _('The update was cancelled: after a failure there would be no way back to the current version.'), _('It is no longer on GitHub. Update gatygo with install.sh.') ];
		case 'openwrt': return [ _('gatygo needs OpenWrt 25.12, the router runs %s.').format(a[0] || '') ];
		case 'conflict': return [ _('%s is installed: it owns the same proxy rules.').format(a[0] || ''), _('Remove it first.') ];
		case 'no_core': return [ _('The new version has no xray core for this router\'s processor.') ];
		case 'no_space': return [ _('Not enough space on the router: %d MB needed, %d MB free.').format(+a[0] || 0, +a[1] || 0) ];
		case 'no_memory': return [ _('Not enough memory: %d MB needed, %d MB free.').format(+a[0] || 0, +a[1] || 0) ];
		case 'download_failed': return [ _('The packages could not be downloaded.') ];
		case 'checksum': return [ _('A downloaded file is damaged: its checksum does not match.') ];
		case 'deps': return [ a[0] ? _('Couldn’t find these OpenWrt packages: %s.').format(a[0]) : _('Couldn’t find the OpenWrt packages the new version needs.'), _('Check the router\'s internet connection and try again.') ];
		case 'install_failed': return [ _('The packages did not install.') ];
		case 'core_failed': return [ _('The xray core did not install.'), (a[0] == 'no_memory') ? _('The router ran out of memory. Reboot the router and try again.') : '' ];
		case 'config_failed': return [ _('The new version could not set up the VPN from your subscription.'), _('Update the subscription and try again.') ];
		case 'not_started': return [ _('The new version did not start.') ];
		case 'rollback_failed': return [ _('The previous version could not be put back.'), _('Reinstall gatygo with install.sh.') ];
		case 'interrupted': return [ _('The update stopped halfway.'), _('If the VPN does not work, reinstall gatygo with install.sh.') ];
		}
		return [];
	},

	// the five steps of an upgrade and their names on the page
	upgradeSteps: function() {
		return [ [ 'check', _('Checking the router') ], [ 'download', _('Downloading') ], [ 'install', _('Installing') ],
			[ 'core', _('xray core') ], [ 'restart', _('Restarting the VPN and checking') ] ];
	},

	// the five steps, each with its mark
	renderSteps: function(run) {
		var steps = run.steps || {};
		return E('ul', { 'class': 'gg-steps', 'aria-live': 'polite' }, this.upgradeSteps().map(function(s) {
			var v = steps[s[0]];
			if ([ 'todo', 'now', 'ok', 'skip', 'warn', 'fail' ].indexOf(v) < 0) v = 'todo';
			var note = (v == 'skip') ? _('unchanged') : (v == 'warn') ? _('the previous one stayed') : '';
			return E('li', { 'class': 'gg-step ' + v }, [
				E('span', { 'class': 'gg-step-ic', 'aria-hidden': 'true' }, (v == 'ok') ? '✓' : (v == 'warn' || v == 'fail') ? '!' : ''),
				E('span', {}, [ s[1], note ? E('span', { 'class': 'gg-step-note' }, ': ' + note) : '' ]) ]);
		}));
	},

	renderPanel: function(state) {
		var up = this.status.upgrade || {}, run = (this.before != null) ? { from: this.status.version, to: up.latest, steps: { check: 'now' } } : this.run();
		var ro = L.hasViewPermission() ? null : '';
		var button = L.bind(function(cls, label, handler) {
			return E('button', { 'class': 'cbi-button ' + cls, 'type': 'button', 'disabled': ro, 'click': ui.createHandlerFn(this, handler) }, label);
		}, this);
		var versions = function(from, to) {
			return E('p', { 'class': 'gg-up-ver' }, [ E('span', {}, [ from || '' ]), to ? E('span', { 'aria-hidden': 'true' }, '→') : '', to ? E('b', {}, [ to ]) : '' ]);
		};
		// a bold title and the lines under it, those there are
		var notice = function(bad, title, lines) {
			return E('div', { 'class': 'gg-alert' + (bad ? ' bad' : ''), 'role': bad ? 'alert' : 'status' }, E('div', { 'class': 'gg-alert-body' }, [
				title ? E('p', { 'class': 'gg-alert-title' }, [ title ]) : '' ].concat(lines.filter(Boolean).map(function(line) {
					return E('p', { 'class': 'gg-alert-text' }, [ line ]);
				}))));
		};
		var main = L.url('admin/services/gatygo'), title, body;

		if (state == 'ask') {
			title = _('Update gatygo?');
			body = [
				versions(this.status.version, up.latest),
				E('p', { 'class': 'gg-up-text' }, _('The internet through the VPN drops for a few seconds. The subscription, country, settings and My rules stay.')),
				E('div', { 'class': 'gg-up-actions' }, [
					E('a', { 'class': 'cbi-button cbi-button-neutral', 'href': main }, _('Cancel')),
					button('cbi-button-action important', _('Update'), 'handleStart') ])
			];
		}
		else if (state == 'running') {
			title = _('Updating gatygo');
			body = [ versions(run.from, run.to), this.renderSteps(run),
				E('p', { 'class': 'gg-up-text' }, _('You can close this page: the router finishes by itself.')) ];
		}
		else if (state == 'ok') {
			title = _('Updated to %s').format(run.to);
			body = [ this.renderSteps(run),
				(run.steps && run.steps.core == 'warn') ? notice(false, (run.core_why == 'download') ? _('The new core was not downloaded.') : _('The new core was not installed.'), [
					(run.core_why == 'no_memory') ? _('The router ran out of memory. Reboot the router and try again.') : '', this.status.running
					? _('gatygo will try again at a subscription update, the VPN is running.') : _('gatygo will try again at a subscription update.') ]) : '',
				E('div', { 'class': 'gg-up-actions' }, button('cbi-button-action important', _('To the main page'), 'handleDone')) ];
		}
		else {
			// why, what to do, then the version left on the router: not after these two codes, it may be
			// either
			var why = this.upgradeReason(run), left = (run.code != 'rollback_failed' && run.code != 'interrupted') ? _('The router still has version %s.').format(run.from) : '';
			title = _('Update failed');
			body = [ this.renderSteps(run),
				(why[0] || left) ? notice(true, why[0], [ why[1], left ]) : '',
				E('div', { 'class': 'gg-up-actions' }, [ button('cbi-button-neutral', _('To the main page'), 'handleDone'),
					// these stay as they are until another release
					([ 'openwrt', 'no_rollback', 'no_core' ].indexOf(run.code) < 0) ? button('cbi-button-action important', _('Try again'), 'handleStart') : '' ]) ];
		}
		return E('section', { 'class': 'gg-card gg-up' }, [
			E('div', { 'class': 'gg-up-top' }, [ E('b', {}, [ mark(), 'gatygo' ]), (state == 'ask') ? E('a', { 'href': main }, [ '← ', _('to the main page') ]) : '' ]),
			E('div', { 'class': 'gg-up-body' }, [ E('h3', { 'class': 'gg-up-title' }, [ title ]) ].concat(body))
		]);
	},

	render: function(st) {
		this.status = st || {};
		this.panel = E('div', {});
		this.update();
		return E('div', { 'class': 'gg' }, [ E('style', {}, CSS), E('h2', { 'class': 'gg-sr' }, 'gatygo'), this.panel ]);
	}
});
