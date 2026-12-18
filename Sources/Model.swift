import SwiftUI
import ServiceManagement

private final class HTTPSOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}

@MainActor
final class Model: ObservableObject {
    @Published var library = Library()
    @Published var enabled = false
    @Published var busy = false
    @Published private(set) var openingChatGPT = false
    @Published var message: String?
    @Published var login = false
    @Published var locked = false
    @Published var adding = false
    private let engine = Engine()
    private let defaults = UserDefaults.standard

    init() {
        engine.onExit = { [weak self] in
            self?.enabled = false
            self?.defaults.set(false, forKey: "enabled")
            self?.message = "Xray остановился. Обновите подписку или выберите другой сервер."
        }
        do {
            library = try Store.load()
        } catch {
            locked = true
            message = "Подписки не открылись. Проверьте связку ключей и перезапустите Relay."
            return
        }
        if !defaults.bool(forKey: "loginConfigured") {
            setLogin(true)
        } else { login = SMAppService.mainApp.status == .enabled }
        if defaults.bool(forKey: "enabled") && library.profile != nil { power(true) }
    }

    func setLogin(_ value: Bool) {
        let service = SMAppService.mainApp
        do {
            if value && service.status != .enabled { try service.register() }
            if !value { try service.unregister() }
            defaults.set(true, forKey: "loginConfigured")
            if service.status == .requiresApproval {
                message = "Разрешите автозапуск Relay в системных настройках macOS."
            }
        } catch { message = "Установите Relay в «Программы» и проверьте объекты входа macOS." }
        login = service.status == .enabled
    }

    func power(_ value: Bool) {
        message = nil
        if value, let profile = library.profile {
            do {
                try engine.start(profile)
                enabled = true
            } catch {
                enabled = false
                message = (error as? Problem)?.errorDescription ?? "Не удалось запустить Xray."
            }
        } else {
            engine.stop()
            enabled = false
        }
        defaults.set(enabled, forKey: "enabled")
    }

    func openChatGPT() async {
        guard !openingChatGPT, enabled, engine.running else { return }
        openingChatGPT = true
        defer { openingChatGPT = false }
        message = nil
        do { try await ChatGPT.open() }
        catch {
            message = (error as? Problem)?.errorDescription ?? "Не удалось открыть ChatGPT. Проверьте установку приложения."
        }
    }

    func quit() {
        engine.stop()
        NSApp.terminate(nil)
    }

    func shutdown() { engine.stop() }

    @discardableResult
    private func commit(_ next: Library) -> Bool {
        do { try Store.save(next) }
        catch {
            message = "Не удалось сохранить подписки. Проверьте доступ к связке ключей."
            return false
        }
        let changed = next.profile?.outbound != library.profile?.outbound
        library = next
        message = nil
        if enabled && changed { power(next.profile != nil) }
        return true
    }

    func select(_ subscription: Subscription) {
        guard library.selected != subscription.id else { return }
        var next = library
        next.choose(subscription)
        commit(next)
    }

    func select(_ profile: Profile) {
        var next = library
        next.server = profile.name
        commit(next)
    }

    func remove() {
        var next = library
        next.subscriptions.removeAll { $0.id == library.selected }
        next.selected = nil
        next.server = nil
        if let first = next.subscriptions.first { next.choose(first) }
        if enabled { power(false) }
        commit(next)
    }

    func fetch(link: String, title: String, refresh: Bool = false) async {
        guard !busy && !locked else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let url = try Importer.url(link)
            let previous = library.subscriptions.first { $0.url == url }
            let settings = URLSessionConfiguration.ephemeral
            settings.timeoutIntervalForRequest = 18
            settings.timeoutIntervalForResource = 30
            settings.httpCookieStorage = nil
            settings.urlCredentialStorage = nil
            let session = URLSession(configuration: settings, delegate: HTTPSOnly(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: url)
            request.setValue("Relay/1.0", forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw Problem("Провайдер отклонил запрос. Проверьте ссылку и срок подписки.")
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Importer.maxSize else { throw Problem("Подписка больше 4 МБ.") }
                data.append(byte)
            }
            let profiles = try Importer.parse(data)
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let item = Subscription(id: previous?.id ?? UUID(), url: url,
                title: name.isEmpty ? previous?.title ?? url.host ?? "Подписка" : String(name.prefix(60)),
                profiles: profiles)
            var next = library
            next.update(item)
            if !refresh { next.choose(item) }
            if commit(next) { adding = false }
        } catch {
            message = (error as? Problem)?.errorDescription ?? "Не удалось загрузить подписку. Проверьте подключение."
        }
    }
}
