import Foundation

@main
struct Checks {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Problem(message) }
    }

    static func validate(_ profile: Profile, binary: URL, vpn: Bool = false, interface: String? = nil) throws {
        let child = Process()
        child.executableURL = binary
        child.arguments = ["run", "-test", "-format", "json", "-c", "stdin:"]
        let pipe = Pipe()
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        try pipe.fileHandleForWriting.write(contentsOf: profile.configuration(vpn: vpn, interface: interface))
        try pipe.fileHandleForWriting.close()
        child.waitUntilExit()
        try check(child.terminationStatus == 0, "Xray rejected a generated configuration")
    }

    @MainActor static func main() throws {
        let launch = ChatGPT.configuration()
        try check(!launch.createsNewApplicationInstance && launch.activates, "Unexpected launch mode")
        try check(launch.environment == [
            "HTTP_PROXY": endpoint, "HTTPS_PROXY": endpoint,
            "NO_PROXY": "localhost,127.0.0.1,::1", "NODE_USE_ENV_PROXY": "1"
        ], "Proxy environment mismatch")
        try check(launch.arguments == [
            "--proxy-server=\(endpoint)", "--proxy-bypass-list=localhost;127.0.0.1;[::1]"
        ], "Desktop proxy arguments mismatch")
        let args = CommandLine.arguments
        let binary = URL(fileURLWithPath: args[1])
        if args.count > 2 && args[2] == "check-import" {
            let profiles = try Importer.parse(FileHandle.standardInput.readDataToEndOfFile())
            var rejected = [Int]()
            for (i, p) in profiles.enumerated() {
                do { try validate(p, binary: binary) } catch { rejected.append(i) }
            }
            print("Imported: \(profiles.count), rejected indexes: \(rejected)")
            if !rejected.isEmpty { exit(1) }
            return
        }
        let source = #"""
        {"remarks":"Test","inbounds":[{"listen":"0.0.0.0"}],"outbounds":[
          {"protocol":"freedom"},
          {"protocol":"vless","tag":"node","settings":{"vnext":[{"address":"example.org","port":443,
            "users":[{"id":"40000000-0000-4000-8000-000000000001","encryption":"none"}]}]},
           "streamSettings":{"security":"tls","network":"tcp","tlsSettings":{"serverName":"example.org","keyLogFile":"unsafe"}}}
        ],"api":{"tag":"unsafe"},"routing":{"rules":[]}}
        """#
        let profiles = try Importer.parse(Data("[\(source),\(source)]".utf8))
        try check(profiles.map(\.name) == ["Test","Test · 2"], "Name collision")
        let profile = profiles[0]
        let config = String(decoding: try profile.configuration(), as: UTF8.self)
        for key in ["unsafe", "freedom", "0.0.0.0", "routing", "api"] {
            try check(!config.contains(key), "Unexpected provider setting")
        }
        try check(config.contains("127.0.0.1") && config.contains("2080"), "Loopback bind")
        for bad in ["{}", "[]", "garbage", source.replacingOccurrences(of: "vless", with: "unknown"),
                    source.replacingOccurrences(of: "\"keyLogFile\":\"unsafe\"", with: "\"allowInsecure\":true")] {
            try check((try? Importer.parse(Data(bad.utf8))) == nil, "Malformed subscription accepted")
        }
        try check((try? Importer.url("http://example.org")) == nil, "HTTP link accepted")
        let link = try Importer.url("https://example.org/demo")
        var library = Library()
        var sub = Subscription(id: UUID(), url: link, title: "Test", profiles: profiles)
        library.update(sub)
        library.server = profiles[1].name
        library.update(sub)
        try check(library.profile?.name == profiles[1].name, "Selection lost")
        sub.profiles.removeLast()
        library.update(sub)
        try check(library.profile?.name == profile.name, "Removed selection not reset")
        let old = try JSONEncoder().encode(library)
        var oldJSON = try JSONSerialization.jsonObject(with: old) as! Object
        oldJSON.removeValue(forKey: "vpnSelected")
        oldJSON.removeValue(forKey: "vpnServer")
        var restored = try JSONDecoder().decode(Library.self, from: JSONSerialization.data(withJSONObject: oldJSON))
        restored.repair()
        try check(restored.profile(.vpn)?.id == profile.id, "Migration from pre-VPN library failed")
        let extra = Subscription(id: UUID(), url: link, title: "Extra", profiles: profiles)
        restored.update(extra, for: .vpn)
        restored.vpnServer = profiles[1].name
        try check(restored.current?.id == sub.id && restored.current(.vpn)?.id == extra.id, "Selections coupled")
        restored.update(sub)
        try check(restored.profile(.vpn)?.id == profiles[1].id && restored.profile?.id == profile.id, "Refresh changed other tab")
        restored.remove(extra.id)
        try check(restored.current(.vpn)?.id == sub.id, "Stale VPN selection")
        restored.remove(sub.id)
        try check(restored.profile(.vpn) == nil && restored.profile == nil, "Stale profile")
        let tunnel = String(decoding: try profile.configuration(vpn: true, interface: "en0"), as: UTF8.self)
        let bound = String(decoding: try profile.configuration(interface: "en0"), as: UTF8.self)
        try check(tunnel.contains("autoOutboundsInterface") && tunnel.contains("tun") && !tunnel.contains("2080"), "VPN config")
        try check(bound.contains("en0") && bound.contains("2080") && !bound.contains("tun"), "Proxy binding")
        try check((try? profile.configuration(vpn: true)) == nil, "VPN without an interface")
        try validate(profile, binary: binary, vpn: true, interface: "en0")
        try validate(profile, binary: binary, interface: "en0")
        try validate(profile, binary: binary)
        if args.contains("--socket") {
            let engine = Engine()
            try engine.start(profile, executable: binary)
            defer { engine.stop() }
            usleep(350000)
            try check(engine.running, "Engine did not start")
            let other = Engine()
            defer { other.stop() }
            try check((try? other.start(profile, executable: binary)) == nil, "Duplicate bind")
            engine.stop()
            try engine.start(profile, executable: binary)
            usleep(350000)
            try check(engine.running, "Restart failed")
        }
        print("Relay checks passed")
    }
}
