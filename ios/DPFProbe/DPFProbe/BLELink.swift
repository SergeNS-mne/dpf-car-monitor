import CoreBluetooth
import Foundation

/// Связь с OBD-адаптером по BLE: поиск, подключение, разбор GATT, выбор пары
/// «уведомления / запись» и восстановление после перезапуска приложения системой.
@MainActor
final class BLELink: NSObject {
    enum State: String {
        case off, unauthorized, idle, scanning, connecting, discovering, ready, disconnected
    }

    struct Candidate: Identifiable, Equatable {
        let id: UUID
        let name: String
        var rssi: Int
        var looksLikeOBD: Bool
    }

    static let restoreID = "dpfprobe.central"
    private static let savedKey = "dpfprobe.peripheral"

    /// Известные UART-профили BLE-адаптеров ELM327: (сервис, уведомления, запись).
    /// Используются только если реально найдены у устройства; иначе пара выбирается по свойствам.
    private static let knownProfiles: [(String, String, String)] = [
        ("FFF0", "FFF1", "FFF2"),
        ("FFE0", "FFE1", "FFE1"),
        ("18F0", "2AF0", "2AF1"),
        ("E7810A71-73AE-499D-8C15-FAA9AEF0C3F2", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
    ]
    /// Стандартные сервисы, в которых точно нет канала адаптера.
    private static let standardServices: Set<String> = ["1800", "1801", "180A", "180F", "1805"]

    private var central: CBCentralManager?
    private var seen: [UUID: CBPeripheral] = [:]
    private(set) var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var tx: CBCharacteristic?
    private var servicesLeft = 0
    private var connectStartedAt: TimeInterval = 0
    private var scanStopTask: Task<Void, Never>?
    private var failedConnects = 0
    private var retryTask: Task<Void, Never>?

    /// Держать ли соединение: при обрыве сразу ставится новый запрос подключения.
    /// Он ждёт адаптер без тайм-аута и не создаёт нагрузки: iOS сама подключит, когда адаптер появится.
    var wantConnection = false

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onState?(state) } }
    }

    var onState: ((State) -> Void)?
    var onData: ((Data) -> Void)?
    var onCandidate: ((Candidate) -> Void)?
    var onEvent: ((String, [String: Any]) -> Void)?
    /// Другое приложение iPhone подключилось к нашему адаптеру (true) или отключилось (false).
    var onConnectionEvent: ((Bool) -> Void)?

    var savedPeripheralID: UUID? {
        get { UserDefaults.standard.string(forKey: Self.savedKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: Self.savedKey) }
    }

    var gattSummary = ""

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func ms(since t: TimeInterval) -> Int { Int((now() - t) * 1000) }

    /// Создаёт CBCentralManager. Вызывать при запуске приложения, чтобы iOS могла восстановить связь.
    func activate() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID,
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    // MARK: События подключения других приложений (пауза для Car Scanner)

    /// Следить, когда к адаптеру подключается и отключается другое приложение (iOS 13+). Будит приложение
    /// в фоне — так после паузы для Car Scanner мониторинг возвращается без тихого звука. Не проверено
    /// в машине: если iOS таких событий не пришлёт, остаются уведомление и возврат при открытии приложения.
    func watchConnectionEvents(_ on: Bool) {
        guard let central else { return }
        if on, let id = savedPeripheralID {
            central.registerForConnectionEvents(options: [.peripheralUUIDs: [id]])
        } else {
            central.registerForConnectionEvents(options: nil)
        }
        onEvent?("connection_events_watch", ["on": on])
    }

    // MARK: Поиск

    func startScan(seconds: Double = 15) {
        guard let central, central.state == .poweredOn else {
            onEvent?("scan_unavailable", ["bt_state": central?.state.rawValue ?? -1])
            return
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        state = .scanning
        onEvent?("scan_started", ["seconds": seconds])
        scanStopTask?.cancel()
        scanStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.stopScan()
        }
    }

    func stopScan() {
        guard let central, central.isScanning else { return }
        central.stopScan()
        onEvent?("scan_stopped", [:])
        if state == .scanning { state = .idle }
    }

    // MARK: Подключение

    func connect(to id: UUID) {
        stopScan()
        savedPeripheralID = id
        if let p = peripheral, p.identifier != id, let central {
            central.cancelPeripheralConnection(p)
            peripheral = nil
        }
        wantConnection = true
        connectSaved()
    }

    func connectSaved() {
        // Не подключаться, если связь не нужна (например, адаптер отпущен для Car Scanner).
        guard wantConnection, let central, central.state == .poweredOn, let id = savedPeripheralID else { return }
        // Только адаптер, выбранный пользователем: кэш используется, лишь если его идентификатор совпадает.
        let cached = peripheral?.identifier == id ? peripheral : nil
        let p = cached ?? seen[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first
        guard let p else {
            onEvent?("ble_peripheral_not_found", [:])
            state = .disconnected
            return
        }
        p.delegate = self
        peripheral = p
        if p.state == .connected {
            beginDiscovery(p)
            return
        }
        state = .connecting
        connectStartedAt = now()
        onEvent?("ble_connect_requested", ["peripheral_state": p.state.rawValue])
        central.connect(p, options: nil)
    }

    func disconnect() {
        wantConnection = false
        retryTask?.cancel()
        retryTask = nil
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        rx = nil
        tx = nil
        state = .idle
    }

    /// Выбор адаптера (без подключения). Если был другой — связь с ним разрывается и он забывается.
    func select(_ id: UUID) {
        stopScan()
        if let p = peripheral, p.identifier != id {
            central?.cancelPeripheralConnection(p)
            peripheral = nil
            rx = nil
            tx = nil
        }
        savedPeripheralID = id
    }

    /// Программное восстановление: разорвать и подключиться заново (без отключения питания адаптера).
    func forceReconnect() {
        guard let p = peripheral, let central else { return }
        onEvent?("ble_force_reconnect", [:])
        central.cancelPeripheralConnection(p)
        // didDisconnect сам поставит новый запрос подключения, так как wantConnection = true.
    }

    /// Подключён ли выбранный адаптер к этому iPhone другим приложением (например, Car Scanner).
    /// iOS делит одно BLE-соединение между приложениями — если мы сами не подключены, значит, это кто-то другой.
    /// Если состояние Bluetooth не позволяет проверить — считаем занятым (лучше подождать, чем мешать другому приложению).
    func isHeldByAnotherApp() -> Bool {
        guard let central, let id = savedPeripheralID else { return true }
        guard central.state == .poweredOn else { return true }
        if let p = peripheral, p.identifier == id, p.state == .connected { return false }   // это мы
        let services = Array(Set(Self.knownProfiles.map { CBUUID(string: $0.0) }))
        let connected = central.retrieveConnectedPeripherals(withServices: services)
        return connected.contains { $0.identifier == id }
    }

    /// Bluetooth включён и готов: только тогда iOS может честно сказать, подключён ли адаптер к другому приложению.
    var isBluetoothReady: Bool { central?.state == .poweredOn }

    /// То же, но без перестраховки: true, только когда Bluetooth включён и iOS прямо говорит, что адаптер
    /// подключён к этому iPhone не нами. Для решения при включении мониторинга — неизвестное состояние
    /// Bluetooth (сразу после запуска приложения) не должно отправлять в ожидание.
    func isDefinitelyHeldByAnotherApp() -> Bool {
        guard let central, central.state == .poweredOn, savedPeripheralID != nil else { return false }
        return isHeldByAnotherApp()
    }

    // MARK: Запись

    @discardableResult
    func write(_ text: String) -> Bool {
        guard let p = peripheral, let tx, p.state == .connected,
              let data = (text + "\r").data(using: .ascii) else { return false }
        let type: CBCharacteristicWriteType = tx.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let maxLen = max(20, p.maximumWriteValueLength(for: type))
        var offset = 0
        while offset < data.count {
            let end = min(offset + maxLen, data.count)
            p.writeValue(data.subdata(in: offset..<end), for: tx, type: type)
            offset = end
        }
        return true
    }

    // MARK: GATT

    private func beginDiscovery(_ p: CBPeripheral) {
        state = .discovering
        rx = nil
        tx = nil
        p.discoverServices(nil)
    }

    private func choosePair(_ p: CBPeripheral) {
        let services = p.services ?? []
        var lines: [String] = []
        var profile: [[String: Any]] = []
        for s in services {
            var chars: [[String: Any]] = []
            for c in s.characteristics ?? [] {
                let props = Self.describe(c.properties)
                lines.append("\(s.uuid.uuidString) / \(c.uuid.uuidString): \(props.joined(separator: ","))")
                chars.append(["uuid": c.uuid.uuidString, "props": props.joined(separator: ",")])
            }
            profile.append(["service": s.uuid.uuidString, "characteristics": chars])
        }
        gattSummary = lines.joined(separator: "\n")
        onEvent?("gatt_profile", ["services": profile])

        // 1) Известные профили, если они действительно есть у устройства.
        for (sv, n, w) in Self.knownProfiles {
            guard let s = services.first(where: { $0.uuid == CBUUID(string: sv) }),
                  let nc = s.characteristics?.first(where: { $0.uuid == CBUUID(string: n) && ($0.properties.contains(.notify) || $0.properties.contains(.indicate)) }),
                  let wc = s.characteristics?.first(where: { $0.uuid == CBUUID(string: w) && ($0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)) })
            else { continue }
            use(p, rx: nc, tx: wc, how: "known_profile")
            return
        }
        // 2) Нестандартный сервис, где есть и уведомления, и запись.
        for s in services where !Self.standardServices.contains(s.uuid.uuidString) {
            let chars = s.characteristics ?? []
            guard let nc = chars.first(where: { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }),
                  let wc = chars.first(where: { $0.properties.contains(.writeWithoutResponse) || $0.properties.contains(.write) })
            else { continue }
            use(p, rx: nc, tx: wc, how: "by_properties")
            return
        }
        onEvent?("gatt_unknown_profile", [:])
        state = .disconnected
    }

    private func use(_ p: CBPeripheral, rx: CBCharacteristic, tx: CBCharacteristic, how: String) {
        self.rx = rx
        self.tx = tx
        onEvent?("gatt_uart_selected", [
            "how": how,
            "service": rx.service?.uuid.uuidString ?? "?",
            "notify": rx.uuid.uuidString,
            "write": tx.uuid.uuidString,
            "write_type": tx.properties.contains(.writeWithoutResponse) ? "without_response" : "with_response",
        ])
        p.setNotifyValue(true, for: rx)
    }

    private static func describe(_ p: CBCharacteristicProperties) -> [String] {
        var out: [String] = []
        if p.contains(.read) { out.append("read") }
        if p.contains(.write) { out.append("write") }
        if p.contains(.writeWithoutResponse) { out.append("write_no_resp") }
        if p.contains(.notify) { out.append("notify") }
        if p.contains(.indicate) { out.append("indicate") }
        return out
    }

    private static func errorText(_ e: Error?) -> String {
        guard let e else { return "" }
        let ns = e as NSError
        return "\(ns.domain)#\(ns.code): \(ns.localizedDescription)"
    }
}

// MARK: - CBCentralManagerDelegate

extension BLELink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            onEvent?("bt_state", ["state": central.state.rawValue])
            switch central.state {
            case .poweredOn:
                if state == .off || state == .unauthorized { state = .idle }
                if wantConnection { connectSaved() }
            case .poweredOff:
                state = .off
            case .unauthorized:
                state = .unauthorized
            default:
                break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
            onEvent?("ble_state_restored", [
                "count": restored.count,
                "states": restored.map { $0.state.rawValue },
            ])
            // Чужие (не выбранные пользователем) устройства не подхватываем — отключаемся от них.
            for other in restored where other.identifier != savedPeripheralID {
                central.cancelPeripheralConnection(other)
            }
            let p = restored.first(where: { $0.identifier == savedPeripheralID })
            if let p {
                p.delegate = self
                peripheral = p
                wantConnection = true
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, connectionEventDidOccur event: CBConnectionEvent,
                                    for peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == savedPeripheralID else { return }
            let connected = event == .peerConnected
            onEvent?("connection_event", ["connected": connected])
            onConnectionEvent?(connected)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
            guard !name.isEmpty else { return }
            seen[peripheral.identifier] = peripheral
            let lower = name.lowercased()
            let obd = ["vlink", "vgate", "obd", "elm"].contains { lower.contains($0) }
            onCandidate?(Candidate(id: peripheral.identifier, name: name, rssi: RSSI.intValue, looksLikeOBD: obd))
            if obd {
                onEvent?("advertisement_seen", ["name": name, "rssi": RSSI.intValue])
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            failedConnects = 0
            onEvent?("ble_connected", ["duration_ms": ms(since: connectStartedAt)])
            beginDiscovery(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            onEvent?("ble_connect_failed", ["error": Self.errorText(error)])
            state = .disconnected
            guard wantConnection else { return }
            // Повтор с нарастающей паузой: 5, 10, 20 … до 5 минут. Сбрасывается при успешном подключении.
            failedConnects += 1
            let delay = min(5 * pow(2, Double(failedConnects - 1)), 300)
            onEvent?("ble_connect_retry_scheduled", ["delay_s": Int(delay), "attempt": failedConnects])
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.connectSaved()
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            onEvent?("ble_disconnected", ["error": Self.errorText(error)])
            rx = nil
            tx = nil
            state = .disconnected
            if wantConnection, peripheral.identifier == savedPeripheralID {
                connectStartedAt = now()
                central.connect(peripheral, options: nil)
                state = .connecting
                onEvent?("ble_connect_requested", ["after": "disconnect"])
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLELink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                onEvent?("gatt_services_error", ["error": Self.errorText(error)])
                return
            }
            let services = peripheral.services ?? []
            onEvent?("gatt_services_discovered", ["count": services.count])
            servicesLeft = services.count
            if services.isEmpty { choosePair(peripheral) }
            for s in services { peripheral.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                onEvent?("gatt_characteristics_error", ["service": service.uuid.uuidString, "error": Self.errorText(error)])
            }
            servicesLeft -= 1
            if servicesLeft == 0 { choosePair(peripheral) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                onEvent?("notify_error", ["error": Self.errorText(error)])
                state = .disconnected
                return
            }
            if characteristic == rx, characteristic.isNotifying {
                onEvent?("notify_enabled", ["total_ms": ms(since: connectStartedAt)])
                state = .ready
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic == rx, let value = characteristic.value else { return }
            onData?(value)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error { onEvent?("write_error", ["error": Self.errorText(error)]) }
        }
    }
}
