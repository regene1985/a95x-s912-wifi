'use strict';
'require view';
'require fs';
'require ui';
'require poll';

var SCRIPT = '/usr/sbin/a95xwifi';

function call(arg) {
	return fs.exec(SCRIPT, [ arg ]).then(function(res) {
		return (res.stdout || '') + (res.stderr || '');
	}).catch(function(err) {
		return '调用 ' + arg + ' 失败: ' + (err && err.message ? err.message : err);
	});
}

return view.extend({
	load: function() {
		return call('status');
	},

	render: function(text) {
		var out = E('pre', {
			'id': 'a95xwifi-out',
			'style': 'white-space:pre-wrap;font-size:12px;line-height:1.55;max-height:66vh;overflow:auto;background:#fff;padding:12px;border:1px solid #ddd;border-radius:4px;margin:0'
		}, [ text ]);

		var refresh = function() {
			return call('status').then(function(t) {
				var el = document.getElementById('a95xwifi-out');
				if (el)
					el.textContent = t;
			});
		};

		poll.add(refresh, 15);

		var act = function(arg) {
			var progress;

			return ui.showModalProgress(_('执行中…'), _('正在执行 %s，请稍候').format(arg)).then(function(p) {
				progress = p;

				return call(arg);
			}).then(function(t) {
				var el = document.getElementById('a95xwifi-out');
				if (el)
					el.textContent = t;

				return refresh();
			}).finally(function() {
				if (progress && typeof progress.remove === 'function')
					progress.remove();
			});
		};

		var btn = function(label, arg, cls) {
			return E('button', {
				'class': 'btn cbi-button ' + (cls || 'cbi-button-action'),
				'click': function(ev) {
					ev.preventDefault();
					return act(arg);
				}
			}, [ label ]);
		};

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ _('板载 Wi-Fi · QCA9377 (SDIO)') ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				_('本面板读取 SDIO 设备、ath10k 驱动、固件与客户端状态，并一键应用防掉线参数。'),
				E('br'),
				_('掉线优化包含：关闭低 ACK 踢客户端、关闭 U-APSD/WMM 省电、关闭网卡省电、固定信道 + HT20、拉长空闲超时。'),
				E('br'),
				_('SDIO 总线频率在设备树中设定（默认 25 MHz），需改频率请重跑构建流水线。')
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'cbi-section-actions' }, [
					btn(_('应用防掉线参数'), 'apply', 'cbi-button-apply'),
					' ',
					btn(_('重启无线'), 'restart', 'cbi-button-reload'),
					' ',
					btn(_('恢复默认'), 'revert', 'cbi-button-reset')
				]),
				E('div', { 'style': 'margin-top:12px' }, [ out ])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
