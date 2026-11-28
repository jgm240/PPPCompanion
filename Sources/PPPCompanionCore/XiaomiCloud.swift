// Fetches the printer's token from your Xiaomi account, the way the Mi Home app sees it.
//
// You sign in on Xiaomi's own login page (shown in a web view) or by scanning a QR code with Mi Home;
// either way this code never handles your password.
// It then asks each Xiaomi region for your devices; each device comes with its token and MAC.
// Follows the MIT-licensed github.com/PiotrMachowski/Xiaomi-cloud-tokens-extractor (Copyright (c)
// 2020 Piotr Machowski); this is a fresh Swift implementation. The endpoints are unofficial.
import CryptoKit
import Foundation

public struct CloudDevice: Identifiable, Equatable, Sendable {
    public var did: String
    public var name: String
    public var model: String
    public var token: String
    public var mac: String
    public var localIP: String
    public var server: String
    public var id: String { server + "/" + did }

    /// The Mi Portable Photo Printer and its relatives.
    public var isPhotoPrinter: Bool { model.hasPrefix("hannto.printer") }
}

/// What a signed-in session needs. Kept in memory only.
public struct CloudSession: Sendable {
    public var userID: String
    public var ssecurity: String
    public var serviceToken: String
}

public enum CloudError: LocalizedError, Equatable {
    case badReply(String)
    case expired
    case notSignedIn
    case signIn(String)
    case noDevices([String])

    public var errorDescription: String? {
        switch self {
        case let .badReply(what): return "Xiaomi's server sent an unexpected reply (\(what))."
        case .expired: return "The QR code expired. Try again."
        case .notSignedIn: return "Signing in did not finish. Try again."
        case let .signIn(why): return "Signing in did not finish: \(why)"
        case let .noDevices(problems):
            return problems.isEmpty ? "No devices were found in your Xiaomi account." : "Could not read your devices: \(problems.joined(separator: "; "))"
        }
    }
}

/// HTTP for the cloud client, so tests can stand in for Xiaomi.
public protocol CloudHTTP: AnyObject {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// A cookie the server has set during this sign-in.
    func cookie(_ name: String) -> String?
    /// Cookies from somewhere else (the login page) to send from now on.
    func addCookies(_ cookies: [HTTPCookie])
}

/// A private, in-memory URL session: nothing is written to disk or shared with other apps.
public final class URLSessionHTTP: CloudHTTP {
    let session: URLSession

    public init() {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .always
        session = URLSession(configuration: c)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (d, r) = try await session.data(for: request)
        guard let h = r as? HTTPURLResponse else { throw CloudError.badReply("not HTTP") }
        return (d, h)
    }

    public func cookie(_ name: String) -> String? {
        session.configuration.httpCookieStorage?.cookies?.first { $0.name == name }?.value
    }

    public func addCookies(_ cookies: [HTTPCookie]) {
        for c in cookies { session.configuration.httpCookieStorage?.setCookie(c) }
    }
}

/// Query strings encoded like Python's `urlencode` (everything but letters, digits and `_.-~`).
func formEncode(_ pairs: [(String, String)]) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-~ ")
    let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: allowed)!.replacingOccurrences(of: " ", with: "+") }
    return pairs.map { enc($0.0) + "=" + enc($0.1) }.joined(separator: "&")
}

/// Login replies start with "&&&START&&&" before the JSON.
func loginJSON(_ data: Data) throws -> [String: Any] {
    var text = String(decoding: data, as: UTF8.self)
    if let r = text.range(of: "&&&START&&&") { text.removeSubrange(r) }
    guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
        throw CloudError.badReply("not JSON")
    }
    return obj
}

func str(_ v: Any?) -> String {
    switch v {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    default: return ""
    }
}

// MARK: request signing

enum CloudCrypto {
    /// 8 random bytes and the minutes since 1970 (big endian), base64.
    static func nonce(random: [UInt8], date: Date) -> String {
        let minutes = UInt32(truncatingIfNeeded: Int64(date.timeIntervalSince1970 * 1000) / 60000)
        return Data(random.prefix(8) + withUnsafeBytes(of: minutes.bigEndian) { Array($0) }).base64EncodedString()
    }

    static func signedNonce(ssecurity: String, nonce: String) -> String {
        let a = Data(base64Encoded: ssecurity) ?? Data()
        let b = Data(base64Encoded: nonce) ?? Data()
        return Data(SHA256.hash(data: a + b)).base64EncodedString()
    }

    static func signature(method: String, path: String, params: [(String, String)], signedNonce: String) -> String {
        let s = ([method.uppercased(), path] + params.map { "\($0.0)=\($0.1)" } + [signedNonce]).joined(separator: "&")
        return Data(Insecure.SHA1.hash(data: Data(s.utf8))).base64EncodedString()
    }

    static func rc4(_ signedNonce: String) -> RC4 {
        RC4(key: [UInt8](Data(base64Encoded: signedNonce) ?? Data([0])), drop: 1024)
    }

    static func encrypt(_ signedNonce: String, _ text: String) -> String {
        var r = rc4(signedNonce)
        return Data(r.apply(Array(text.utf8))).base64EncodedString()
    }

    static func decrypt(_ signedNonce: String, _ base64: String) -> Data? {
        guard let d = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var r = rc4(signedNonce)
        return Data(r.apply([UInt8](d)))
    }

    /// The query for an encrypted POST: data, rc4_hash__, signature, ssecurity, _nonce.
    static func params(path: String, data: String, signedNonce: String, nonce: String, ssecurity: String) -> [(String, String)] {
        var p = [("data", data)]
        p.append(("rc4_hash__", signature(method: "POST", path: path, params: p, signedNonce: signedNonce)))
        p = p.map { ($0.0, encrypt(signedNonce, $0.1)) }
        p.append(("signature", signature(method: "POST", path: path, params: p, signedNonce: signedNonce)))
        p.append(("ssecurity", ssecurity))
        p.append(("_nonce", nonce))
        return p
    }
}

// MARK: the client

public final class XiaomiCloud {
    public static let servers = ["cn", "de", "us", "ru", "tw", "sg", "in", "i2"]
    let http: CloudHTTP
    let agent: String
    /// How long one long-poll request may wait.
    public var pollTimeout: TimeInterval = 30

    public init(http: CloudHTTP = URLSessionHTTP(), agent: String = XiaomiCloud.makeAgent()) {
        self.http = http
        self.agent = agent
    }

    /// A Mi Home-style user agent.
    public static func makeAgent() -> String {
        let lower = String((0..<18).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement()! })
        let upper = String((0..<13).map { _ in "ABCDE".randomElement()! })
        return "\(lower)-\(upper) APP/com.xiaomi.mihome APPV/10.5.201"
    }

    public static func baseURL(_ server: String) -> String {
        "https://" + (server == "cn" ? "" : server + ".") + "api.io.mi.com/app"
    }

    func request(_ url: String, query: [(String, String)] = [], method: String = "GET", timeout: TimeInterval = 30) throws -> URLRequest {
        let full = query.isEmpty ? url : url + (url.contains("?") ? "&" : "?") + formEncode(query)
        guard let u = URL(string: full) else { throw CloudError.badReply("bad address") }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return r
    }

    // MARK: QR sign-in

    public struct QRLogin: Sendable {
        /// Encode this in the QR code (or open it on the phone).
        public var loginURL: String
        /// Xiaomi's own picture of the QR code.
        public var imageURL: String
        var pollURL: String
        var timeout: TimeInterval
    }

    public func startQRLogin() async throws -> QRLogin {
        let ms = String(Int64(Date().timeIntervalSince1970 * 1000))
        let r = try request("https://account.xiaomi.com/longPolling/loginUrl", query: [
            ("_qrsize", "480"), ("qs", "%3Fsid%3Dxiaomiio%26_json%3Dtrue"), ("callback", "https://sts.api.io.mi.com/sts"),
            ("_hasLogo", "false"), ("sid", "xiaomiio"), ("serviceParam", ""), ("_locale", "en_GB"), ("_dc", ms),
        ])
        let (d, resp) = try await http.data(for: r)
        guard resp.statusCode == 200 else { throw CloudError.badReply("HTTP \(resp.statusCode)") }
        let j = try loginJSON(d)
        let login = str(j["loginUrl"]), lp = str(j["lp"])
        guard !login.isEmpty, !lp.isEmpty else { throw CloudError.badReply("no QR code") }
        let t = (j["timeout"] as? NSNumber)?.doubleValue ?? 300
        return QRLogin(loginURL: login, imageURL: str(j["qr"]), pollURL: lp, timeout: t > 1000 ? t / 1000 : t)
    }

    /// Waits until the QR code is scanned and confirmed in Mi Home.
    public func finishQRLogin(_ q: QRLogin) async throws -> CloudSession {
        let end = Date().addingTimeInterval(q.timeout)
        var reply: [String: Any]?
        while reply == nil {
            try Task.checkCancellation()
            guard Date() < end else { throw CloudError.expired }
            do {
                let (d, resp) = try await http.data(for: try request(q.pollURL, timeout: pollTimeout))
                if resp.statusCode == 200, let j = try? loginJSON(d), !str(j["ssecurity"]).isEmpty {
                    reply = j
                }
            } catch let e as URLError where e.code == .timedOut {
                continue
            }
        }
        return try await session(from: reply!)
    }

    // MARK: login page

    /// Xiaomi's own sign-in page, to show in a web view. It handles passwords, captchas and
    /// verification codes itself, then hands over to `callbackHost`.
    public static let loginPage = URL(string: "https://account.xiaomi.com/pass/serviceLogin?sid=xiaomiio&_locale=en_GB")!
    /// Where the login page goes once the sign-in (including any verification) is complete.
    public static let callbackHost = "sts.api.io.mi.com"

    /// True when the login page's cookies hold a sign-in.
    public static func signedIn(_ cookies: [HTTPCookie]) -> Bool {
        cookies.contains { $0.name == "passToken" && $0.domain.hasSuffix("xiaomi.com") && !$0.value.isEmpty }
    }

    /// Cookie names and domains, never values, for the sign-in log.
    public static func describe(_ cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)@\($0.domain)" }.sorted().joined(separator: ", ")
    }

    /// Turns a finished sign-in on the login page into a session for the device API.
    ///
    /// `captured` holds replies the page itself received (texts containing "ssecurity"); a reply
    /// from the same sign-in pairs with the service token the page was given. Failing that, the
    /// page's pass token asks for a fresh session key and service token.
    public func finishWebLogin(cookies: [HTTPCookie], captured: [String] = [], log: (String) -> Void = { _ in }) async throws -> CloudSession {
        log("page cookies: \(Self.describe(cookies))")
        let webToken = cookies.first { $0.name == "serviceToken" && !$0.value.isEmpty }?.value
        let cookieUser = cookies.first { $0.name == "userId" }?.value ?? cookies.first { $0.name == "cUserId" }?.value ?? ""

        // 1. the page's own reply
        for text in captured {
            guard var j = try? loginJSON(Data(text.utf8)), !str(j["ssecurity"]).isEmpty else { continue }
            log("using the page's own reply (keys: \(j.keys.sorted().joined(separator: ", ")))")
            if str(j["userId"]).isEmpty { j["userId"] = cookieUser }
            if let webToken {
                log("the page holds a service token")
                return CloudSession(userID: str(j["userId"]), ssecurity: str(j["ssecurity"]), serviceToken: webToken)
            }
            if let s = try? await session(from: j, log: log) { return s }
        }

        // 2. ask again with the pass token
        var jar = cookies.filter { $0.domain.hasSuffix("xiaomi.com") || $0.domain.hasSuffix("mi.com") }
        if !jar.contains(where: { $0.name == "sdkVersion" }),
           let c = HTTPCookie(properties: [.domain: ".xiaomi.com", .path: "/", .name: "sdkVersion", .value: "accountsdk-18.8.15"]) {
            jar.append(c)
        }
        http.addCookies(jar)
        let (d, resp) = try await http.data(for: try request("https://account.xiaomi.com/pass/serviceLogin", query: [("sid", "xiaomiio"), ("_json", "true")]))
        log("serviceLogin: HTTP \(resp.statusCode)")
        guard resp.statusCode == 200 else { throw CloudError.badReply("HTTP \(resp.statusCode)") }
        var j = try loginJSON(d)
        log("serviceLogin reply: code \(str(j["code"])), keys: \(j.keys.sorted().joined(separator: ", "))")
        guard !str(j["ssecurity"]).isEmpty else { throw CloudError.signIn(Self.explain(j)) }
        if str(j["userId"]).isEmpty { j["userId"] = cookieUser }
        return try await session(from: j, log: log)
    }

    /// Xiaomi's reason, in words, for a sign-in reply without a session key.
    static func explain(_ j: [String: Any]) -> String {
        let code = str(j["code"])
        let desc = str(j["desc"]).isEmpty ? str(j["description"]) : str(j["desc"])
        var s = "Xiaomi did not hand over a session key"
        if !code.isEmpty { s += " (code \(code)\(desc.isEmpty ? "" : ": " + desc))" }
        if !str(j["_sign"]).isEmpty { s += "; it still treats this app as signed out" }
        if !str(j["notificationUrl"]).isEmpty { s += "; it wants a security check first" }
        return s + "."
    }

    /// The last step of both sign-ins: follow `location` to get the service token.
    func session(from j: [String: Any], log: (String) -> Void = { _ in }) async throws -> CloudSession {
        let location = str(j["location"])
        guard !location.isEmpty else {
            log("no location in the reply")
            throw CloudError.signIn("Xiaomi's reply had no address to fetch the service token from.")
        }
        let (_, resp) = try await http.data(for: try request(location))
        log("location: HTTP \(resp.statusCode) at \(resp.url?.host ?? "?")")
        guard let token = http.cookie("serviceToken"), !token.isEmpty else {
            throw CloudError.signIn("Xiaomi did not give a service token (HTTP \(resp.statusCode)).")
        }
        return CloudSession(userID: str(j["userId"]), ssecurity: str(j["ssecurity"]), serviceToken: token)
    }

    // MARK: devices

    /// One encrypted API call; returns the decrypted JSON.
    func call(_ s: CloudSession, server: String, path: String, data: String) async throws -> [String: Any] {
        var rnd = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, 8, &rnd)
        let nonce = CloudCrypto.nonce(random: rnd, date: Date())
        let sn = CloudCrypto.signedNonce(ssecurity: s.ssecurity, nonce: nonce)
        let q = CloudCrypto.params(path: path, data: data, signedNonce: sn, nonce: nonce, ssecurity: s.ssecurity)
        var r = try request(Self.baseURL(server) + path, query: q, method: "POST")
        r.httpShouldHandleCookies = false
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        r.setValue("PROTOCAL-HTTP2", forHTTPHeaderField: "x-xiaomi-protocal-flag-cli")
        r.setValue("ENCRYPT-RC4", forHTTPHeaderField: "MIOT-ENCRYPT-ALGORITHM")
        let cookies = [("userId", s.userID), ("yetAnotherServiceToken", s.serviceToken), ("serviceToken", s.serviceToken),
                       ("locale", "en_GB"), ("timezone", "GMT+02:00"), ("is_daylight", "1"), ("dst_offset", "3600000"), ("channel", "MI_APP_STORE")]
        r.setValue(cookies.map { "\($0.0)=\($0.1)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        let (d, resp) = try await http.data(for: r)
        guard resp.statusCode == 200 else { throw CloudError.badReply("HTTP \(resp.statusCode)") }
        guard let plain = CloudCrypto.decrypt(sn, String(decoding: d, as: UTF8.self)),
              let j = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else { throw CloudError.badReply("could not decrypt") }
        return j
    }

    /// Every device in the account, from every region (regions that fail are skipped).
    public func devices(_ s: CloudSession, servers: [String] = XiaomiCloud.servers) async throws -> [CloudDevice] {
        var out = [CloudDevice]()
        var problems = [String]()
        for server in servers {
            try Task.checkCancellation()
            do {
                out += try await devices(s, server: server)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problems.append("\(server): \(error.localizedDescription)")
            }
        }
        if out.isEmpty && problems.count == servers.count { throw CloudError.noDevices(problems) }
        return out
    }

    func devices(_ s: CloudSession, server: String) async throws -> [CloudDevice] {
        var homes = [(id: String, owner: String)]()
        let h = try await call(s, server: server, path: "/v2/homeroom/gethome",
                               data: #"{"fg": true, "fetch_share": true, "fetch_share_dev": true, "limit": 300, "app_ver": 7}"#)
        for home in ((h["result"] as? [String: Any])?["homelist"] as? [[String: Any]]) ?? [] {
            homes.append((str(home["id"]), s.userID))
        }
        if let c = try? await call(s, server: server, path: "/v2/user/get_device_cnt", data: #"{ "fetch_own": true, "fetch_share": true}"#) {
            let shared = (((c["result"] as? [String: Any])?["share"] as? [String: Any])?["share_family"] as? [[String: Any]]) ?? []
            for f in shared { homes.append((str(f["home_id"]), str(f["home_owner"]))) }
        }
        var out = [CloudDevice]()
        for home in homes where !home.id.isEmpty {
            let data = #"{"home_owner": \#(home.owner),"home_id": \#(home.id),  "limit": 200,  "get_split_device": true, "support_smart_home": true}"#
            let r = try await call(s, server: server, path: "/v2/home/home_device_list", data: data)
            for d in ((r["result"] as? [String: Any])?["device_info"] as? [[String: Any]]) ?? [] {
                let dev = CloudDevice(did: str(d["did"]), name: str(d["name"]), model: str(d["model"]), token: str(d["token"]),
                                      mac: str(d["mac"]).uppercased(), localIP: str(d["localip"]), server: server)
                if !out.contains(where: { $0.did == dev.did }) { out.append(dev) }
            }
        }
        return out
    }

    // MARK: Mi Home plugin (diagnostics)

    public struct PluginInfo: Sendable {
        public var packageName: String
        public var type: String
        public var downloadURL: String
    }

    /// Ask Xiaomi for the printer's Mi Home plugin package (the MPK that holds the device logic).
    /// Follows the recipe documented in fliptheweb/mi-portable-photo-printer PR #6.
    public func pluginInfo(_ s: CloudSession, model: String = "hannto.printer.basil",
                           servers: [String] = ["de", "sg", "ru", "us", "i2"]) async throws -> PluginInfo {
        let data = """
        {"latest_req":{"region":"DE","app_platform":"Android","plugins":[{"model":"\(model)"}],"api_version":10070,"package_type":""},\
        "backup_req":{"api_level":101,"plugins":[{"model":"\(model)"}],"app_platform":"phone"}}
        """
        var problems = [String]()
        for server in servers {
            try Task.checkCancellation()
            do {
                let r = try await call(s, server: server, path: "/v2/plugin/fetch_plugin", data: data)
                if let p = Self.findPlugin(r, model: model) { return p }
                problems.append("\(server): no plugin in reply")
            } catch { problems.append("\(server): \(error.localizedDescription)") }
        }
        throw CloudError.noDevices(problems)
    }

    /// Download the plugin MPK (a zip) to `destination`; returns the bytes written.
    @discardableResult
    public func downloadPlugin(_ info: PluginInfo, to destination: URL) async throws -> Int {
        guard let u = URL(string: info.downloadURL) else { throw CloudError.badReply("bad plugin URL") }
        let (data, resp) = try await http.data(for: URLRequest(url: u))
        guard resp.statusCode == 200 else { throw CloudError.badReply("plugin download HTTP \(resp.statusCode)") }
        try data.write(to: destination)
        return data.count
    }

    /// Find a plugin entry carrying a download URL anywhere in the (nested) reply.
    static func findPlugin(_ any: Any, model: String) -> PluginInfo? {
        if let d = any as? [String: Any] {
            if let url = d["download_url"] as? String, !url.isEmpty {
                return PluginInfo(packageName: str(d["package_name"]), type: str(d["type"]), downloadURL: url)
            }
            for v in d.values { if let p = findPlugin(v, model: model) { return p } }
        } else if let arr = any as? [Any] {
            for v in arr { if let p = findPlugin(v, model: model) { return p } }
        }
        return nil
    }
}
