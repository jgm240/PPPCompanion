import Foundation
import XCTest
@testable import PPPCompanionCore

/// A pretend Xiaomi: QR sign-in, then signed and encrypted device calls.
final class FakeXiaomi: CloudHTTP {
    var cookies = [String: String]()
    var polls = 0
    var paths = [String]()
    var badSignatures = 0
    let ssecurity = Data((0..<16).map { UInt8($0) }).base64EncodedString()
    var homesPerServer = ["de": [["id": 111]], "cn": [[String: Any]]()]

    func cookie(_ name: String) -> String? { cookies[name] }
    func addCookies(_ list: [HTTPCookie]) { for c in list { cookies[c.name] = c.value } }

    func query(_ url: URL) -> [String: String] {
        var out = [String: String]()
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? [] {
            out[item.name] = (item.value ?? "").replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        return out
    }

    func reply(_ url: URL, _ status: Int, _ body: String) -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func data(for r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = r.url!
        let q = query(url)
        paths.append(url.host! + url.path)
        switch (url.host!, url.path) {
        case ("account.xiaomi.com", "/longPolling/loginUrl"):
            precondition(q["qs"] == "%3Fsid%3Dxiaomiio%26_json%3Dtrue" && q["sid"] == "xiaomiio")
            return reply(url, 200, #"&&&START&&&{"qr":"https://account.xiaomi.com/qr.png","loginUrl":"https://account.xiaomi.com/login?x=1","lp":"https://lp.account.xiaomi.com/poll?t=1","timeout":300}"#)
        case ("lp.account.xiaomi.com", "/poll"):
            polls += 1
            if polls == 1 { throw URLError(.timedOut) }
            return reply(url, 200, #"&&&START&&&{"userId":123456,"ssecurity":"\#(ssecurity)","location":"https://sts.api.io.mi.com/sts?x=1"}"#)
        case ("account.xiaomi.com", "/pass/serviceLogin"):
            precondition(q["_json"] == "true")
            // signed in on the page: the pass token turns into ssecurity and a location
            if cookies["passToken"] == "pt-1" && cookies["sdkVersion"] != nil {
                return reply(url, 200, #"&&&START&&&{"code":0,"ssecurity":"\#(ssecurity)","location":"https://sts.api.io.mi.com/sts?x=2"}"#)
            }
            return reply(url, 200, #"&&&START&&&{"_sign":"abc","code":70016}"#)
        case ("sts.api.io.mi.com", "/sts"):
            cookies["serviceToken"] = "svc-token"
            return reply(url, 200, "ok")
        default:
            return api(r, url, q)
        }
    }

    func api(_ r: URLRequest, _ url: URL, _ q: [String: String]) -> (Data, HTTPURLResponse) {
        precondition(r.httpMethod == "POST" && r.value(forHTTPHeaderField: "MIOT-ENCRYPT-ALGORITHM") == "ENCRYPT-RC4")
        precondition(r.value(forHTTPHeaderField: "Cookie")!.contains("serviceToken=svc-token"))
        let server = url.host!.hasPrefix("api.") ? "cn" : String(url.host!.split(separator: ".")[0])
        let path = url.path.replacingOccurrences(of: "/app/", with: "/")
        let sn = CloudCrypto.signedNonce(ssecurity: q["ssecurity"]!, nonce: q["_nonce"]!)
        let encrypted = [("data", q["data"]!), ("rc4_hash__", q["rc4_hash__"]!)]
        guard CloudCrypto.signature(method: "POST", path: path, params: encrypted, signedNonce: sn) == q["signature"] else {
            badSignatures += 1
            return reply(url, 401, "bad signature")
        }
        let data = String(decoding: CloudCrypto.decrypt(sn, q["data"]!)!, as: UTF8.self)
        let body: Any
        switch path {
        case "/v2/homeroom/gethome":
            guard let homes = homesPerServer[server] else { return reply(url, 500, "no such region") }
            body = ["result": ["homelist": homes]]
        case "/v2/user/get_device_cnt":
            body = ["result": ["share": ["share_family": server == "de" ? [["home_id": 222, "home_owner": 999]] : []]]]
        case "/v2/home/home_device_list":
            let j = try! JSONSerialization.jsonObject(with: Data(data.utf8)) as! [String: Any]
            let home = (j["home_id"] as! NSNumber).intValue
            body = ["result": ["device_info": home == 111
                ? [["did": "1001", "name": "Mi Portable Photo Printer", "model": "hannto.printer.basil", "token": "00112233445566778899aabb", "mac": "f0:13:c1:3f:63:94", "localip": ""],
                   ["did": "1002", "name": "Lamp", "model": "yeelink.light.color1", "token": "ffeeddccbbaa99887766554433221100", "mac": "aa:bb:cc:dd:ee:ff", "localip": "192.168.1.9"]]
                : [["did": "1003", "name": "Friend's plug", "model": "chuangmi.plug.v3", "token": "abab", "mac": "", "localip": ""]]]]
        default:
            return reply(url, 404, "")
        }
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        return reply(url, 200, CloudCrypto.encrypt(sn, json))
    }
}

final class XiaomiCloudTests: XCTestCase {
    func testSigningMatchesTheReference() {
        // reference values worked out independently in Python
        let ssecurity = "AAECAwQFBgcICQoLDA0ODw=="
        let nonce = CloudCrypto.nonce(random: [1, 2, 3, 4, 5, 6, 7, 8], date: Date(timeIntervalSince1970: 29_000_000 * 60))
        XCTAssertEqual(nonce, "AQIDBAUGBwgBuoFA")
        let sn = CloudCrypto.signedNonce(ssecurity: ssecurity, nonce: nonce)
        XCTAssertEqual(sn, "OvTYd+kPHbQ1ydSQk+BfzPRIb6HFRVhbboouPVPgNro=")
        let p = CloudCrypto.params(path: "/v2/homeroom/gethome",
                                   data: #"{"fg": true, "fetch_share": true, "fetch_share_dev": true, "limit": 300, "app_ver": 7}"#,
                                   signedNonce: sn, nonce: nonce, ssecurity: ssecurity)
        XCTAssertEqual(p.map(\.0), ["data", "rc4_hash__", "signature", "ssecurity", "_nonce"])
        XCTAssertEqual(p[0].1, "JERhWLj8wPoRBqlZ6Pq5Lm7jax5tkBhjUyi4hjx1plNx2Y+RqiK6efVSaHfWHuEOSl57WlKEsRNosoSrIzfN6SJGjJvr9idFO613GaC6iVVSYO+xTug=")
        XCTAssertEqual(p[1].1, "KwhvVOypsP5WQPslgKKUO3XpMXQvyzZrbkvbmw==")
        XCTAssertEqual(p[2].1, "XjluzwjvO+8sYR46b+mRRiUxwEs=")
        XCTAssertEqual(String(decoding: CloudCrypto.decrypt(sn, p[0].1)!, as: UTF8.self).prefix(7), #"{"fg": "#)
    }

    func testEncodesQueriesLikePython() {
        XCTAssertEqual(formEncode([("qs", "%3Fsid%3Dx"), ("a b", "c+d/e=")]), "qs=%253Fsid%253Dx&a+b=c%2Bd%2Fe%3D")
        XCTAssertEqual(XiaomiCloud.baseURL("cn"), "https://api.io.mi.com/app")
        XCTAssertEqual(XiaomiCloud.baseURL("de"), "https://de.api.io.mi.com/app")
        XCTAssertTrue(XiaomiCloud.makeAgent().hasSuffix(" APP/com.xiaomi.mihome APPV/10.5.201"))
        XCTAssertEqual(try loginJSON(Data(#"&&&START&&&{"a":1}"#.utf8))["a"] as? Int, 1)
    }

    func testSignsInWithAQRCodeAndFindsThePrinter() async throws {
        let fake = FakeXiaomi()
        let cloud = XiaomiCloud(http: fake)
        let qr = try await cloud.startQRLogin()
        XCTAssertEqual(qr.loginURL, "https://account.xiaomi.com/login?x=1")
        let session = try await cloud.finishQRLogin(qr)
        XCTAssertEqual(fake.polls, 2, "a long poll that times out is retried")
        XCTAssertEqual(session.userID, "123456")
        XCTAssertEqual(session.serviceToken, "svc-token")

        let devices = try await cloud.devices(session, servers: ["cn", "de", "us"])
        XCTAssertEqual(fake.badSignatures, 0)
        XCTAssertEqual(devices.map(\.did), ["1001", "1002", "1003"], "own and shared homes; a failing region is skipped")
        let printer = try XCTUnwrap(devices.first(where: \.isPhotoPrinter))
        XCTAssertEqual(printer.token, "00112233445566778899aabb")
        XCTAssertEqual(printer.mac, "F0:13:C1:3F:63:94")
        XCTAssertEqual(printer.server, "de")
    }

    func testSignsInWithTheLoginPagesCookies() async throws {
        let cookie = { (n: String, v: String) in HTTPCookie(properties: [.domain: ".account.xiaomi.com", .path: "/", .name: n, .value: v])! }
        XCTAssertFalse(XiaomiCloud.signedIn([cookie("deviceId", "x")]))
        let page = [cookie("passToken", "pt-1"), cookie("userId", "777"), cookie("deviceId", "x")]
        XCTAssertTrue(XiaomiCloud.signedIn(page))
        let fake = FakeXiaomi()
        let session = try await XiaomiCloud(http: fake).finishWebLogin(cookies: page)
        XCTAssertEqual(session.userID, "777", "taken from the page's cookie when the reply has none")
        XCTAssertEqual(session.serviceToken, "svc-token")
        let devices = try await XiaomiCloud(http: fake).devices(session, servers: ["de"])
        XCTAssertTrue(devices.contains(where: \.isPhotoPrinter))

        do {
            _ = try await XiaomiCloud(http: FakeXiaomi()).finishWebLogin(cookies: [cookie("deviceId", "x")])
            XCTFail("not signed in")
        } catch {
            // the message carries Xiaomi's own reason
            XCTAssertTrue(error.localizedDescription.contains("code 70016"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("signed out"), error.localizedDescription)
        }
    }

    func testUsesThePagesOwnReplyAndServiceToken() async throws {
        let cookie = { (n: String, d: String, v: String) in HTTPCookie(properties: [.domain: d, .path: "/", .name: n, .value: v])! }
        let fake = FakeXiaomi()
        let page = [cookie("passToken", ".account.xiaomi.com", "other"), cookie("userId", ".xiaomi.com", "555"),
                    cookie("serviceToken", ".sts.api.io.mi.com", "svc-token")]
        let reply = #"&&&START&&&{"code":0,"ssecurity":"\#(fake.ssecurity)","location":"https://sts.api.io.mi.com/sts?x=3"}"#
        var lines = [String]()
        let session = try await XiaomiCloud(http: fake).finishWebLogin(cookies: page, captured: ["{\"unrelated\":1}", reply]) { lines.append($0) }
        XCTAssertEqual(session.userID, "555")
        XCTAssertEqual(session.serviceToken, "svc-token")
        XCTAssertFalse(fake.paths.contains { $0.contains("serviceLogin") }, "no second sign-in needed")
        XCTAssertTrue(lines.contains { $0.contains("page's own reply") })
        let log = lines.joined(separator: "\n")
        XCTAssertFalse(log.contains("svc-token") || log.contains("other") || log.contains(fake.ssecurity), "the log never holds secrets")
        let devices = try await XiaomiCloud(http: fake).devices(session, servers: ["de"])
        XCTAssertTrue(devices.contains(where: \.isPhotoPrinter))
    }

    func testFindsThePluginDownloadURLInANestedReply() {
        let reply: [String: Any] = ["result": ["backup_info": [
            ["package_name": "com.hannto.basil.android", "type": "MPK", "download_url": "https://cdn/com.hannto.basil.android_1.2.3.zip?x=1"],
        ]]]
        let p = XiaomiCloud.findPlugin(reply, model: "hannto.printer.basil")
        XCTAssertEqual(p?.packageName, "com.hannto.basil.android")
        XCTAssertEqual(p?.type, "MPK")
        XCTAssertTrue(p?.downloadURL.hasSuffix(".zip?x=1") == true)
        XCTAssertNil(XiaomiCloud.findPlugin(["result": ["backup_info": [[String: Any]]()]], model: "x"))
    }

    func testSaysSoWhenEveryRegionFails() async {
        let fake = FakeXiaomi()
        fake.homesPerServer = [:]
        let cloud = XiaomiCloud(http: fake)
        do {
            _ = try await cloud.devices(CloudSession(userID: "1", ssecurity: fake.ssecurity, serviceToken: "svc-token"), servers: ["de", "us"])
            XCTFail("should fail")
        } catch let CloudError.noDevices(problems) {
            XCTAssertEqual(problems.count, 2)
        } catch {
            XCTFail("\(error)")
        }
    }
}
