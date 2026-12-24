import Foundation
import Darwin

@MainActor
final class Engine {
    private var child: Process?
    var onExit: (() -> Void)?
    var running: Bool { child?.isRunning == true }

    private func checkPort() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Problem("Не удалось создать сокет.") }
        defer { close(fd) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { throw Problem("Порт \(port) занят или недоступен. Освободите его и повторите попытку.") }
    }

    func start(_ profile: Profile, executable: URL? = nil, interface: String? = nil) throws {
        stop()
        try checkPort()
        let data = try profile.configuration(interface: interface)
        guard data.count < 65536 else { throw Problem("Слишком большой профиль сервера.") }
        let process = Process()
        process.executableURL = executable ?? Bundle.main.url(forAuxiliaryExecutable: "xray")
        guard process.executableURL != nil else { throw Problem("В сборке отсутствует Xray.") }
        process.arguments = ["run","-format","json","-c","stdin:"]
        process.environment = ["PATH":"/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.child === finished else { return }
                self.child = nil
                self.onExit?()
            }
        }
        try process.run()
        child = process
        do {
            try pipe.fileHandleForWriting.write(contentsOf: data)
            try pipe.fileHandleForWriting.close()
        } catch {
            stop()
            throw Problem("Не удалось передать профиль Xray.")
        }
    }

    func stop() {
        guard let process = child else { return }
        child = nil
        if process.isRunning {
            process.terminate()
            for _ in 0..<50 where process.isRunning { usleep(10000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
    }
}
