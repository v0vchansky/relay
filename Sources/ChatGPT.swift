import AppKit

@MainActor
enum ChatGPT {
    static func configuration() -> NSWorkspace.OpenConfiguration {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = false
        config.activates = true
        config.environment = [
            "HTTP_PROXY": endpoint,
            "HTTPS_PROXY": endpoint,
            "NO_PROXY": "localhost,127.0.0.1,::1",
            "NODE_USE_ENV_PROXY": "1"
        ]
        config.arguments = [
            "--proxy-server=\(endpoint)",
            "--proxy-bypass-list=localhost;127.0.0.1;[::1]"
        ]
        return config
    }

    static func open() async throws {
        let locations = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        let candidates = locations.map { $0.appendingPathComponent("ChatGPT.app") }
        guard let url = candidates.first(where: {
            guard let id = Bundle(url: $0)?.bundleIdentifier else { return false }
            return ["com.openai.codex", "com.openai.chat"].contains(id)
        }) else {
            throw Problem("ChatGPT не найден. Установите его в папку «Программы».")
        }
        // Launch Services reuses an existing session without interrupting open chats.
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration()) { _, error in
                if let error { result.resume(throwing: error) }
                else { result.resume() }
            }
        }
    }
}
