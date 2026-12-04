// Sonar — menubar-індикатор доступності хостів по ICMP (macOS 13+)
//
// Зелений = відповідає, червоний = недоступний, помаранчевий = втрати/висока затримка,
// сірий = пауза / ще немає даних.

import SwiftUI
import AppKit
import UserNotifications
import ServiceManagement

// MARK: - Мова / Language

enum Lang: String, CaseIterable, Identifiable {
    case en, ru, uk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .en: return "English"
        case .ru: return "Русский"
        case .uk: return "Українська"
        }
    }
    /// Збережений вибір, інакше мова системи (uk / ru / en за замовчуванням)
    static var current: Lang {
        if let s = UserDefaults.standard.string(forKey: "lang"), let l = Lang(rawValue: s) { return l }
        let pref = Locale.preferredLanguages.first ?? "en"
        if pref.hasPrefix("uk") { return .uk }
        if pref.hasPrefix("ru") { return .ru }
        return .en
    }
}

func tr(_ en: String, _ ru: String, _ uk: String) -> String {
    switch Lang.current {
    case .en: return en
    case .ru: return ru
    case .uk: return uk
    }
}

// MARK: - Тема

enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark, black
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return tr("System", "Системная", "Системна")
        case .light:  return tr("Light", "Светлая", "Світла")
        case .dark:   return tr("Dark", "Тёмная", "Темна")
        case .black:  return tr("Black", "Чёрная", "Чорна")
        }
    }
    static var saved: Theme {
        Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .system
    }
    /// Застосовує вигляд до всього застосунку (popover і вікно налаштувань)
    func apply() {
        switch self {
        case .system:        NSApplication.shared.appearance = nil
        case .light:         NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark, .black:  NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Моделі

struct HostConfig: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var address: String
    var enabled = true
}

enum HostState {
    case unknown, up, degraded, down

    var nsColor: NSColor {
        switch self {
        case .unknown:  return .systemGray
        case .up:       return .systemGreen
        case .degraded: return .systemOrange
        case .down:     return .systemRed
        }
    }
    var color: Color { Color(nsColor) }
}

struct HostStatus {
    var state: HostState = .unknown
    var lastRTT: Double?
    var history: [Double?] = []      // nil = втрачений пакет
    var failStreak = 0
    var downSince: Date?

    var lossPercent: Double {
        guard !history.isEmpty else { return 0 }
        return Double(history.filter { $0 == nil }.count) / Double(history.count) * 100
    }
    var avgRTT: Double? {
        let v = history.compactMap { $0 }
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
}

// MARK: - Ping (системний /sbin/ping, root не потрібен)

enum Pinger {
    static func isValid(_ host: String) -> Bool {
        guard !host.isEmpty, !host.hasPrefix("-"), host.count <= 253 else { return false }
        return host.range(of: "^[A-Za-z0-9._:%\\-]+$", options: .regularExpression) != nil
    }

    static func ping(_ host: String, timeoutMs: Int) async -> Double? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: pingSync(host, timeoutMs: timeoutMs))
            }
        }
    }

    private static func pingSync(_ host: String, timeoutMs: Int) -> Double? {
        guard isValid(host) else { return nil }
        let isV6 = host.contains(":")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: isV6 ? "/sbin/ping6" : "/sbin/ping")
        p.arguments = isV6
            ? ["-c", "1", "-n", host]
            : ["-c", "1", "-n", "-W", String(max(100, timeoutMs)), host]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice

        let started = Date()
        do { try p.run() } catch { return nil }

        // Страховка: DNS-резолв і ping6 не слухаються -W
        let limit = Double(max(100, timeoutMs)) / 1000.0 + 2.0
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
            if p.isRunning { p.terminate() }
        }

        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }

        let text = String(data: data, encoding: .utf8) ?? ""
        if let r = text.range(of: "time[=<]([0-9.]+)", options: .regularExpression) {
            let num = text[r].drop(while: { !$0.isNumber })
            if let v = Double(num) { return v }
        }
        return Date().timeIntervalSince(started) * 1000
    }
}

// MARK: - Основна модель

@MainActor
final class AppModel: ObservableObject {
    @Published var hosts: [HostConfig] {
        didSet { saveHosts(); scheduleRestart() }
    }
    @Published var statuses: [UUID: HostStatus] = [:]
    @Published var paused = false
    @Published var newHost = ""
    @Published var lang: Lang = Lang.current {
        didSet { UserDefaults.standard.set(lang.rawValue, forKey: "lang") }
    }
    @Published var theme: Theme = Theme.saved {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "theme")
            theme.apply()
        }
    }
    private var lastRepeat: [UUID: Date] = [:]
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            if launchAtLogin { try? SMAppService.mainApp.register() }
            else { try? SMAppService.mainApp.unregister() }
        }
    }

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var debounce: Task<Void, Never>?
    private var knownAddresses: [UUID: String] = [:]
    private let defaults = UserDefaults.standard

    init() {
        defaults.register(defaults: [
            "interval": 2.0,
            "timeoutMs": 1000,
            "failThreshold": 2,
            "warnMs": 0,
            "notify": true,
            "sound": false,
            "showRTT": false,
            "anyDown": true,
            "repeatSound": true,
            "repeatEvery": 30.0,
            "downSound": "Basso",
        ])
        if let data = defaults.data(forKey: "hosts"),
           let saved = try? JSONDecoder().decode([HostConfig].self, from: data) {
            hosts = saved
        } else {
            hosts = [
                HostConfig(name: "Google DNS", address: "8.8.8.8"),
                HostConfig(name: "Cloudflare", address: "1.1.1.1"),
            ]
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        theme.apply()
        restart()
    }

    // MARK: керування

    func add(_ raw: String) {
        let a = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return }
        hosts.append(HostConfig(name: a, address: a))
    }

    func togglePause() {
        paused.toggle()
        restart()
    }

    private func saveHosts() {
        if let data = try? JSONEncoder().encode(hosts) {
            defaults.set(data, forKey: "hosts")
        }
    }

    private func scheduleRestart() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { self?.restart() }
        }
    }

    /// Перезапускає всі цикли — це ж і є «Пінгувати зараз».
    func restart() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()

        let ids = Set(hosts.map(\.id))
        statuses = statuses.filter { ids.contains($0.key) }

        for h in hosts {
            if knownAddresses[h.id] != h.address {
                statuses[h.id] = HostStatus()
                knownAddresses[h.id] = h.address
            }
            if !h.enabled { statuses[h.id] = HostStatus() }
        }
        guard !paused else { return }
        for h in hosts where h.enabled && !h.address.isEmpty { start(h) }
    }

    private func start(_ host: HostConfig) {
        tasks[host.id] = Task { [weak self] in
            while !Task.isCancelled {
                let timeout = UserDefaults.standard.integer(forKey: "timeoutMs")
                let rtt = await Pinger.ping(host.address, timeoutMs: timeout)
                if Task.isCancelled { return }
                guard let self else { return }
                self.record(host, rtt: rtt)
                let interval = max(0.5, UserDefaults.standard.double(forKey: "interval"))
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    // MARK: облік результатів

    private func record(_ host: HostConfig, rtt: Double?) {
        var st = statuses[host.id] ?? HostStatus()
        let prev = st.state
        let threshold = max(1, defaults.integer(forKey: "failThreshold"))
        let warn = Double(defaults.integer(forKey: "warnMs"))

        st.history.append(rtt)
        if st.history.count > 60 { st.history.removeFirst() }
        st.lastRTT = rtt

        if let rtt {
            st.failStreak = 0
            st.state = (warn > 0 && rtt > warn) ? .degraded : .up
        } else {
            st.failStreak += 1
            if st.failStreak >= threshold {
                st.state = .down
            } else {
                st.state = (prev == .unknown) ? .unknown : .degraded
            }
        }

        let label = host.name.isEmpty ? host.address : host.name
        if st.state == .down && prev == .down {
            repeatDownSound(host.id)
        }
        if st.state == .down && prev != .down {
            st.downSince = Date()
            lastRepeat[host.id] = Date()
            alert(title: "🔴 \(label) " + tr("is down", "недоступен", "недоступний"),
                  body: host.address, good: false)
        } else if prev == .down && st.state != .down {
            let d = st.downSince.map { Date().timeIntervalSince($0) } ?? 0
            st.downSince = nil
            lastRepeat[host.id] = nil
            alert(title: "🟢 \(label) " + tr("is back up", "снова доступен", "знову доступний"),
                  body: tr("Was down for: ", "Был недоступен: ", "Був недоступний: ") + fmtDuration(d),
                  good: true)
        }
        statuses[host.id] = st
    }

    private func alert(title: String, body: String, good: Bool) {
        if defaults.bool(forKey: "notify") {
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
        if defaults.bool(forKey: "sound") {
            if good { NSSound(named: NSSound.Name("Glass"))?.play() }
            else { playDownSound() }
        }
    }

    private func playDownSound() {
        let name = defaults.string(forKey: "downSound") ?? "Basso"
        NSSound(named: NSSound.Name(name))?.play()
    }

    /// Поки хост лежить — повторює звук кожні N секунд
    private func repeatDownSound(_ id: UUID) {
        guard defaults.bool(forKey: "sound"), defaults.bool(forKey: "repeatSound") else { return }
        let every = max(5, defaults.double(forKey: "repeatEvery"))
        if Date().timeIntervalSince(lastRepeat[id] ?? .distantPast) >= every {
            lastRepeat[id] = Date()
            playDownSound()
        }
    }

    // MARK: зведений стан

    var activeHosts: [HostConfig] { hosts.filter { $0.enabled && !$0.address.isEmpty } }

    var overall: HostState {
        let active = activeHosts
        if paused || active.isEmpty { return .unknown }
        let states = active.map { statuses[$0.id]?.state ?? .unknown }
        let downs = states.filter { $0 == .down }.count
        let anyDown = defaults.bool(forKey: "anyDown")
        if downs > 0 && (anyDown || downs == states.count) { return .down }
        if downs > 0 || states.contains(.degraded) { return .degraded }
        if states.allSatisfy({ $0 == .up }) { return .up }
        return .unknown
    }

    var summary: String {
        if paused { return tr("Paused", "Приостановлено", "Призупинено") }
        let a = activeHosts
        if a.isEmpty { return tr("No active hosts", "Нет активных хостов", "Немає активних хостів") }
        let down = a.filter { statuses[$0.id]?.state == .down }.count
        if down > 0 {
            return tr("Down: \(down) of \(a.count)",
                      "Недоступно: \(down) из \(a.count)",
                      "Недоступно: \(down) з \(a.count)")
        }
        switch overall {
        case .up:       return tr("All hosts are up", "Все хосты доступны", "Усі хости доступні")
        case .degraded: return tr("Connection quality issues", "Проблемы с качеством связи", "Є проблеми з якістю зв'язку")
        default:        return tr("Checking…", "Проверка…", "Перевірка…")
        }
    }

    var barText: String? {
        guard !paused, let h = activeHosts.first, let st = statuses[h.id] else { return nil }
        if let r = st.lastRTT { return String(format: "%.0f ms", r) }
        return st.state == .unknown ? nil : "—"
    }
}

func fmtDuration(_ s: TimeInterval) -> String {
    let t = Int(s)
    let sec = tr("s", "с", "с")
    let min = tr("min", "мин", "хв")
    let hr = tr("h", "ч", "год")
    if t < 60 { return "\(t) \(sec)" }
    if t < 3600 { return "\(t / 60) \(min) \(t % 60) \(sec)" }
    return "\(t / 3600) \(hr) \((t % 3600) / 60) \(min)"
}

/// Іконка в рядку меню: мережа з трьох вузлів, колір = стан
func statusDot(_ color: NSColor) -> NSImage {
    let img = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
        let top = CGPoint(x: 9, y: 12.5)
        let bl = CGPoint(x: 3.5, y: 3.5)
        let br = CGPoint(x: 14.5, y: 3.5)
        color.setStroke()
        color.setFill()
        let lines = NSBezierPath()
        lines.lineWidth = 1.3
        lines.lineCapStyle = .round
        lines.lineJoinStyle = .round
        lines.move(to: top)
        lines.line(to: bl)
        lines.line(to: br)
        lines.close()
        lines.stroke()
        for p in [top, bl, br] {
            NSBezierPath(ovalIn: CGRect(x: p.x - 2.4, y: p.y - 2.4, width: 4.8, height: 4.8)).fill()
        }
        return true
    }
    img.isTemplate = false
    return img
}

// MARK: - Вікно налаштувань (власне NSWindow — надійно для menubar-застосунків)

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show(model: AppModel) {
        if window == nil {
            let w = NSWindow(contentViewController:
                NSHostingController(rootView: SettingsView(model: model)))
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.title = tr("Sonar Settings", "Настройки Sonar", "Налаштування Sonar")
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - UI

struct BarLabel: View {
    @ObservedObject var model: AppModel
    @AppStorage("showRTT") private var showRTT = false

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: statusDot(model.overall.nsColor))
            if showRTT, let t = model.barText { Text(t) }
        }
    }
}

struct Sparkline: View {
    let data: [Double?]
    private let slots = 60

    var body: some View {
        Canvas { ctx, size in
            let w = size.width / CGFloat(slots)
            let maxV = max(data.compactMap { $0 }.max() ?? 1, 1)
            for (i, v) in data.enumerated() {
                let x = CGFloat(slots - data.count + i) * w
                if let v {
                    let h = max(2, size.height * CGFloat(v / maxV))
                    ctx.fill(Path(CGRect(x: x, y: size.height - h, width: max(w - 0.6, 1), height: h)),
                             with: .color(Color.green))
                } else {
                    ctx.fill(Path(CGRect(x: x, y: 0, width: max(w - 0.6, 1), height: size.height)),
                             with: .color(Color.red.opacity(0.85)))
                }
            }
        }
        .frame(width: 110, height: 18)
    }
}

struct HostRow: View {
    let host: HostConfig
    let status: HostStatus

    private var title: String { host.name.isEmpty ? host.address : host.name }

    private var detail: String {
        var parts: [String] = []
        if title != host.address { parts.append(host.address) }
        if let since = status.downSince {
            parts.append(tr("down ", "недоступен ", "недоступний ") + fmtDuration(Date().timeIntervalSince(since)))
        } else {
            if let avg = status.avgRTT {
                parts.append(tr("avg ", "сред. ", "сер. ") + String(format: "%.0f ms", avg))
            }
            if status.lossPercent > 0 {
                parts.append(tr("loss ", "потери ", "втрати ") + String(format: "%.0f%%", status.lossPercent))
            }
        }
        return parts.joined(separator: " · ")
    }

    private var rttText: String {
        if let r = status.lastRTT { return String(format: "%.1f ms", r) }
        return status.state == .unknown ? "…" : "—"
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(host.enabled ? status.state.color : Color.gray.opacity(0.4))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Sparkline(data: status.history)
            Text(rttText)
                .font(.system(.body, design: .monospaced))
                .frame(width: 70, alignment: .trailing)
        }
    }
}

struct PopoverView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(model.overall.color).frame(width: 14, height: 14)
                Text(model.summary).font(.headline)
                Spacer()
            }
            Divider()

            if model.hosts.isEmpty {
                Text(tr("Add a host below", "Добавьте хост ниже", "Додайте хост нижче"))
                    .foregroundStyle(.secondary)
            }
            ForEach(model.hosts) { host in
                HostRow(host: host, status: model.statuses[host.id] ?? HostStatus())
                    .contextMenu {
                        Button(tr("Copy address", "Копировать адрес", "Копіювати адресу")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(host.address, forType: .string)
                        }
                        Button(host.enabled
                               ? tr("Disable", "Выключить", "Вимкнути")
                               : tr("Enable", "Включить", "Увімкнути")) {
                            if let i = model.hosts.firstIndex(where: { $0.id == host.id }) {
                                model.hosts[i].enabled.toggle()
                            }
                        }
                        Button(tr("Delete", "Удалить", "Видалити"), role: .destructive) {
                            model.hosts.removeAll { $0.id == host.id }
                        }
                    }
            }

            Divider()
            TextField(tr("Add host (IP or domain) and press Enter",
                         "Добавить хост (IP или домен) и Enter",
                         "Додати хост (IP або домен) і Enter"), text: $model.newHost)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    model.add(model.newHost)
                    model.newHost = ""
                }

            HStack {
                Button(model.paused
                       ? tr("Resume", "Продолжить", "Продовжити")
                       : tr("Pause", "Пауза", "Пауза")) { model.togglePause() }
                Button(tr("Ping now", "Пинг сейчас", "Пінг зараз")) { model.restart() }
                    .disabled(model.paused)
                Spacer()
                Button(tr("Settings…", "Настройки…", "Налаштування…")) { SettingsWindow.show(model: model) }
                Button(tr("Quit", "Выход", "Вийти")) { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 420)
        .background(model.theme == .black ? Color.black : Color.clear)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel

    @AppStorage("interval") private var interval = 2.0
    @AppStorage("timeoutMs") private var timeoutMs = 1000
    @AppStorage("failThreshold") private var failThreshold = 2
    @AppStorage("warnMs") private var warnMs = 0
    @AppStorage("notify") private var notify = true
    @AppStorage("sound") private var sound = false
    @AppStorage("showRTT") private var showRTT = false
    @AppStorage("anyDown") private var anyDown = true
    @AppStorage("repeatSound") private var repeatSound = true
    @AppStorage("repeatEvery") private var repeatEvery = 30.0
    @AppStorage("downSound") private var downSound = "Basso"

    var body: some View {
        Form {
            Section(tr("Hosts", "Хосты", "Хости")) {
                ForEach($model.hosts) { $h in
                    HStack {
                        Toggle("", isOn: $h.enabled).labelsHidden()
                        TextField("", text: $h.name,
                                  prompt: Text(tr("Name", "Название", "Назва"))).labelsHidden()
                        TextField("", text: $h.address,
                                  prompt: Text(tr("IP / domain", "IP / домен", "IP / домен"))).labelsHidden()
                        Button {
                            model.hosts.removeAll { $0.id == h.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Button(tr("Add host", "Добавить хост", "Додати хост")) {
                    model.hosts.append(HostConfig(
                        name: tr("New host", "Новый хост", "Новий хост"), address: ""))
                }
            }

            Section(tr("Checking", "Проверка", "Перевірка")) {
                Picker(tr("Interval", "Интервал", "Інтервал"), selection: $interval) {
                    ForEach([1.0, 2.0, 5.0, 10.0, 30.0, 60.0], id: \.self) { v in
                        Text("\(Int(v)) " + tr("s", "с", "с")).tag(v)
                    }
                }
                Picker(tr("Reply timeout", "Таймаут ответа", "Таймаут відповіді"), selection: $timeoutMs) {
                    ForEach([500, 1000, 2000, 3000, 5000], id: \.self) { v in
                        Text("\(v) " + tr("ms", "мс", "мс")).tag(v)
                    }
                }
                Stepper(value: $failThreshold, in: 1...10) {
                    Text(tr("Red after \(failThreshold) failed pings in a row",
                            "Красный после \(failThreshold) неудачных пингов подряд",
                            "Червоний після \(failThreshold) невдалих пінгів поспіль"))
                }
                Stepper(value: $warnMs, in: 0...2000, step: 50) {
                    Text(tr("Orange if latency is above: ",
                            "Оранжевый, если задержка выше: ",
                            "Помаранчевий, якщо затримка більша за: ")
                         + (warnMs == 0 ? tr("off", "выкл.", "вимкнено") : "\(warnMs) ms"))
                }
                Picker(tr("Overall indicator", "Общий индикатор", "Загальний індикатор"), selection: $anyDown) {
                    Text(tr("Red if any host is down",
                            "Красный, если недоступен любой хост",
                            "Червоний, якщо недоступний будь-який хост")).tag(true)
                    Text(tr("Red only if all hosts are down",
                            "Красный, только если недоступны все хосты",
                            "Червоний, лише якщо недоступні всі хости")).tag(false)
                }
            }

            Section(tr("Notifications & appearance", "Уведомления и вид", "Сповіщення та вигляд")) {
                Picker("Language / Язык / Мова", selection: $model.lang) {
                    ForEach(Lang.allCases) { l in
                        Text(l.title).tag(l)
                    }
                }
                Picker(tr("Theme", "Тема", "Тема"), selection: $model.theme) {
                    ForEach(Theme.allCases) { t in
                        Text(t.title).tag(t)
                    }
                }
                Toggle(tr("macOS notifications on state change",
                          "Уведомления macOS при смене состояния",
                          "Сповіщення macOS при зміні стану"), isOn: $notify)
                Toggle(tr("Sound on state change", "Звук при смене состояния", "Звук при зміні стану"),
                       isOn: $sound)
                Picker(tr("Alarm sound", "Звук тревоги", "Звук тривоги"), selection: $downSound) {
                    ForEach(["Basso", "Sosumi", "Funk", "Submarine", "Hero", "Glass", "Ping", "Tink"], id: \.self) { n in
                        Text(n).tag(n)
                    }
                }
                .disabled(!sound)
                .onChange(of: downSound) { n in
                    NSSound(named: NSSound.Name(n))?.play()
                }
                Toggle(tr("Repeat alarm while a host is down",
                          "Повторять тревогу, пока хост недоступен",
                          "Повторювати тривогу, поки хост недоступний"), isOn: $repeatSound)
                    .disabled(!sound)
                Picker(tr("Repeat every", "Повторять каждые", "Повторювати кожні"), selection: $repeatEvery) {
                    ForEach([10.0, 30.0, 60.0, 120.0, 300.0], id: \.self) { v in
                        Text("\(Int(v)) " + tr("s", "с", "с")).tag(v)
                    }
                }
                .disabled(!sound || !repeatSound)
                Toggle(tr("Show first host latency in the menu bar",
                          "Показывать задержку первого хоста в строке меню",
                          "Показувати затримку першого хоста в рядку меню"), isOn: $showRTT)
                Toggle(tr("Launch at login", "Запускать при входе в систему", "Запускати при вході в систему"),
                       isOn: $model.launchAtLogin)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 640)
    }
}

// MARK: - App

@main
struct SonarApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model)
        } label: {
            BarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}
