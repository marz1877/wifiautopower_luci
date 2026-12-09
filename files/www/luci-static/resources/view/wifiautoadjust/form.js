'use strict';
'require view';
'require form';
'require fs';

const POWER_UNIT = _('Value in 0.01 dBm units (mBm): 1000 = 10 dBm.');
const WIFI_PROG = '/usr/bin/WifiPowerAutoAdjust.sh';

const SIGNAL_DEPENDS = [['signal_quality_check', '1']];
const LINK_DEPENDS = [['signal_quality_check', '1'], ['link_quality_check', '1']];
const WEAK_DEPENDS = [['signal_quality_check', '1'], ['weak_client_activity_check', '1']];

function addDepends(o, deps) {
	for (const d of deps)
		o.depends(d[0], d[1]);
}

function addHeading(s, tab, key, title, dotted, depends) {
	const o = s.taboption(tab, form.DummyValue, key, title);
	o.rawhtml = true;
	o.default = dotted
		? '<hr style="border:0;border-top:1px dotted #ccc;margin:8px 0 4px;" />'
		: '<hr style="border:0;border-top:1px solid #ddd;margin:12px 0 6px;" />';
	if (depends)
		addDepends(o, depends);
	return o;
}

function validateTime(section_id, value) {
	if (!value || !/^([01][0-9]|2[0-3]):[0-5][0-9]$/.test(value))
		return _('Expected HH:MM (24-hour)');

	return true;
}

return view.extend({
	render: function() {
		let m, s, o;

		m = new form.Map('wifiautoadjust', _('WiFi Power Auto-Adjust'),
			_('Automatically adjust WiFi transmit power based on connected stations, bandwidth usage, and signal quality.'));

		s = m.section(form.NamedSection, '@settings[0]', 'settings', _('General Settings'));
		s.tabs = ['general', 'night_mode'];

		// General Tab
		s.tab('general', _('General Settings'));

		// Enable/Disable
		o = s.taboption('general', form.Flag, 'enabled', _('Enable WiFi Power Auto-Adjust'));
		o.default = '1';
		o.rmempty = false;
		o.description = _('Enable or disable the WiFi power auto-adjust service. When disabled, the service will not adjust WiFi power levels.');

		// Boot power
		o = s.taboption('general', form.Flag, 'boot_max_power', _('Set Max Power on Boot'));
		o.default = '1';
		o.rmempty = false;
		o.description = _('Set WiFi to the configured Max Power at startup before automatic adjustments begin.');

		// Cron Interval
		o = s.taboption('general', form.Value, 'cron_interval', _('Check Interval (minutes)'));
		o.datatype = 'uinteger';
		o.default = '5';
		o.rmempty = false;
		o.description = _('How often to check and adjust WiFi power (in minutes). Default: 5 minutes.');

		// Power Settings
		addHeading(s, 'general', '_power_heading', _('Power'), false);

		addHeading(s, 'general', '_phy0_heading', _('2.4 GHz'), true);

		o = s.taboption('general', form.Value, 'min_power_phy0', _('Min'));
		o.datatype = 'uinteger';
		o.default = '1000';
		o.rmempty = false;
		o.description = POWER_UNIT;

		o = s.taboption('general', form.Value, 'med_power_phy0', _('Mid'));
		o.datatype = 'uinteger';
		o.default = '1200';
		o.rmempty = false;
		o.description = POWER_UNIT;

		o = s.taboption('general', form.Value, 'max_power_phy0', _('Max'));
		o.datatype = 'uinteger';
		o.default = '2000';
		o.rmempty = false;
		o.description = POWER_UNIT;

		addHeading(s, 'general', '_phy1_heading', _('5 GHz'), true);

		o = s.taboption('general', form.Value, 'min_power_phy1', _('Min'));
		o.datatype = 'uinteger';
		o.default = '1000';
		o.rmempty = false;
		o.description = POWER_UNIT;

		o = s.taboption('general', form.Value, 'med_power_phy1', _('Mid'));
		o.datatype = 'uinteger';
		o.default = '1200';
		o.rmempty = false;
		o.description = POWER_UNIT;

		o = s.taboption('general', form.Value, 'max_power_phy1', _('Max'));
		o.datatype = 'uinteger';
		o.default = '2100';
		o.rmempty = false;
		o.description = POWER_UNIT;

		// Timing
		o = s.taboption('general', form.Value, 'delay', _('Delay (seconds)'));
		o.datatype = 'uinteger';
		o.default = '0';
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'semaphore_delay', _('Semaphore Delay (seconds)'));
		o.datatype = 'uinteger';
		o.default = '300';
		o.rmempty = false;

		// Filtering
		o = s.taboption('general', form.Value, 'ssids_to_ignore', _('SSIDs to Ignore'));
		o.placeholder = 'WifiGuest WifiGuest5';

		o = s.taboption('general', form.Value, 'ipset_mac_ignore', _('IPSet for MAC Ignore'));
		o.placeholder = 'mac_ignore_list';

		// Bandwidth
		o = s.taboption('general', form.Value, 'bandwidth_threshold_kbps', _('Low Bandwidth Threshold (Idle) (KB/s)'));
		o.datatype = 'uinteger';
		o.default = '100';
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'med_bandwidth_threshold_kbps', _('Mid Bandwidth Threshold (Using) (KB/s)'));
		o.datatype = 'uinteger';
		o.default = '1000';
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'bandwidth_check_interval', _('Bandwidth Check Interval (seconds)'));
		o.datatype = 'uinteger';
		o.default = '5';
		o.rmempty = false;

		// Signal Quality
		o = s.taboption('general', form.Flag, 'signal_quality_check', _('Enable Signal Quality Check'));
		o.default = '0';
		o.description = _('Distance fix: raise TX power when an associated client has a weak signal.');

		o = s.taboption('general', form.Value, 'rssi_threshold', _('RSSI Threshold (dBm)'));
		o.datatype = 'integer';
		o.default = '-70';
		addDepends(o, SIGNAL_DEPENDS);
		o.description = _('A client weaker than this (e.g. -70 dBm) is a candidate for a power boost.');

		o = s.taboption('general', form.Value, 'rssi_boost_power', _('RSSI Boost Power'));
		o.datatype = 'uinteger';
		o.default = '1800';
		addDepends(o, SIGNAL_DEPENDS);
		o.description = _('TX power used when the weak-client boost applies (1800 = 18 dBm).') + ' ' + POWER_UNIT;

		// Weak-client activity gate
		o = s.taboption('general', form.Flag, 'weak_client_activity_check', _('Require Weak Client To Be Active'));
		o.default = '0';
		addDepends(o, SIGNAL_DEPENDS);
		o.description = _('Ignore a weak client that has not sent data recently, so a dormant distant device does not hold the radio at boost power.');

		o = s.taboption('general', form.Value, 'weak_client_max_inactive_ms', _('Max Inactive Time For A Weak Client (ms)'));
		o.datatype = 'uinteger';
		o.default = '60000';
		addDepends(o, WEAK_DEPENDS);
		o.description = _('A weak client quieter than this is treated as idle (default: 60000 ms).');

		// Link quality indicators
		o = s.taboption('general', form.Flag, 'link_quality_check', _('Use SNR And Retry Rate'));
		o.default = '0';
		addDepends(o, SIGNAL_DEPENDS);
		o.description = _('Treat low SNR or high retry / transmission-failure rates as reasons to boost, not just raw signal strength.');

		o = s.taboption('general', form.Value, 'snr_threshold', _('SNR Threshold (dB)'));
		o.datatype = 'integer';
		o.default = '15';
		addDepends(o, LINK_DEPENDS);

		o = s.taboption('general', form.Value, 'retry_rate_threshold', _('Retry Rate Threshold (%)'));
		o.datatype = 'uinteger';
		o.default = '30';
		addDepends(o, LINK_DEPENDS);

		o = s.taboption('general', form.Value, 'tx_fail_rate_threshold', _('TX Failure Rate Threshold (%)'));
		o.datatype = 'uinteger';
		o.default = '10';
		addDepends(o, LINK_DEPENDS);

		// Score-based decision
		o = s.taboption('general', form.Flag, 'score_based_check', _('Use Score-Based Power Decision'));
		o.default = '0';
		o.description = _('Replace the single weak-signal trigger with a weighted per-station score. Works on its own.');

		o = s.taboption('general', form.Value, 'boost_score_threshold', _('Boost Score Threshold'));
		o.datatype = 'uinteger';
		o.default = '6';
		o.depends('score_based_check', '1');
		o.description = _('Boost when the highest station score reaches this value (default: 6).');

		// Performance
		o = s.taboption('general', form.Flag, 'cache_iwinfo_enabled', _('Enable IWINFO Cache'));
		o.default = '1';
		o.description = _('Cache iwinfo results to reduce system calls and improve performance.');

		// Cache Management
		o = s.taboption('general', form.Button, '_clear_cache', _('Cache Management'));
		o.inputtitle = _('Clear legacy cache');
		o.inputstyle = 'remove';
		o.onclick = function() {
			return fs.exec(WIFI_PROG, ['clear-cache']);
		};

		o = s.taboption('general', form.DummyValue, '_cache_info_text', _('Clear Cache Manually'));
		o.rawhtml = true;
		o.default = '<div class="cbi-section-desc">' +
			_('Remove the legacy IWINFO cache file from older versions:') +
			'</div>' +
			'<pre style="background: #f0f0f0; padding: 10px; border-radius: 4px; margin-top: 10px;">' +
			'rm -f /tmp/wifiautoadjust_iwinfo.cache' +
			'</pre>';

		o = s.taboption('general', form.DummyValue, '_cache_info', _('Hardware Detection'));
		o.rawhtml = true;
		o.default = '<div class="cbi-section-desc">' +
			_('Refresh hardware detection (run in SSH):') +
			'</div>' +
			'<pre style="background: #f0f0f0; padding: 10px; border-radius: 4px; margin-top: 10px;">' +
			WIFI_PROG + ' refresh_hardware' +
			'</pre>';

		// Idle Timeout (moved into the General tab)
		addHeading(s, 'general', '_idle_heading', _('Idle Timeout'), false);

		o = s.taboption('general', form.Flag, 'idle_timeout_enabled', _('Enable Idle Timeout'));
		o.default = '0';

		o = s.taboption('general', form.Value, 'idle_timeout_minutes', _('Idle Timeout (minutes)'));
		o.datatype = 'uinteger';
		o.default = '60';
		o.depends('idle_timeout_enabled', '1');
		o.description = _('Automatically reduce WiFi power to 10dBm when no devices are connected for the specified time period.');

		o = s.taboption('general', form.Value, 'idle_power_phy0', _('2.4 GHz'));
		o.datatype = 'uinteger';
		o.default = '1000';
		o.depends('idle_timeout_enabled', '1');
		o.description = POWER_UNIT;

		o = s.taboption('general', form.Value, 'idle_power_phy1', _('5 GHz'));
		o.datatype = 'uinteger';
		o.default = '1000';
		o.depends('idle_timeout_enabled', '1');
		o.description = POWER_UNIT;

		// Logging (at end of the General tab)
		addHeading(s, 'general', '_logging_heading', _('Logging'), false);

		o = s.taboption('general', form.Value, 'tag', _('Log Tag'));
		o.default = 'WIFIPOWER';
		o.rmempty = false;

		o = s.taboption('general', form.ListValue, 'prio', _('Log Priority'));
		o.value('daemon.debug', _('Debug'));
		o.value('daemon.info', _('Info'));
		o.value('daemon.notice', _('Notice'));
		o.value('daemon.warning', _('Warning'));
		o.default = 'daemon.info';
		o.rmempty = false;

		// Night Mode Tab
		s.tab('night_mode', _('Night Mode'));

		o = s.taboption('night_mode', form.Flag, 'night_mode_enabled', _('Enable Night Mode'));
		o.default = '0';
		o.description = _('Turn off the selected radio during the nightly window. The clock is checked on every run, including at boot.');

		o = s.taboption('night_mode', form.Value, 'night_off_time', _('Turn Off At'));
		o.default = '23:00';
		o.rmempty = false;
		o.validate = validateTime;
		o.depends('night_mode_enabled', '1');

		o = s.taboption('night_mode', form.Value, 'night_on_time', _('Turn On At'));
		o.default = '07:00';
		o.rmempty = false;
		o.validate = validateTime;
		o.depends('night_mode_enabled', '1');

		o = s.taboption('night_mode', form.ListValue, 'night_radio', _('Radio'));
		o.value('radio0', _('2.4GHz (radio0)'));
		o.value('radio1', _('5GHz (radio1)'));
		o.value('both', _('Both radios'));
		o.default = 'radio1';
		o.rmempty = false;
		o.depends('night_mode_enabled', '1');

		o = s.taboption('night_mode', form.Value, 'night_radio0_phy', _('radio0 PHY'));
		o.default = 'phy0';
		o.rmempty = false;
		o.description = _('PHY used by radio0 for night mode (e.g. phy0).');
		o.depends('night_mode_enabled', '1');

		o = s.taboption('night_mode', form.Value, 'night_radio1_phy', _('radio1 PHY'));
		o.default = 'phy1';
		o.rmempty = false;
		o.description = _('PHY used by radio1 for night mode (e.g. phy1).');
		o.depends('night_mode_enabled', '1');

		return m.render();
	},

	handleSaveApply: function(ev, mode) {
		if (mode == 0)
			return this.super('handleSaveApply', [ev, mode]);

		return this.super('handleSaveApply', [ev, mode]).then(function() {
			return fs.exec('/etc/init.d/wifiautoadjust', [ 'reload' ]);
		});
	},
});
