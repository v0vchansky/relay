import SwiftUI
import AppKit

@MainActor
final class Lifecycle: NSObject, NSApplicationDelegate {
    let model = Model()
    func applicationWillTerminate(_ notification: Notification) { model.shutdown() }
}

@main
struct Relay: App {
    @NSApplicationDelegateAdaptor(Lifecycle.self) private var lifecycle

    var body: some Scene {
        MenuBarExtra {
            Panel(model: lifecycle.model)
        } label: {
            Status(model: lifecycle.model)
                .accessibilityLabel("Relay")
        }
        .menuBarExtraStyle(.window)
    }
}

private struct Status: View {
    @ObservedObject var model: Model
    var body: some View {
        Image(systemName: model.vpnState.active ? "shield.lefthalf.filled" : (model.enabled ? "paperplane.circle.fill" : "paperplane"))
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    @State private var link = ""
    @State private var title = ""
    @State private var search = ""
    @State private var copied = false
    @State private var deleting = false
    @State private var refreshed = false

    private var isVPN: Bool { model.mode == .vpn }
    private var active: Bool { isVPN ? model.vpnState.active : model.enabled }
    private var current: Subscription? { model.library.current(model.mode) }
    private var selection: String? { model.library.profile(model.mode)?.name }
    private var profiles: [Profile] {
        current?.profiles.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Режим", selection: $model.mode) {
                ForEach(Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 16).padding(.top, 14)
            .disabled(model.busy || model.adding)
            .onChange(of: model.mode) { _, _ in
                search = ""; refreshed = false; model.message = nil
            }
            HStack(spacing: 10) {
                Image(systemName: isVPN ? "shield.fill" : "paperplane.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(LinearGradient(colors: [.teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Relay").font(.system(size: 16, weight: .semibold))
                    Text(isVPN ? model.vpnState.text : (model.enabled ? "Прокси включён" : "Прокси выключен"))
                        .font(.callout).foregroundStyle(active ? Color(nsColor: .systemTeal) : .secondary)
                }
                Spacer()
                if isVPN && model.vpnState.busy { ProgressView().controlSize(.small) }
                Toggle(model.mode.rawValue, isOn: Binding(get: { active }, set: { value in
                    if isVPN { model.toggleVPN(value) } else { model.power(value) }
                }))
                .labelsHidden().toggleStyle(.switch)
                .disabled(current == nil || (isVPN && (model.vpnState.busy || model.busy)))
            }.padding(16)
            if isVPN {
                VStack(alignment: .leading, spacing: 4) {
                    Label("VPN для всего Mac", systemImage: "desktopcomputer").font(.callout.weight(.medium))
                    Text("Прокси использует свой сервер. При включении VPN macOS запросит права администратора.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 16).padding(.bottom, 14)
            } else {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(endpoint, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    HStack {
                        Text(endpoint).font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }.padding(.horizontal, 11).frame(height: 32)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 16).padding(.bottom, 14).help("Скопировать адрес HTTP-прокси")
                if current != nil && !model.adding {
                    Button {
                        Task { await model.openChatGPT() }
                    } label: {
                        Label("Открыть ChatGPT", systemImage: "bubble.left.and.text.bubble.right")
                            .fontWeight(.medium)
                            .foregroundStyle(model.enabled ? Color.white : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(model.enabled ? Color.accentColor : Color.secondary.opacity(0.1),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.enabled || model.openingChatGPT)
                    .help(model.enabled
                          ? "Если ChatGPT запущен без прокси, сначала закройте его через ⌘Q."
                          : "Сначала включите прокси.")
                    .padding(.horizontal, 16).padding(.bottom, 14)
                }
            }
            Divider()
            if let error = model.message {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).padding(14)
            }
            if !model.locked {
                Group {
                    if model.adding || current == nil { form }
                    else if let subscription = current { browser(subscription) }
                }.disabled(model.vpnState.busy)
            }
            Divider()
            HStack {
                if !model.adding && current != nil {
                    Button {
                        link = ""; title = ""; model.message = nil; model.adding = true
                    } label: { Label("Добавить подписку", systemImage: "plus") }
                        .disabled(model.busy || model.vpnState.busy)
                }
                Spacer()
                Menu {
                    Toggle("Открывать при входе", isOn: Binding(get: { model.login }, set: model.setLogin))
                    if current != nil && !model.adding {
                        Button("Удалить подписку…", role: .destructive) { deleting = true }.disabled(model.busy || model.vpnState.busy)
                        Divider()
                    }
                    Button("Завершить Relay") { model.quit() }.keyboardShortcut("q")
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 16)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Меню Relay")
            }.buttonStyle(.plain).padding(.horizontal, 16).frame(height: 42)
        }
        .frame(width: 340)
        .onChange(of: model.adding) { _, adding in
            if !adding { link = ""; title = ""; search = "" }
        }
        .confirmationDialog("Удалить подписку «\(current?.title ?? "")» из обоих режимов?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { search = ""; model.remove() }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Новая подписка").font(.headline)
            SecureField("Ссылка https://…", text: $link)
            TextField("Название (необязательно)", text: $title)
            Text("Поддерживаются подписки Xray JSON с VLESS.").font(.caption).foregroundStyle(.secondary)
            HStack {
                if current != nil {
                    Button("Отмена") { model.message = nil; model.adding = false }
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Добавить") {
                    Task { await model.fetch(link: link, title: title); if !model.adding && current != nil { link = ""; title = "" } }
                }.keyboardShortcut(.defaultAction).disabled(link.isEmpty)
            }.padding(.top, 3)
        }.textFieldStyle(.roundedBorder).disabled(model.busy).padding(16)
    }

    private func browser(_ subscription: Subscription) -> some View {
        VStack(spacing: 8) {
            HStack {
                Menu {
                    ForEach(model.library.subscriptions) { item in
                        Button {
                            search = ""
                            model.select(item)
                        } label: {
                            if item.id == subscription.id { Label(item.title, systemImage: "checkmark") }
                            else { Text(item.title) }
                        }
                    }
                } label: { Text(subscription.title).font(.headline).lineLimit(1) }
                    .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                else {
                    Button {
                        Task {
                            await model.fetch(link: subscription.url.absoluteString, title: subscription.title, refresh: true)
                            refreshed = model.message == nil
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            refreshed = false
                        }
                    } label: { Image(systemName: refreshed ? "checkmark" : "arrow.clockwise") }
                        .buttonStyle(.plain).help("Обновить подписку")
                }
            }.padding(.horizontal, 6)
            if subscription.profiles.count > 6 {
                TextField("Поиск сервера", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 4)
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if profiles.isEmpty { Text("Серверы не найдены").foregroundStyle(.secondary).padding() }
                        ForEach(profiles) { profile in
                            ServerRow(profile: profile, selected: profile.name == selection) { model.select(profile) }
                        }
                    }
                }.frame(height: min(284, CGFloat(subscription.profiles.count) * 36))
                .onAppear { if let name = selection { reader.scrollTo(name, anchor: .center) } }
                .id(model.mode.rawValue + subscription.id.uuidString)
            }
        }.padding(10).disabled(model.busy || model.vpnState.busy)
    }
}

private struct ServerRow: View {
    let profile: Profile
    let selected: Bool
    let select: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: select) {
            HStack {
                Text(profile.name).lineLimit(1).truncationMode(.tail)
                Spacer()
                if selected { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor) }
            }.padding(.horizontal, 9).frame(height: 34)
                .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hovered ? 0.06 : 0),
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.help(profile.name)
    }
}
