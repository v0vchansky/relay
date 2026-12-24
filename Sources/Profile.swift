import Foundation

let port = 2080
let endpoint = "http://127.0.0.1:\(port)"
typealias Object = [String: Any]

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Profile: Codable, Identifiable {
    var name: String
    var outbound: Data
    var id: String { name }

    func configuration(vpn: Bool = false, interface: String? = nil) throws -> Data {
        guard var output = try JSONSerialization.jsonObject(with: outbound) as? Object,
              var transport = output["streamSettings"] as? Object else { throw Problem("Ошибка профиля.") }
        let input: Object
        if vpn {
            guard let interface, !interface.isEmpty else { throw Problem("Нет сетевого подключения.") }
            let settings: Object = ["mtu": 1400, "autoOutboundsInterface": interface]
            input = ["protocol":"tun", "settings":settings]
        } else {
            if let interface {
                // Keep the local proxy's own server connection outside the system tunnel.
                transport["sockopt"] = ["interface":interface]
                output["streamSettings"] = transport
            }
            input = ["protocol":"http", "listen":"127.0.0.1", "port":port, "settings":Object()]
        }
        let config: Object = ["log":["loglevel":"none"], "inbounds":[input], "outbounds":[output]]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    }
}

enum Mode: String, CaseIterable { case proxy = "Прокси", vpn = "VPN" }

struct Subscription: Codable, Identifiable {
    let id: UUID
    let url: URL
    var title: String
    var profiles: [Profile]
}

struct Library: Codable {
    var subscriptions = [Subscription]()
    var selected: UUID?
    var server: String?
    // Optional for compatibility with the encrypted library created by 0.1/0.2.
    var vpnSelected: UUID?
    var vpnServer: String?
    var current: Subscription? { current(.proxy) }
    var profile: Profile? { profile(.proxy) }

    func current(_ mode: Mode) -> Subscription? {
        let id = mode == .proxy ? selected : vpnSelected
        return subscriptions.first { $0.id == id }
    }

    func profile(_ mode: Mode) -> Profile? {
        let label = mode == .proxy ? server : vpnServer
        return current(mode)?.profiles.first { $0.name == label }
    }

    mutating func choose(_ item: Subscription, for mode: Mode = .proxy) {
        if mode == .proxy { selected = item.id; server = item.profiles.first?.name }
        else { vpnSelected = item.id; vpnServer = item.profiles.first?.name }
    }

    mutating func repair() {
        for mode in Mode.allCases where profile(mode) == nil {
            if let item = current(mode) ?? current(.proxy) ?? subscriptions.first {
                choose(item, for: mode)
                if mode == .vpn && item.id == selected { vpnServer = server }
            } else if mode == .vpn { vpnSelected = nil; vpnServer = nil }
            else { selected = nil; server = nil }
        }
    }

    mutating func update(_ subscription: Subscription, for mode: Mode = .proxy) {
        if let index = subscriptions.firstIndex(where: { $0.id == subscription.id }) {
            subscriptions[index] = subscription
        } else {
            subscriptions.append(subscription)
            choose(subscription, for: mode)
        }
        repair()
    }

    mutating func remove(_ id: UUID) {
        subscriptions.removeAll { $0.id == id }
        repair()
    }
}

enum Importer {
    static let maxSize = 4 * 1024 * 1024

    static func url(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            throw Problem("Вставьте HTTPS-ссылку на подписку.")
        }
        return url
    }

    static func parse(_ data: Data) throws -> [Profile] {
        guard data.count <= maxSize else { throw Problem("Подписка больше 4 МБ.") }
        let doc = try? JSONSerialization.jsonObject(with: data)
        let rows = doc as? [Object] ?? (doc as? Object).map { [$0] } ?? []
        var names = Set<String>()
        var result = [Profile]()
        for row in rows {
            guard let raw = (row["outbounds"] as? [Object])?.first(where: { $0["protocol"] as? String == "vless" }),
                  let outbound = clean(raw) else { continue }
            let title = (row["remarks"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let base = title.isEmpty ? "Сервер \(result.count + 1)" : String(title.prefix(120))
            var label = base
            var n = 1
            while !names.insert(label).inserted { n += 1; label = "\(base) · \(n)" }
            let bytes = try JSONSerialization.data(withJSONObject: outbound, options: [.sortedKeys])
            result.append(Profile(name: label, outbound: bytes))
        }
        guard !result.isEmpty else {
            throw Problem("Нет подходящих серверов. Нужна JSON-подписка Xray с VLESS и TLS или REALITY.")
        }
        return result
    }

    // Rebuild a single outbound. Never run the provider's listeners, routing or API.
    private static func clean(_ raw: Object) -> Object? {
        guard raw["proxySettings"] == nil, let settings = raw["settings"] as? Object,
              let node = (settings["vnext"] as? [Object])?.first,
              let host = node["address"] as? String, !host.isEmpty, !host.contains("/"),
              let number = node["port"] as? Int, (1...65535).contains(number),
              let account = (node["users"] as? [Object])?.first,
              let id = account["id"] as? String, !id.isEmpty,
              let stream = raw["streamSettings"] as? Object,
              (stream["sockopt"] as? Object)?["dialerProxy"] == nil,
              let network = stream["network"] as? String, ["tcp","raw","ws","xhttp"].contains(network),
              let security = stream["security"] as? String, ["reality","tls"].contains(security),
              let secure = stream[security + "Settings"] as? Object,
              secure["allowInsecure"] as? Bool != true else { return nil }

        let user = account.subset(["id", "encryption", "flow"])
        let peer: Object = ["address": host, "port": number, "users": [user]]
        var transport: Object = ["network": network, "security": security]
        transport[security + "Settings"] = secure.subset([
            "serverName","fingerprint","alpn","publicKey","password","shortId","spiderX",
            "verifyPeerCertByName","pinnedPeerCertSha256","mldsa65Verify"
        ])
        if network == "ws", let ws = stream["wsSettings"] as? Object {
            var clean = ws.subset(["path","host","heartbeatPeriod"])
            clean["headers"] = (ws["headers"] as? Object)?.subset(["Host","host"])
            transport["wsSettings"] = clean
        }
        if network == "xhttp", let http = stream["xhttpSettings"] as? Object {
            var clean = http.subset(["mode","host","path"])
            clean["extra"] = (http["extra"] as? Object)?.subset([
                "xPaddingKey","uplinkDataKey","xPaddingBytes","xPaddingMethod","uplinkHTTPMethod",
                "xPaddingObfsMode","xPaddingPlacement","scMaxEachPostBytes","uplinkDataPlacement",
                "scMinPostsIntervalMs"
            ])
            transport["xhttpSettings"] = clean
        }
        if let mask = stream["finalmask"] as? Object,
           let tcp = mask["tcp"] as? [Object], let fragment = tcp.first,
           fragment["type"] as? String == "fragment", let fields = fragment["settings"] as? Object {
            let part: Object = ["type":"fragment","settings":fields.subset(["delay","length","packets","maxSplit"])]
            transport["finalmask"] = ["tcp": [part]]
        }
        return ["protocol":"vless", "settings":["vnext":[peer]], "streamSettings":transport]
    }
}

private extension Dictionary where Key == String, Value == Any {
    func subset(_ keys: [String]) -> Object { filter { keys.contains($0.key) } }
}
