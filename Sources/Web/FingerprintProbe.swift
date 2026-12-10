import Foundation

/// 在当前页面里读取关键指纹项，返回 [[名称, 值]] 的 JSON 字符串
enum FingerprintProbe {
    static func script() -> String {
        return """
        (function () {
          var out = [];
          function add(name, value) {
            try { out.push([String(name), String(value)]); } catch (e) {}
          }
          function hashString(s) {
            var h = 0x811c9dc5;
            for (var i = 0; i < s.length; i++) {
              h ^= s.charCodeAt(i);
              h = (h * 0x01000193) >>> 0;
            }
            return ('00000000' + h.toString(16)).slice(-8);
          }
          function hashBytes(bytes) {
            var h = 0x811c9dc5;
            for (var i = 0; i < bytes.length; i++) {
              h ^= bytes[i];
              h = (h * 0x01000193) >>> 0;
            }
            return ('00000000' + h.toString(16)).slice(-8);
          }

          try { add('User-Agent', navigator.userAgent); } catch (e) {}
          try { add('平台 / 厂商', (navigator.platform || '-') + ' / ' + (navigator.vendor || '-')); } catch (e) {}
          try { add('语言', JSON.stringify(navigator.languages || [navigator.language])); } catch (e) {}
          try {
            var tz = new Intl.DateTimeFormat().resolvedOptions().timeZone;
            add('时区', tz + ' (UTC' + (new Date().getTimezoneOffset() > 0 ? '-' : '+') +
              Math.abs(new Date().getTimezoneOffset() / 60) + ')');
          } catch (e) {}
          try { add('屏幕', screen.width + '×' + screen.height + ' @' + (window.devicePixelRatio || 1) + 'x · ' + screen.colorDepth + 'bit'); } catch (e) {}
          try { add('CPU / 内存', (navigator.hardwareConcurrency || '-') + ' 核 / ' + (navigator.deviceMemory || '-') + ' GB'); } catch (e) {}
          try { add('触屏点 / webdriver', (navigator.maxTouchPoints || 0) + ' / ' + (navigator.webdriver === true)); } catch (e) {}
          try { add('DNT', String(navigator.doNotTrack)); } catch (e) {}
          try {
            var ua = navigator.userAgentData;
            add('UA-CH', ua ? (ua.brands || []).map(function (b) { return b.brand + ' ' + b.version; }).join(', ') : '不支持');
          } catch (e) {}
          try { add('WebRTC', (typeof RTCPeerConnection === 'function') ? '可用' : '已禁用'); } catch (e) {}

          try {
            var c = document.createElement('canvas');
            c.width = 220; c.height = 40;
            var ctx = c.getContext('2d');
            if (ctx) {
              ctx.textBaseline = 'top';
              ctx.font = '14px Arial';
              var g = ctx.createLinearGradient(0, 0, 220, 40);
              g.addColorStop(0, '#f60'); g.addColorStop(1, '#069');
              ctx.fillStyle = g; ctx.fillRect(0, 0, 220, 40);
              ctx.fillStyle = '#fff'; ctx.fillText('RoyL 指纹 #1', 6, 12);
              add('Canvas 哈希', hashString(c.toDataURL()));
            }
          } catch (e) {}

          try {
            var g2 = document.createElement('canvas');
            g2.width = 64; g2.height = 64;
            var gl = g2.getContext('webgl') || g2.getContext('experimental-webgl');
            if (gl) {
              var dbg = gl.getExtension('WEBGL_debug_renderer_info');
              var vendor = dbg ? gl.getParameter(dbg.UNMASKED_VENDOR_WEBGL) : gl.getParameter(gl.VENDOR);
              var renderer = dbg ? gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
              add('WebGL 厂商', vendor);
              add('WebGL 渲染器', renderer);
              gl.clearColor(0.2, 0.4, 0.6, 1.0);
              gl.clear(gl.COLOR_BUFFER_BIT);
              var pixels = new Uint8Array(64 * 64 * 4);
              gl.readPixels(0, 0, 64, 64, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
              add('WebGL 哈希', hashBytes(pixels));
            } else {
              add('WebGL', '不可用');
            }
          } catch (e) {}

          try {
            var n = document.createElement('canvas').getContext('2d');
            add('字体测量', n ? String((function () {
              n.font = '72px sans-serif';
              return n.measureText('mmmmmmmmmmlli').width;
            })()) : '-');
          } catch (e) {}
          try { add('注入状态', window.__ROYL_FP_APPLIED__ ? '已生效 (#' + (window.__ROYL_FP_ID__ || '') + ')' : '未生效'); } catch (e) {}

          return JSON.stringify(out);
        })();
        """
    }
}
