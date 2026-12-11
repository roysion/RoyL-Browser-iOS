/*
 * RoyL-Browser-iOS 指纹注入引擎
 * 在 documentStart 阶段注入页面主世界，改写 JS 层可见的指纹项。
 *
 * 设计约束：
 *  1. 所有噪声都由「环境种子 + 元素坐标」确定，同一环境多次刷新结果稳定；
 *  2. 任何一项改写失败都不影响页面脚本（全部 try/catch，失败回退原生实现）；
 *  3. 只改 JS 可见值；UA 请求头由 WKWebView.customUserAgent 负责。
 */
(function () {
  'use strict';

  var CFG = window.__ROYL_FP__;
  if (!CFG || typeof CFG !== 'object') return;
  if (window.__ROYL_FP_APPLIED__ === true) return;

  var RealDate = Date;
  var RealDTF = Intl.DateTimeFormat;
  var RealDefineProperty = Object.defineProperty;
  var RealGetOwnPropertyDescriptor = Object.getOwnPropertyDescriptor;
  var dateProto = RealDate.prototype;
  var origDateToString = dateProto.toString;
  var origDateToTimeString = dateProto.toTimeString;

  // ---------------- 工具 ----------------

  function safe(fn, fallbackFn) {
    try {
      return fn();
    } catch (e) {
      return typeof fallbackFn === 'function' ? fallbackFn() : undefined;
    }
  }

  function def(obj, prop, getter) {
    try {
      RealDefineProperty(obj, prop, { configurable: true, enumerable: true, get: getter, set: function () {} });
    } catch (e) {}
  }

  function defValue(obj, prop, value) {
    def(obj, prop, function () {
      return value;
    });
  }

  // 包装原型方法：异常时自动回退原生实现
  function patchMethod(obj, prop, fn) {
    try {
      var orig = obj[prop];
      if (typeof orig !== 'function') return;
      var wrapped = function () {
        var self = this;
        var args = arguments;
        try {
          return fn.call(self, orig, args);
        } catch (e) {
          return orig.apply(self, args);
        }
      };
      RealDefineProperty(obj, prop, { configurable: true, writable: true, enumerable: false, value: wrapped });
    } catch (e) {}
  }

  function protoOf(obj) {
    return safe(function () {
      return Object.getPrototypeOf(obj);
    }, obj);
  }

  function fnv(str) {
    var h = 0x811c9dc5;
    for (var i = 0; i < str.length; i++) {
      h ^= str.charCodeAt(i);
      h = (h * 0x01000193) >>> 0;
    }
    return h >>> 0;
  }

  var SEED = fnv(String(CFG.seed || 'royl-browser'));

  function prng(i) {
    var x = (SEED ^ Math.imul(i | 0, 0x9e3779b1)) >>> 0;
    x ^= x << 13; x >>>= 0;
    x ^= x >>> 17;
    x ^= x << 5; x >>>= 0;
    return x / 4294967296;
  }

  function noiseSigned(i, amp) {
    return (prng(i) * 2 - 1) * amp;
  }

  function clamp255(v) {
    return v < 0 ? 0 : (v > 255 ? 255 : v);
  }

  // ---------------- 1. navigator ----------------

  safe(function () {
    var p = protoOf(navigator);

    if (CFG.ua) {
      defValue(p, 'userAgent', String(CFG.ua));
      defValue(p, 'appVersion', String(CFG.ua).replace(/^Mozilla\//, ''));
    }
    if (CFG.platform) defValue(p, 'platform', String(CFG.platform));
    if (CFG.vendor) defValue(p, 'vendor', String(CFG.vendor));
    defValue(p, 'vendorSub', '');
    defValue(p, 'productSub', '20030107');
    defValue(p, 'product', 'Gecko');

    if (CFG.language) defValue(p, 'language', String(CFG.language));
    if (CFG.languages && CFG.languages.length) {
      var langs = [];
      for (var i = 0; i < CFG.languages.length; i++) langs.push(String(CFG.languages[i]));
      defValue(p, 'languages', Object.freeze(langs));
    }

    if (CFG.hardwareConcurrency) defValue(p, 'hardwareConcurrency', CFG.hardwareConcurrency | 0);
    if (CFG.deviceMemory) defValue(p, 'deviceMemory', Number(CFG.deviceMemory));
    defValue(p, 'maxTouchPoints', CFG.maxTouchPoints | 0);
    defValue(p, 'webdriver', false);
    defValue(p, 'doNotTrack', CFG.dnt ? '1' : null);
    defValue(p, 'pdfViewerEnabled', false);
    defValue(p, 'globalPrivacyControl', false);

    // 桌面 Chrome 的 PDF 插件列表
    var names = ['PDF Viewer', 'Chrome PDF Viewer', 'Chromium PDF Viewer', 'Microsoft Edge PDF Viewer', 'WebKit built-in PDF'];
    var plugins = [];
    for (var k = 0; k < names.length; k++) {
      plugins.push({ name: names[k], filename: 'internal-pdf-viewer', description: 'Portable Document Format', length: 2 });
    }
    plugins.item = function (idx) { return this[idx] || null; };
    plugins.namedItem = function (name) {
      for (var j = 0; j < this.length; j++) if (this[j].name === name) return this[j];
      return null;
    };
    defValue(p, 'plugins', plugins);

    var mimes = [
      { type: 'application/pdf', suffixes: 'pdf', description: 'Portable Document Format' },
      { type: 'text/pdf', suffixes: 'pdf', description: 'Portable Document Format' }
    ];
    mimes.item = function (idx) { return this[idx] || null; };
    mimes.namedItem = function (type) {
      for (var j = 0; j < this.length; j++) if (this[j].type === type) return this[j];
      return null;
    };
    defValue(p, 'mimeTypes', mimes);
  }, null);

  // ---------------- 2. userAgentData (UA-CH) ----------------

  safe(function () {
    var major = String(CFG.chromeVersion || '142');
    var platformName = String(CFG.uaPlatform || 'Windows');
    var brands = [
      { brand: 'Chromium', version: major },
      { brand: 'Google Chrome', version: major },
      { brand: 'Not_A Brand', version: '24' }
    ];
    var fullVersion = major + '.0.0.0';
    var fullVersionList = brands.map(function (b) {
      return { brand: b.brand, version: b.version + '.0.0.0' };
    });

    function FakeUAData() {
      this.brands = brands;
      this.mobile = !!CFG.isMobile;
      this.platform = platformName;
    }
    FakeUAData.prototype.getHighEntropyValues = function () {
      return Promise.resolve({
        architecture: 'x86',
        bitness: '64',
        brands: brands,
        fullVersionList: fullVersionList,
        mobile: !!CFG.isMobile,
        model: '',
        platform: platformName,
        platformVersion: CFG.os === 'Windows' ? '15.0.0' : '14.5.0',
        uaFullVersion: fullVersion,
        wow64: false
      });
    };
    FakeUAData.prototype.toJSON = function () {
      return { brands: brands, mobile: !!CFG.isMobile, platform: platformName };
    };

    defValue(window, 'NavigatorUAData', FakeUAData);
    defValue(protoOf(navigator), 'userAgentData', new FakeUAData());
  }, null);

  // ---------------- 3. screen ----------------

  safe(function () {
    if (!CFG.screen) return;
    var s = window.screen;
    defValue(s, 'width', CFG.screen.width | 0);
    defValue(s, 'height', CFG.screen.height | 0);
    defValue(s, 'availWidth', CFG.screen.availWidth | 0);
    defValue(s, 'availHeight', Math.max(0, (CFG.screen.availHeight | 0) - 40));
    defValue(s, 'colorDepth', CFG.screen.colorDepth | 0);
    defValue(s, 'pixelDepth', CFG.screen.colorDepth | 0);

    defValue(window, 'devicePixelRatio', CFG.screen.dpr || 1);
    defValue(window, 'outerWidth', CFG.screen.width | 0);
    defValue(window, 'outerHeight', CFG.screen.height | 0);
    defValue(window, 'screenX', 0);
    defValue(window, 'screenY', 0);

    if (s.orientation) {
      defValue(s.orientation, 'type', 'landscape-primary');
      defValue(s.orientation, 'angle', 0);
    }
  }, null);

  // ---------------- 4. 时区 ----------------

  var TZ = String(CFG.timezone || 'UTC');
  var tzOK = safe(function () {
    new RealDTF('en-US', { timeZone: TZ });
    return true;
  }, false);
  if (!tzOK) TZ = 'UTC';

  function partsOf(date, options) {
    var opts = {};
    if (options) for (var key in options) opts[key] = options[key];
    opts.timeZone = TZ;
    var list = new RealDTF('en-GB', opts).formatToParts(date);
    var out = {};
    for (var i = 0; i < list.length; i++) out[list[i].type] = list[i].value;
    return out;
  }

  function tzOffsetMinutes(date) {
    return safe(function () {
      var p = partsOf(date, {
        hour12: false,
        hourCycle: 'h23',
        year: 'numeric', month: '2-digit', day: '2-digit',
        hour: '2-digit', minute: '2-digit', second: '2-digit'
      });
      var utc = RealDate.UTC(+p.year, +p.month - 1, +p.day, (+p.hour) % 24, +p.minute, +p.second);
      var t = date.getTime();
      if (!isFinite(t)) return 0;
      return Math.round((utc - (t - (t % 1000))) / 60000);
    }, function () {
      return 0;
    });
  }

  var tzNameCache = null;
  function tzLongName() {
    if (tzNameCache) return tzNameCache;
    tzNameCache = safe(function () {
      var list = new RealDTF('en-US', { timeZone: TZ, timeZoneName: 'long' }).formatToParts(new RealDate());
      for (var i = 0; i < list.length; i++) {
        if (list[i].type === 'timeZoneName') return list[i].value;
      }
      return 'Local Time';
    }, function () {
      return 'Local Time';
    });
    return tzNameCache;
  }

  function offsetText(date) {
    var off = tzOffsetMinutes(date);
    var sign = off < 0 ? '-' : '+';
    var abs = Math.abs(off);
    var hh = String(Math.floor(abs / 60));
    var mm = String(abs % 60);
    if (hh.length < 2) hh = '0' + hh;
    if (mm.length < 2) mm = '0' + mm;
    return 'GMT' + sign + hh + mm;
  }

  safe(function () {
    // 注意：必须用「方法替换」，不能用 defValue/def（那会定义成取值器，
    // 页面里 d.getTimezoneOffset() 会报 "is not a function"）
    patchMethod(dateProto, 'getTimezoneOffset', function (orig, args) {
      void orig;
      void args;
      return -tzOffsetMinutes(this);
    });

    patchMethod(dateProto, 'toString', function (orig, args) {
      void args;
      var p = partsOf(this, {
        weekday: 'short', month: 'short', day: '2-digit', year: 'numeric',
        hour12: false, hourCycle: 'h23', hour: '2-digit', minute: '2-digit', second: '2-digit'
      });
      if (!p || p.hour === undefined) return origDateToString.call(this);
      return p.weekday + ' ' + p.month + ' ' + p.day + ' ' + p.year + ' ' +
        p.hour + ':' + p.minute + ':' + p.second + ' ' +
        offsetText(this) + ' (' + tzLongName() + ')';
    });

    patchMethod(dateProto, 'toTimeString', function (orig, args) {
      void args;
      var p = partsOf(this, { hour12: false, hourCycle: 'h23', hour: '2-digit', minute: '2-digit', second: '2-digit' });
      if (!p || p.hour === undefined) return origDateToTimeString.call(this);
      return p.hour + ':' + p.minute + ':' + p.second + ' ' + offsetText(this) + ' (' + tzLongName() + ')';
    });

    var localeMethods = ['toLocaleString', 'toLocaleDateString', 'toLocaleTimeString'];
    for (var i = 0; i < localeMethods.length; i++) {
      (function (name) {
        patchMethod(dateProto, name, function (orig, args) {
          var locales = args[0];
          var options = args[1];
          var opts = {};
          if (options && typeof options === 'object') {
            for (var key in options) opts[key] = options[key];
          }
          if (!opts.timeZone) opts.timeZone = TZ;
          var useLocales = locales === undefined ? (CFG.language || undefined) : locales;
          return orig.call(this, useLocales, opts);
        });
      })(localeMethods[i]);
    }

    // Intl.DateTimeFormat：未指定时区时使用目标时区
    if (typeof Proxy === 'function') {
      var handler = {
        construct: function (target, args) {
          var locales = args[0];
          var options = args[1];
          var opts = {};
          if (options && typeof options === 'object') {
            for (var key in options) opts[key] = options[key];
          }
          if (!opts.timeZone) opts.timeZone = TZ;
          return new target(locales === undefined ? (CFG.language || undefined) : locales, opts);
        },
        apply: function (target, thisArg, args) {
          return handler.construct(target, args);
        }
      };
      var DTFProxy = new Proxy(RealDTF, handler);
      safe(function () {
        RealDefineProperty(Intl, 'DateTimeFormat', {
          configurable: true, writable: true, enumerable: false, value: DTFProxy
        });
      }, null);
    }
  }, null);

  // ---------------- 5. Canvas 2D ----------------

  function applyCanvasNoise(data, x0, y0, width) {
    if (!data || !width) return;
    var length = data.length;
    for (var i = 0, idx = 0; i < length; i += 4, idx++) {
      var px = idx % width;
      var py = (idx / width) | 0;
      var cell = (((x0 + px) * 73856093) ^ ((y0 + py) * 19349663)) >>> 0;
      for (var c = 0; c < 3; c++) {
        var d = Math.round(noiseSigned((cell ^ Math.imul(c + 1, 2654435761)) >>> 0, 1.5));
        data[i + c] = clamp255(data[i + c] + d);
      }
    }
  }

  if (CFG.canvasNoise) {
    safe(function () {
      var proto = window.CanvasRenderingContext2D && CanvasRenderingContext2D.prototype;
      if (!proto) return;

      var origGetImageData = proto.getImageData;
      patchMethod(proto, 'getImageData', function (orig, args) {
        var img = origGetImageData.apply(this, args);
        if (img && img.data) {
          applyCanvasNoise(img.data, (args[0] | 0), (args[1] | 0), img.width);
        }
        return img;
      });

      var elProto = window.HTMLCanvasElement && HTMLCanvasElement.prototype;
      if (!elProto) return;

      var origToDataURL = elProto.toDataURL;
      var origToBlob = elProto.toBlob;

      function withNoise(canvas, run) {
        var ctx = null;
        var saved = null;
        var applied = false;
        try {
          var w = canvas.width;
          var h = canvas.height;
          if (w > 0 && h > 0 && w * h <= 4000000) {
            ctx = canvas.getContext('2d');
            if (ctx) {
              saved = origGetImageData.call(ctx, 0, 0, w, h);
              var copy = ctx.createImageData(w, h);
              copy.data.set(saved.data);
              applyCanvasNoise(copy.data, 0, 0, w);
              ctx.putImageData(copy, 0, 0);
              applied = true;
            }
          }
        } catch (e) {
          applied = false;
        }
        try {
          return run();
        } finally {
          if (applied && ctx && saved) {
            try { ctx.putImageData(saved, 0, 0); } catch (e) {}
          }
        }
      }

      patchMethod(elProto, 'toDataURL', function (orig, args) {
        var canvas = this;
        return withNoise(canvas, function () {
          return origToDataURL.apply(canvas, args);
        });
      });

      if (typeof origToBlob === 'function') {
        patchMethod(elProto, 'toBlob', function (orig, args) {
          var canvas = this;
          return withNoise(canvas, function () {
            return origToBlob.apply(canvas, args);
          });
        });
      }
    }, null);
  }

  // ---------------- 6. WebGL ----------------

  safe(function () {
    var protos = [];
    if (window.WebGLRenderingContext) protos.push(WebGLRenderingContext.prototype);
    if (window.WebGL2RenderingContext) protos.push(WebGL2RenderingContext.prototype);

    for (var i = 0; i < protos.length; i++) {
      (function (proto) {
        var origGetParameter = proto.getParameter;
        if (typeof origGetParameter === 'function') {
          patchMethod(proto, 'getParameter', function (orig, args) {
            var param = args[0];
            if (param === 37445 && CFG.webglVendor) return String(CFG.webglVendor);
            if (param === 37446 && CFG.webglRenderer) return String(CFG.webglRenderer);
            return origGetParameter.apply(this, args);
          });
        }

        if (!CFG.webglNoise) return;

        var origReadPixels = proto.readPixels;
        if (typeof origReadPixels === 'function') {
          patchMethod(proto, 'readPixels', function (orig, args) {
            var ret = origReadPixels.apply(this, args);
            try {
              var type = args[5];
              var pixels = args[6];
              if (type === 0x1401 && pixels && pixels.length && typeof pixels[0] === 'number') {
                for (var j = 0; j < pixels.length; j++) {
                  if (j % 4 === 3) continue;
                  var d = Math.round(noiseSigned((j ^ 0x5bf03635) >>> 0, 1));
                  pixels[j] = clamp255(pixels[j] + d);
                }
              }
            } catch (e) {}
            return ret;
          });
        }
      })(protos[i]);
    }
  }, null);

  // ---------------- 7. AudioContext ----------------

  if (CFG.audioNoise) {
    safe(function () {
      if (window.AudioBuffer && AudioBuffer.prototype.getChannelData) {
        var origGetChannelData = AudioBuffer.prototype.getChannelData;
        var noised = typeof WeakSet === 'function' ? new WeakSet() : null;
        patchMethod(AudioBuffer.prototype, 'getChannelData', function (orig, args) {
          var data = origGetChannelData.apply(this, args);
          try {
            if (noised) {
              if (noised.has(data)) return data;
              noised.add(data);
            }
            var channel = args[0] | 0;
            for (var i = 0; i < data.length; i++) {
              data[i] += noiseSigned((i ^ Math.imul(channel + 1, 7919)) >>> 0, 0.00002);
            }
          } catch (e) {}
          return data;
        });
      }

      var analyserProto = window.AnalyserNode && AnalyserNode.prototype;
      if (analyserProto && analyserProto.getFloatFrequencyData) {
        var origFloat = analyserProto.getFloatFrequencyData;
        patchMethod(analyserProto, 'getFloatFrequencyData', function (orig, args) {
          var ret = origFloat.apply(this, args);
          try {
            var arr = args[0];
            if (arr && arr.length) {
              for (var i = 0; i < arr.length; i += 7) {
                arr[i] += noiseSigned((i ^ 0x27d4eb2f) >>> 0, 0.0001);
              }
            }
          } catch (e) {}
          return ret;
        });
      }
    }, null);
  }

  // ---------------- 8. ClientRects ----------------

  if (CFG.clientRectsNoise) {
    safe(function () {
      var elProto = window.Element && Element.prototype;
      if (!elProto || !elProto.getBoundingClientRect) return;
      var origRect = elProto.getBoundingClientRect;
      patchMethod(elProto, 'getBoundingClientRect', function (orig, args) {
        void args;
        var r = origRect.call(this);
        var base = fnv(String(this.tagName || '') + '|' + String(this.className || '') + '|' + String(this.id || ''));
        var jx = noiseSigned(base, 0.02);
        var jy = noiseSigned(base ^ 0x1234567, 0.02);
        var jw = noiseSigned(base ^ 0x89abcdef, 0.02);
        var jh = noiseSigned(base ^ 0x0f0f0f0f, 0.02);
        if (window.DOMRect) {
          return new DOMRect(r.x + jx, r.y + jy, r.width + jw, r.height + jh);
        }
        return r;
      });
    }, null);
  }

  // ---------------- 9. WebRTC ----------------

  safe(function () {
    var Orig = window.RTCPeerConnection || window.webkitRTCPeerConnection;
    if (CFG.webrtc === 'block') {
      defValue(window, 'RTCPeerConnection', undefined);
      defValue(window, 'webkitRTCPeerConnection', undefined);
      return;
    }
    if (!Orig) return;

    var priv = /(^|\s)(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[0-1])\.|127\.|169\.254\.|fe80:|::1|0\.0\.0\.0)/;

    function filterEvent(ev, cb) {
      try {
        if (!ev || !ev.candidate) return cb(ev);
        var text = String(ev.candidate.candidate || '');
        if (priv.test(text)) return;
        return cb(ev);
      } catch (e) {
        return cb(ev);
      }
    }

    function Patched() {
      var args = Array.prototype.slice.call(arguments);
      var pc = new (Function.prototype.bind.apply(Orig, [null].concat(args)))();
      try {
        var origAdd = pc.addEventListener;
        pc.addEventListener = function (type, listener, opts) {
          if (String(type) === 'icecandidate' && typeof listener === 'function') {
            return origAdd.call(pc, type, function (ev) { return filterEvent(ev, listener); }, opts);
          }
          return origAdd.apply(pc, arguments);
        };

        var desc = RealGetOwnPropertyDescriptor(Orig.prototype, 'onicecandidate');
        if (desc && desc.set) {
          var current = null;
          RealDefineProperty(pc, 'onicecandidate', {
            configurable: true,
            enumerable: true,
            get: function () { return current; },
            set: function (fn) {
              current = fn;
              desc.set.call(pc, fn ? function (ev) { return filterEvent(ev, fn); } : null);
            }
          });
        }
      } catch (e) {}
      return pc;
    }
    Patched.prototype = Orig.prototype;
    defValue(window, 'RTCPeerConnection', Patched);
    defValue(window, 'webkitRTCPeerConnection', Patched);
  }, null);

  // ---------------- 10. 地理位置 ----------------

  safe(function () {
    var geo = navigator.geolocation;
    if (!geo) return;

    var hasFixed = CFG.geo && CFG.geo.lat !== null && CFG.geo.lat !== undefined;

    function payload() {
      return {
        coords: {
          latitude: Number(CFG.geo.lat),
          longitude: Number(CFG.geo.lon),
          accuracy: 25 + Math.round(prng(7) * 40),
          altitude: null,
          altitudeAccuracy: null,
          heading: null,
          speed: null
        },
        timestamp: RealDate.now()
      };
    }

    if (hasFixed) {
      geo.getCurrentPosition = function (success) {
        if (typeof success === 'function') setTimeout(function () { success(payload()); }, 40);
      };
      geo.watchPosition = function (success) {
        if (typeof success === 'function') setTimeout(function () { success(payload()); }, 40);
        return 1;
      };
      geo.clearWatch = function () {};
    } else {
      geo.getCurrentPosition = function (success, failure) {
        if (typeof failure === 'function') {
          failure({ code: 1, message: 'User denied Geolocation', PERMISSION_DENIED: 1 });
        }
      };
      geo.watchPosition = function (success, failure) {
        if (typeof failure === 'function') {
          failure({ code: 1, message: 'User denied Geolocation', PERMISSION_DENIED: 1 });
        }
        return 0;
      };
      geo.clearWatch = function () {};
    }
  }, null);

  // ---------------- 11. 语音列表 ----------------

  safe(function () {
    if (!window.speechSynthesis) return;
    var list = CFG.voices || [];
    if (!list.length) return;
    speechSynthesis.getVoices = function () {
      var out = [];
      for (var i = 0; i < list.length; i++) {
        out.push({
          name: String(list[i]),
          lang: String(CFG.language || 'en-US'),
          localService: true,
          default: i === 0,
          voiceURI: String(list[i])
        });
      }
      return out;
    };
  }, null);

  // ---------------- 12. chrome 对象 ----------------

  safe(function () {
    if (window.chrome && window.chrome.runtime) return;
    defValue(window, 'chrome', {
      app: {
        isInstalled: false,
        InstallState: { DISABLED: 'disabled', INSTALLED: 'installed', NOT_INSTALLED: 'not_installed' },
        RunningState: { CANNOT_RUN: 'cannot_run', READY_TO_RUN: 'ready_to_run', RUNNING: 'running' }
      },
      runtime: {
        OnInstalledReason: {
          CHROME_UPDATE: 'chrome_update',
          INSTALL: 'install',
          SHARED_MODULE_UPDATE: 'shared_module_update',
          UPDATE: 'update'
        },
        PlatformArch: { ARM: 'arm', ARM64: 'arm64', X86_32: 'x86-32', X86_64: 'x86-64' },
        PlatformOs: { ANDROID: 'android', CROS: 'cros', LINUX: 'linux', MAC: 'mac', OPENBSD: 'openbsd', WIN: 'win' },
        connect: function () { return null; },
        sendMessage: function () {}
      },
      csi: function () { return {}; },
      loadTimes: function () { return {}; }
    });
  }, null);

  // ---------------- 网络日志（跨 frame 上报给原生端） ----------------

  safe(function () {
    if (CFG.netlog === false) return;
    var log = [];
    var MAX = 80;

    function post(entry) {
      try {
        log.push(entry);
        if (log.length > MAX) log.shift();
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.royl) {
          window.webkit.messageHandlers.royl.postMessage('__NETLOG__ ' + JSON.stringify(entry));
        }
      } catch (e) {}
    }

    var origFetch = window.fetch;
    if (typeof origFetch === 'function') {
      window.fetch = function (input, init) {
        var url = typeof input === 'string' ? input : (input && input.url) || '';
        return origFetch.apply(this, arguments).then(function (res) {
          if (!res || !res.ok) post({ m: 'fetch', u: String(url), s: res && res.status });
          return res;
        }, function (err) {
          post({ m: 'fetch', u: String(url), e: String((err && err.message) || err) });
          throw err;
        });
      };
    }

    var XO = window.XMLHttpRequest && XMLHttpRequest.prototype.open;
    var XS = window.XMLHttpRequest && XMLHttpRequest.prototype.send;
    if (typeof XO === 'function' && typeof XS === 'function') {
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__roylUrl = url;
        return XO.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        try {
          xhr.addEventListener('error', function () { post({ m: 'xhr', u: String(xhr.__roylUrl || ''), e: 'network' }); });
          xhr.addEventListener('timeout', function () { post({ m: 'xhr', u: String(xhr.__roylUrl || ''), e: 'timeout' }); });
          xhr.addEventListener('loadend', function () {
            if (xhr.status === 0 || xhr.status >= 400) {
              post({ m: 'xhr', u: String(xhr.__roylUrl || ''), s: xhr.status });
            }
          });
        } catch (e) {}
        return XS.apply(this, arguments);
      };
    }

    window.addEventListener('error', function (event) {
      var target = event && event.target;
      if (target && (target.src || target.href)) {
        post({ m: 'resource', u: String(target.src || target.href), e: 'load-error' });
      }
    }, true);
  }, null);

  // ---------------- 标记 ----------------

  safe(function () {
    defValue(window, '__ROYL_FP_APPLIED__', true);
    defValue(window, '__ROYL_FP_ID__', SEED.toString(16));
  }, null);
})();
