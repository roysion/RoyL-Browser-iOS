import Foundation

// MARK: - 代理设置

enum ProxyMode: String, Codable, CaseIterable, Identifiable {
    case remote   // 使用远程 API 提取的代理（预留）
    case custom   // 手动填写
    case none     // 不使用代理

    var id: String { rawValue }

    var title: String {
        switch self {
        case .remote: return "API 提取"
        case .custom: return "自定义"
        case .none: return "不使用"
        }
    }
}

enum ProxyProtocol: String, Codable, CaseIterable, Identifiable {
    case http = "HTTP"
    case https = "HTTPS"
    case socks5 = "SOCKS5"
    case ssh = "SSH"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .http: return "HTTP CONNECT 代理"
        case .https: return "TLS 加密的 HTTP CONNECT 代理"
        case .socks5: return "SOCKS5 代理"
        case .ssh: return "SSH 动态转发（App 内建隧道，本地 SOCKS5）"
        }
    }
}

struct ProxySettings: Codable, Hashable {
    var mode: ProxyMode = .none
    var proto: ProxyProtocol = .http
    var host: String = ""
    var port: Int = 0
    var username: String = ""
    var password: String = ""
    var remoteAPI: String = ""

    var isUsable: Bool {
        mode == .custom && !host.trimmingCharacters(in: .whitespaces).isEmpty && port > 0
    }

    var summary: String {
        switch mode {
        case .none: return "直连"
        case .remote: return remoteAPI.isEmpty ? "API 提取" : "API"
        case .custom:
            guard isUsable else { return "未填写" }
            if proto == .ssh {
                return "SSH \(username)@\(host):\(port)"
            }
            return "\(proto.rawValue) \(host):\(port)"
        }
    }

    /// 支持从 “主机:端口:账号:密码” / “主机:端口” 粘贴自动拆分
    mutating func parse(pasted string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return }
        host = parts[0].trimmingCharacters(in: .whitespaces)
        port = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
        if parts.count >= 3 { username = parts[2] }
        if parts.count >= 4 { password = parts[3] }
    }
}

// MARK: - 环境（浏览器配置）

struct Profile: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String = ""
    var group: String = "默认分组"
    var createdAt: Date = Date()
    /// 独立的 WKWebsiteDataStore 标识，环境隔离的关键
    var storageKey: String = UUID().uuidString
    var homepage: String = ""

    // 基础
    var os: String = "Windows"          // Windows / macOS / Linux
    var chromeVersion: String = "142"
    var uaMode: String = "auto"         // auto / custom
    var customUA: String = ""

    // 代理
    var proxy: ProxySettings = ProxySettings()

    // 区域
    var language: String = "en-US"
    var languages: [String] = ["en-US", "en"]
    var timezone: String = "America/New_York"

    /// 页面排版：adaptive = 跟随屏幕；desktop = 固定 1920x1080 桌面视口（整体缩放显示）
    var viewportMode: String = "adaptive"

    /// 连接使用的 IP 协议族：auto / ipv4 / ipv6
    var ipPreference: String = "auto"

    // 硬件 / 屏幕
    var screenMode: String = "custom"   // custom / device
    var screenWidth: Int = 1920
    var screenHeight: Int = 1080
    var colorDepth: Int = 24
    var devicePixelRatio: Double = 1
    var cpuCores: Int = 8
    var memoryGB: Double = 8

    // 指纹防护
    var canvasNoise: Bool = true
    var webglNoise: Bool = true
    var webglVendor: String = "Google Inc. (NVIDIA)"
    var webglRenderer: String = "ANGLE (NVIDIA, NVIDIA GeForce RTX 3060 Direct3D11 vs_5_0 ps_5_0, D3D11)"
    var audioNoise: Bool = true
    var clientRectsNoise: Bool = false
    var webrtcMode: String = "replace"  // block / replace
    var dnt: Bool = false

    // 地理位置
    var geoMode: String = "block"       // block / custom
    var geoLat: Double = 40.7128
    var geoLon: Double = -74.0060

    // Cookie 导入（JSON 数组）
    var cookiesJSON: String = ""

    // 语音列表（留空表示不处理）
    var voices: [String] = []

    // 服务端时区 → 偏移缓存不需要，注入脚本内计算

    var effectiveUA: String {
        if uaMode == "custom", !customUA.isEmpty { return customUA }
        return Self.userAgent(os: os, chromeVersion: chromeVersion)
    }

    /// 远端模式跑的是服务器上的桌面 Chromium，下发移动版 UA 会制造「移动 UA + 桌面引擎」的新矛盾。
    /// 所以远端一律按桌面处理：选了桌面系统就沿用，选了移动系统就换成同版本的 Windows Chrome。
    var remoteUserAgent: String {
        if uaMode == "custom", !customUA.isEmpty {
            return Self.looksMobile(customUA)
                ? Self.userAgent(os: "Windows", chromeVersion: chromeVersion)
                : customUA
        }
        if isMobile || os == "iOS" {
            return Self.userAgent(os: "Windows", chromeVersion: chromeVersion)
        }
        return effectiveUA
    }

    static func looksMobile(_ ua: String) -> Bool {
        let lower = ua.lowercased()
        return lower.contains("iphone") || lower.contains("ipad") || lower.contains("ipod")
            || lower.contains("android") || lower.contains("mobile")
    }

    var platform: String {
        switch os {
        case "macOS": return "MacIntel"
        case "Linux": return "Linux x86_64"
        case "iOS": return "iPhone"
        default: return "Win32"
        }
    }

    var vendor: String { os == "Windows" ? "Google Inc." : "Apple Computer, Inc." }

    var isIOSNative: Bool { os == "iOS" }

    var isMobile: Bool { os == "iOS" }

    static func userAgent(os: String, chromeVersion: String) -> String {
        let v = chromeVersion.trimmingCharacters(in: .whitespaces)
        switch os {
        case "macOS":
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(v).0.0.0 Safari/537.36"
        case "Linux":
            return "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(v).0.0.0 Safari/537.36"
        default:
            return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(v).0.0.0 Safari/537.36"
        }
    }

    static func uaPlatform(os: String) -> String {
        switch os {
        case "macOS": return "macOS"
        case "Linux": return "Linux"
        default: return "Windows"
        }
    }

    var ipPreferenceValue: IPPreference {
        IPPreference(rawValue: ipPreference) ?? .auto
    }

    /// 供注入脚本使用的完整配置
    func injectionPayload() -> [String: Any] {
        var payload: [String: Any] = [:]
        payload["seed"] = storageKey
        payload["ua"] = effectiveUA
        payload["platform"] = platform
        payload["vendor"] = vendor
        payload["os"] = os
        payload["uaPlatform"] = Self.uaPlatform(os: os)
        payload["chromeVersion"] = chromeVersion
        payload["language"] = language
        payload["languages"] = languages
        payload["timezone"] = timezone
        payload["hardwareConcurrency"] = cpuCores
        payload["deviceMemory"] = memoryGB
        payload["screen"] = [
            "width": screenWidth,
            "height": screenHeight,
            "availWidth": screenWidth,
            "availHeight": screenHeight,
            "colorDepth": colorDepth,
            "pixelDepth": colorDepth,
            "dpr": devicePixelRatio
        ]
        payload["canvasNoise"] = canvasNoise
        payload["webglNoise"] = webglNoise
        payload["webglVendor"] = webglVendor
        payload["webglRenderer"] = webglRenderer
        payload["audioNoise"] = audioNoise
        payload["clientRectsNoise"] = clientRectsNoise
        payload["webrtc"] = webrtcMode
        payload["dnt"] = dnt
        var geoPayload: [String: Any] = ["lat": NSNull(), "lon": NSNull()]
        if geoMode == "custom" {
            geoPayload = ["lat": geoLat, "lon": geoLon]
        }
        payload["geo"] = geoPayload
        payload["voices"] = voices
        payload["isMobile"] = isMobile
        payload["maxTouchPoints"] = isMobile ? 5 : 0
        return payload
    }
}

// MARK: - 容错解码（旧版本配置 / 手工导入缺字段时不至于整包失败）

extension Profile {
    enum CodingKeys: String, CodingKey {
        case id, name, group, createdAt, storageKey, homepage
        case os, chromeVersion, uaMode, customUA, proxy
        case language, languages, timezone
        case viewportMode, ipPreference, screenMode, screenWidth, screenHeight, colorDepth, devicePixelRatio, cpuCores, memoryGB
        case canvasNoise, webglNoise, webglVendor, webglRenderer, audioNoise, clientRectsNoise
        case webrtcMode, dnt, geoMode, geoLat, geoLon, cookiesJSON, voices
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = Profile()
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? def.id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? def.name
        group = (try? c.decodeIfPresent(String.self, forKey: .group)) ?? def.group
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? def.createdAt
        storageKey = (try? c.decodeIfPresent(String.self, forKey: .storageKey)) ?? def.storageKey
        homepage = (try? c.decodeIfPresent(String.self, forKey: .homepage)) ?? def.homepage
        os = (try? c.decodeIfPresent(String.self, forKey: .os)) ?? def.os
        chromeVersion = (try? c.decodeIfPresent(String.self, forKey: .chromeVersion)) ?? def.chromeVersion
        uaMode = (try? c.decodeIfPresent(String.self, forKey: .uaMode)) ?? def.uaMode
        customUA = (try? c.decodeIfPresent(String.self, forKey: .customUA)) ?? def.customUA
        proxy = (try? c.decodeIfPresent(ProxySettings.self, forKey: .proxy)) ?? def.proxy
        language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? def.language
        languages = (try? c.decodeIfPresent([String].self, forKey: .languages)) ?? def.languages
        timezone = (try? c.decodeIfPresent(String.self, forKey: .timezone)) ?? def.timezone
        viewportMode = (try? c.decodeIfPresent(String.self, forKey: .viewportMode)) ?? def.viewportMode
        ipPreference = (try? c.decodeIfPresent(String.self, forKey: .ipPreference)) ?? def.ipPreference
        screenMode = (try? c.decodeIfPresent(String.self, forKey: .screenMode)) ?? def.screenMode
        screenWidth = (try? c.decodeIfPresent(Int.self, forKey: .screenWidth)) ?? def.screenWidth
        screenHeight = (try? c.decodeIfPresent(Int.self, forKey: .screenHeight)) ?? def.screenHeight
        colorDepth = (try? c.decodeIfPresent(Int.self, forKey: .colorDepth)) ?? def.colorDepth
        devicePixelRatio = (try? c.decodeIfPresent(Double.self, forKey: .devicePixelRatio)) ?? def.devicePixelRatio
        cpuCores = (try? c.decodeIfPresent(Int.self, forKey: .cpuCores)) ?? def.cpuCores
        memoryGB = (try? c.decodeIfPresent(Double.self, forKey: .memoryGB)) ?? def.memoryGB
        canvasNoise = (try? c.decodeIfPresent(Bool.self, forKey: .canvasNoise)) ?? def.canvasNoise
        webglNoise = (try? c.decodeIfPresent(Bool.self, forKey: .webglNoise)) ?? def.webglNoise
        webglVendor = (try? c.decodeIfPresent(String.self, forKey: .webglVendor)) ?? def.webglVendor
        webglRenderer = (try? c.decodeIfPresent(String.self, forKey: .webglRenderer)) ?? def.webglRenderer
        audioNoise = (try? c.decodeIfPresent(Bool.self, forKey: .audioNoise)) ?? def.audioNoise
        clientRectsNoise = (try? c.decodeIfPresent(Bool.self, forKey: .clientRectsNoise)) ?? def.clientRectsNoise
        webrtcMode = (try? c.decodeIfPresent(String.self, forKey: .webrtcMode)) ?? def.webrtcMode
        dnt = (try? c.decodeIfPresent(Bool.self, forKey: .dnt)) ?? def.dnt
        geoMode = (try? c.decodeIfPresent(String.self, forKey: .geoMode)) ?? def.geoMode
        geoLat = (try? c.decodeIfPresent(Double.self, forKey: .geoLat)) ?? def.geoLat
        geoLon = (try? c.decodeIfPresent(Double.self, forKey: .geoLon)) ?? def.geoLon
        cookiesJSON = (try? c.decodeIfPresent(String.self, forKey: .cookiesJSON)) ?? def.cookiesJSON
        voices = (try? c.decodeIfPresent([String].self, forKey: .voices)) ?? def.voices
    }
}

// MARK: - 常用取值

enum FingerprintCatalog {
    static let osList = ["Windows", "macOS", "Linux", "iOS"]

    /// 真实 iOS Safari UA：底层是 WebKit，用它时 UA 与实际引擎一致，
    /// 依赖 UA/引擎一致性的网关（WAF 签名校验）更容易通过。
    static let iOSSafariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"

    static let chromeVersions: [String] = (128...148).map(String.init)

    static let languages: [(code: String, name: String)] = [
        ("en-US", "English (US)"), ("en-GB", "English (UK)"),
        ("zh-CN", "简体中文"), ("zh-TW", "繁體中文"),
        ("ja-JP", "日本語"), ("ko-KR", "한국어"),
        ("de-DE", "Deutsch"), ("fr-FR", "Français"),
        ("es-ES", "Español"), ("pt-BR", "Português (Brasil)"),
        ("ru-RU", "Русский"), ("it-IT", "Italiano"),
        ("nl-NL", "Nederlands"), ("tr-TR", "Türkçe"),
        ("vi-VN", "Tiếng Việt"), ("th-TH", "ไทย"),
        ("id-ID", "Bahasa Indonesia"), ("ar-SA", "العربية")
    ]

    static let timezones: [String] = [
        "America/New_York", "America/Chicago", "America/Denver", "America/Los_Angeles",
        "America/Toronto", "America/Sao_Paulo", "America/Mexico_City", "America/Bogota",
        "Europe/London", "Europe/Paris", "Europe/Berlin", "Europe/Madrid",
        "Europe/Rome", "Europe/Amsterdam", "Europe/Warsaw", "Europe/Stockholm",
        "Europe/Moscow", "Europe/Istanbul", "Europe/Kyiv",
        "Asia/Shanghai", "Asia/Hong_Kong", "Asia/Taipei", "Asia/Tokyo",
        "Asia/Seoul", "Asia/Singapore", "Asia/Bangkok", "Asia/Jakarta",
        "Asia/Kolkata", "Asia/Dubai", "Asia/Riyadh", "Asia/Ho_Chi_Minh",
        "Australia/Sydney", "Australia/Perth", "Pacific/Auckland",
        "Africa/Cairo", "Africa/Lagos", "Africa/Johannesburg", "UTC"
    ]

    static let webglPresets: [(vendor: String, renderer: String)] = [
        ("Google Inc. (NVIDIA)", "ANGLE (NVIDIA, NVIDIA GeForce RTX 3060 Direct3D11 vs_5_0 ps_5_0, D3D11)"),
        ("Google Inc. (NVIDIA)", "ANGLE (NVIDIA, NVIDIA GeForce GTX 1660 SUPER Direct3D11 vs_5_0 ps_5_0, D3D11)"),
        ("Google Inc. (Intel)", "ANGLE (Intel, Intel(R) UHD Graphics 630 Direct3D11 vs_5_0 ps_5_0, D3D11)"),
        ("Google Inc. (AMD)", "ANGLE (AMD, AMD Radeon RX 6600 Direct3D11 vs_5_0 ps_5_0, D3D11)"),
        ("Google Inc. (Apple)", "ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)"),
        ("Google Inc. (Apple)", "ANGLE (Apple, ANGLE Metal Renderer: Apple M1 Pro, Unspecified Version)")
    ]

    static let screenPresets: [(width: Int, height: Int)] = [
        (1920, 1080), (2560, 1440), (3840, 2160),
        (1366, 768), (1536, 864), (1440, 900), (1680, 1050)
    ]
}

extension Profile {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(group, forKey: .group)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(storageKey, forKey: .storageKey)
        try c.encode(homepage, forKey: .homepage)
        try c.encode(os, forKey: .os)
        try c.encode(chromeVersion, forKey: .chromeVersion)
        try c.encode(uaMode, forKey: .uaMode)
        try c.encode(customUA, forKey: .customUA)
        try c.encode(proxy, forKey: .proxy)
        try c.encode(language, forKey: .language)
        try c.encode(languages, forKey: .languages)
        try c.encode(timezone, forKey: .timezone)
        try c.encode(viewportMode, forKey: .viewportMode)
        try c.encode(ipPreference, forKey: .ipPreference)
        try c.encode(screenMode, forKey: .screenMode)
        try c.encode(screenWidth, forKey: .screenWidth)
        try c.encode(screenHeight, forKey: .screenHeight)
        try c.encode(colorDepth, forKey: .colorDepth)
        try c.encode(devicePixelRatio, forKey: .devicePixelRatio)
        try c.encode(cpuCores, forKey: .cpuCores)
        try c.encode(memoryGB, forKey: .memoryGB)
        try c.encode(canvasNoise, forKey: .canvasNoise)
        try c.encode(webglNoise, forKey: .webglNoise)
        try c.encode(webglVendor, forKey: .webglVendor)
        try c.encode(webglRenderer, forKey: .webglRenderer)
        try c.encode(audioNoise, forKey: .audioNoise)
        try c.encode(clientRectsNoise, forKey: .clientRectsNoise)
        try c.encode(webrtcMode, forKey: .webrtcMode)
        try c.encode(dnt, forKey: .dnt)
        try c.encode(geoMode, forKey: .geoMode)
        try c.encode(geoLat, forKey: .geoLat)
        try c.encode(geoLon, forKey: .geoLon)
        try c.encode(cookiesJSON, forKey: .cookiesJSON)
        try c.encode(voices, forKey: .voices)
    }
}
