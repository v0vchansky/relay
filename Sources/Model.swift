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
    @Published var mode = Mode.proxy
    @Published private(set) var vpnState = VPNState.off
    private let vpn = VPNEngine()
    private var physicalLink: String?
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
        vpn.onState = { [weak self] state, error in
            guard let self else { return }
            self.vpnState = state
            if state == .off {
                self.physicalLink = nil
                if self.enabled { self.power(true) }
            }
            if let error { self.message = error }
        }
        engine.onExit = { [weak self] in
            self?.enabled = false
            self?.defaults.set(false, forKey: "enabled")
            self?.message = "Xray остановился. Обновите подписку или выберите другой сервер."
        }
        do {
            library = try Store.load()
            library.repair()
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
                try engine.start(profile, interface: physicalLink)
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

    func toggleVPN(_ value: Bool) {
        guard !vpnState.busy else { return }
        message = nil
        guard value, let profile = library.profile(.vpn) else { vpn.stop(); return }
        do {
            let link = try VPNEngine.physicalInterface()
            if physicalLink != link {
                physicalLink = link
                if enabled, let proxy = library.profile { try engine.start(proxy, interface: link) }
            }
            try vpn.start(profile, interface: link)
        } catch {
            if vpnState.active { vpn.stop() }
            else {
                physicalLink = nil
                if enabled { power(true) }
            }
            message = (error as? Problem)?.errorDescription ?? "Не удалось запустить VPN."
        }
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
        shutdown()
        NSApp.terminate(nil)
    }

    func shutdown() {
        vpn.onState = nil
        vpn.stop()
        engine.stop()
    }

    @discardableResult
    private func commit(_ next: Library) -> Bool {
        do { try Store.save(next) }
        catch {
            message = "Не удалось сохранить подписки. Проверьте доступ к связке ключей."
            return false
        }
        let changed = next.profile?.outbound != library.profile?.outbound
        let vpnChanged = next.profile(.vpn)?.outbound != library.profile(.vpn)?.outbound
        let removedProxy = library.selected != nil && !next.subscriptions.contains { $0.id == library.selected }
        let removedVPN = library.vpnSelected != nil && !next.subscriptions.contains { $0.id == library.vpnSelected }
        library = next
        message = nil
        if enabled && (changed || removedProxy) { power(!removedProxy && next.profile != nil) }
        if vpnState.active && (vpnChanged || removedVPN) { toggleVPN(!removedVPN && next.profile(.vpn) != nil) }
        return true
    }

    func select(_ subscription: Subscription) {
        guard library.current(mode)?.id != subscription.id else { return }
        var next = library
        next.choose(subscription, for: mode)
        commit(next)
    }

    func select(_ profile: Profile) {
        var next = library
        if mode == .proxy { next.server = profile.name } else { next.vpnServer = profile.name }
        commit(next)
    }

    func remove() {
        var next = library
        guard let id = library.current(mode)?.id else { return }
        next.remove(id)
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
            next.update(item, for: mode)
            if !refresh { next.choose(item, for: mode) }
            if commit(next) { adding = false }
        } catch {
            message = (error as? Problem)?.errorDescription ?? "Не удалось загрузить подписку. Проверьте подключение."
        }
    }
}
