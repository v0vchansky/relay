import Foundation
import SystemConfiguration

enum VPNState: Equatable {
    case off, connecting, on, stopping
    var active: Bool { self == .on || self == .connecting }
    var busy: Bool { self == .connecting || self == .stopping }
    var text: String {
        switch self {
        case .off: return "VPN выключен"
        case .connecting: return "Подключение…"
        case .on: return "VPN включён"
        case .stopping: return "Отключение…"
        }
    }
}

@MainActor
final class VPNEngine {
    private var process: Process?
    private var input: FileHandle?
    var onState: ((VPNState, String?) -> Void)?

    static func physicalInterface() throws -> String {
        for family in ["IPv4","IPv6"] {
            let key = "State:/Network/Global/\(family)" as CFString
            if let link = SCDynamicStoreCopyValue(nil, key) as? [String:Any],
               let name = link["PrimaryInterface"] as? String {
                guard !name.hasPrefix("utun"), !name.hasPrefix("ppp"), !name.hasPrefix("ipsec"),
                      name != "lo0", if_nametoindex(name) != 0 else {
                    throw Problem("Отключите другой VPN перед подключением Relay.")
                }
                return name
            }
        }
        throw Problem("Не удалось определить сетевой интерфейс. Проверьте подключение.")
    }

    func start(_ profile: Profile, interface: String) throws {
        var config = try profile.configuration(vpn: true, interface: interface)
        guard config.count < 32_768 else { throw Problem("Слишком большой профиль VPN.") }
        config.append(10)
        if process == nil {
            guard let url = Bundle.main.url(forAuxiliaryExecutable: "relay-vpn") else {
                throw Problem("В сборке отсутствует компонент VPN.")
            }
            let child = Process()
            let writer = Pipe(), reader = Pipe()
            child.executableURL = url
            child.standardInput = writer
            child.standardOutput = reader
            child.standardError = FileHandle.nullDevice
            child.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
            try child.run()
            input = writer.fileHandleForWriting
            _ = fcntl(writer.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            process = child
            Task { [weak self] in
                var failure: String?
                do {
                    for try await line in reader.fileHandleForReading.bytes.lines {
                        guard let self, self.process === child else { return }
                        if line == "ready" {
                            if self.input != nil { self.onState?(.on, nil) }
                        } else { failure = Self.failure(line) }
                    }
                } catch { failure = Self.failure("engine") }
                guard let self, self.process === child else { return }
                let stopped = self.input == nil
                self.input = nil
                self.process = nil
                self.onState?(.off, stopped ? nil : failure ?? "Соединение VPN прервано.")
            }
        }
        guard let input else { throw Problem("Дождитесь отключения VPN.") }
        onState?(.connecting, nil)
        do { try input.write(contentsOf: config) }
        catch { stop(); throw Problem("Не удалось передать профиль VPN.") }
    }

    func stop() {
        guard let input else { return }
        self.input = nil
        onState?(.stopping, nil)
        try? input.close()
    }

    private static func failure(_ code: String) -> String {
        switch code {
        case "resolution": return "Не удалось определить адрес VPN-сервера."
        case "authorization": return "Нет разрешения на VPN. Подтвердите запрос macOS при подключении."
        case "routes": return "Не удалось настроить маршруты или DNS. Проверьте другие VPN."
        case "interface", "helper": return "Не удалось создать сетевой интерфейс VPN."
        default: return "VPN остановлен. Попробуйте другой сервер."
        }
    }
}
