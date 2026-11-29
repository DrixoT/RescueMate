import CoreBluetooth
import Foundation
import RescueMateCore

enum LiveBluetoothState: Sendable, Equatable {
    case starting, ready, poweredOff, unauthorized, unsupported
}

/// CoreBluetooth delivers both delegate protocols on the central's main queue.
final class LiveHeartRateService: NSObject, HeartRateService, @preconcurrency CBCentralManagerDelegate,
                                  @preconcurrency CBPeripheralDelegate {
    private enum Phase {
        case connecting, discoveringService, discoveringMeasurement, enablingNotifications, ready, disconnecting
    }

    private struct Pairing {
        let id: UUID
        let sensor: HeartRateSensor
        let reply: CheckedContinuation<Void, any Error>
        let timeout: Task<Void, Never>
    }

    private static let pairingKey = "rescuemate.heartRate.peripheralID"
    private let serviceID = CBUUID(string: "180D")
    private let measurementID = CBUUID(string: "2A37")
    private let scans = LiveStreams<[HeartRateSensor]>()
    private let connections = LiveStreams<SensorConnection>()
    private let readings = LiveStreams<HeartRateSample?>()
    /// A number has been sent since the last `nil`, so ending the link must say it is no longer current.
    private var hasLiveReading = false
    /// Sends `nil` when a connected sensor stops sending: its last number is no longer live.
    private var silence: Task<Void, Never>?
    private let bluetooth = LiveStreams<LiveBluetoothState>()

    private var central: CBCentralManager?
    private var discovered: [UUID: (CBPeripheral, HeartRateSensor)] = [:]
    private var paired: HeartRateSensor?
    private var pairing: Pairing?
    private var unpairedRestoredPeripherals: [CBPeripheral] = []
    private var peripheral: CBPeripheral?
    private var measurement: CBCharacteristic?
    private var phase: Phase?
    private var state: SensorConnection = .none
    private var lastConnectedID: String?
    private var setupTimeout: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var hasStartedObserving = false
    private var restorationWait: Task<Void, Never>?

    override init() {
        if let saved = UserDefaults.standard.string(forKey: Self.pairingKey),
           let id = UUID(uuidString: saved) {
            paired = HeartRateSensor(id: id.uuidString, name: "Heart-rate sensor")
        }
        super.init()
        // Attaching to a saved, authorized pairing can receive restoration without requesting permission.
        if paired != nil, CBCentralManager.authorization == .allowedAlways { startCentral() }
    }

    var permissionStatus: PermissionStatus {
        if central?.state == .unsupported || !hasUsageString { return .unavailable }
        switch CBCentralManager.authorization {
        case .notDetermined: return .notDetermined
        case .restricted, .denied: return .denied
        case .allowedAlways: return .granted
        @unknown default: return .unavailable
        }
    }

    /// Inspection never instantiates a central. This explicit request can trigger the OS prompt.
    func requestBluetoothPermission() async -> PermissionStatus {
        guard permissionStatus == .notDetermined else { return permissionStatus }
        let states = bluetoothStates()
        startCentral()
        let observation = Task {
            for await _ in states where permissionStatus != .notDetermined { return }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            observation.cancel()
        }
        await observation.value
        timeout.cancel()
        return permissionStatus
    }

    /// Reports radio availability separately because the app's connection enum only models a sensor.
    func bluetoothStates() -> AsyncStream<LiveBluetoothState> {
        bluetooth.stream(initial: bluetoothState)
    }

    func radio() -> AsyncStream<BluetoothRadio> {
        let states = bluetoothStates()
        return AsyncStream { continuation in
            let task = Task {
                for await state in states {
                    switch state {
                    case .starting, .ready: continuation.yield(.ready)
                    case .poweredOff: continuation.yield(.off)
                    case .unauthorized: continuation.yield(.unauthorized)
                    case .unsupported: continuation.yield(.unsupported)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A user-initiated scan starts the central. The last listener releases discovery, except for a
    /// targeted lookup of a paired sensor that CoreBluetooth could not retrieve by identifier.
    func scan() -> AsyncStream<[HeartRateSensor]> {
        let stream = scans.stream(initial: scanResults) { [weak self] in self?.updateDiscovery() }
        startCentral()
        reconcile()
        return stream
    }

    /// A connection observer or a readings subscriber keeps the remembered pairing active.
    /// Both streams survive Bluetooth power changes, disconnects, forgetting and re-pairing.
    func connection() -> AsyncStream<SensorConnection> {
        let stream = connections.stream(initial: state) { [weak self] in self?.reconcile() }
        resumePairedSensor()
        return stream
    }

    /// No sample is replayed. Only measurements from the currently subscribed peripheral are emitted, and
    /// `nil` when a notifying sensor's link ends or it reports lost skin contact.
    func heartRates() -> AsyncStream<HeartRateSample?> {
        let stream = readings.stream() { [weak self] in self?.reconcile() }
        resumePairedSensor()
        return stream
    }

    /// Succeeds only after the sensor's measurement characteristic is actually notifying.
    func connect(_ selection: HeartRateSensor) async throws {
        try Task.checkCancellation()
        guard let identifier = UUID(uuidString: selection.id) else { throw LiveServiceError.sensorMissing }
        let sensor = HeartRateSensor(id: identifier.uuidString, name: selection.name)
        guard pairing == nil else { throw LiveServiceError.bluetoothBusy }
        if let error = radioError { throw error }
        if phase == .ready, peripheral?.identifier.uuidString == sensor.id { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                    self?.cancelPairing(id, error: LiveServiceError.sensorTimedOut)
                }
                pairing = Pairing(id: id, sensor: sensor, reply: reply, timeout: timeout)
                retry?.cancel()
                retry = nil
                startCentral()
                reconcile()
            }
        } onCancel: {
            Task { @MainActor in self.cancelPairing(id, error: CancellationError()) }
        }
    }

    func forget() async {
        paired = nil
        lastConnectedID = nil
        endRestorationWait()
        UserDefaults.standard.removeObject(forKey: Self.pairingKey)
        completePairing(.failure(CancellationError()))
        retry?.cancel()
        retry = nil
        reconcile()
    }

    private var hasUsageString: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    }

    private var bluetoothState: LiveBluetoothState {
        if !hasUsageString { return .unsupported }
        switch CBCentralManager.authorization {
        case .restricted, .denied: return .unauthorized
        default: break
        }
        switch central?.state {
        case .poweredOn: return .ready
        case .poweredOff: return .poweredOff
        case .unauthorized: return .unauthorized
        case .unsupported: return .unsupported
        default: return .starting
        }
    }

    private var radioError: LiveServiceError? {
        switch bluetoothState {
        case .poweredOff: .bluetoothOff
        case .unauthorized: .bluetoothDenied
        case .unsupported: .bluetoothUnavailable
        case .starting, .ready: nil
        }
    }

    private var desired: HeartRateSensor? {
        if let pairing { return pairing.sensor }
        return connections.hasListeners || readings.hasListeners ? paired : nil
    }

    private var scanResults: [HeartRateSensor] {
        discovered.values.map(\.1).sorted {
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func resumePairedSensor() {
        hasStartedObserving = true
        endRestorationWait()
        if paired != nil, CBCentralManager.authorization == .allowedAlways { startCentral() }
        reconcile()
    }

    private func startCentral() {
        guard central == nil, hasUsageString else { return }
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        let options: [String: Any]? = modes?.contains("bluetooth-central") == true
            ? [CBCentralManagerOptionRestoreIdentifierKey: "com.drixot.rescuemate.heartRate"] : nil
        central = CBCentralManager(delegate: self, queue: .main, options: options)
    }

    private func publish(_ next: SensorConnection) {
        guard state != next else { return }
        state = next
        connections.send(next)
    }

    private func reconcile() {
        defer { updateDiscovery() }
        guard let desired else {
            if restorationWait != nil { return }
            retry?.cancel()
            retry = nil
            publish(.none)
            disconnect()
            return
        }
        guard let central, bluetoothState == .ready else {
            // A paired sensor stays paired while the radio is off or denied: it is not being watched, and
            // readiness says why. Only at launch, before the radio reports, is it still connecting.
            let isStarting = bluetoothState == .starting && lastConnectedID != desired.id
            publish(isStarting ? .connecting(desired) : .lost(desired))
            return
        }

        if let peripheral {
            if peripheral.identifier.uuidString != desired.id {
                publish(.connecting(desired))
                disconnect()
            } else if phase == nil {
                activate(peripheral, on: central)
            } else if phase == .ready, pairing != nil {
                acceptPairing(for: peripheral)
            }
            return
        }

        publish(lastConnectedID == desired.id ? .lost(desired) : .connecting(desired))
        guard retry == nil, let id = UUID(uuidString: desired.id),
              let found = discovered[id]?.0 ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        activate(found, on: central)
    }

    private func updateDiscovery() {
        if !scans.hasListeners, !discovered.isEmpty { discovered.removeAll() }
        guard let central, bluetoothState == .ready else { return }
        let shouldScan = scans.hasListeners || (desired != nil && peripheral == nil && retry == nil)
        if shouldScan, !central.isScanning {
            central.scanForPeripherals(withServices: [serviceID])
        } else if !shouldScan, central.isScanning {
            central.stopScan()
        }
    }

    private func activate(_ peripheral: CBPeripheral, on central: CBCentralManager) {
        self.peripheral = peripheral
        peripheral.delegate = self
        switch peripheral.state {
        case .connected:
            discoverProfile(on: peripheral)
        case .connecting:
            phase = .connecting
        case .disconnecting:
            phase = .disconnecting
        default:
            phase = .connecting
            // The OS keeps this pending while the sensor is out of range.
            central.connect(peripheral)
        }
    }

    private func disconnect() {
        guard let peripheral, let central, central.state == .poweredOn, phase != .disconnecting else { return }
        signalLost()
        setupTimeout?.cancel()
        setupTimeout = nil
        measurement = nil
        phase = .disconnecting
        // Wait for the terminal central callback before issuing another GATT operation.
        central.cancelPeripheralConnection(peripheral)
    }

    private func signalLost() {
        silence?.cancel()
        silence = nil
        guard hasLiveReading else { return }
        hasLiveReading = false
        readings.send(nil)
    }

    private func clearLink() {
        signalLost()
        endRestorationWait()
        setupTimeout?.cancel()
        setupTimeout = nil
        peripheral?.delegate = nil
        peripheral = nil
        measurement = nil
        phase = nil
    }

    private func discoverProfile(on peripheral: CBPeripheral) {
        phase = .discoveringService
        setupTimeout?.cancel()
        setupTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.profileFailed(.sensorTimedOut)
        }
        peripheral.discoverServices([serviceID])
    }

    private func acceptPairing(for peripheral: CBPeripheral) {
        setupTimeout?.cancel()
        setupTimeout = nil
        phase = .ready
        guard let desired, desired.id == peripheral.identifier.uuidString else {
            reconcile()
            return
        }
        let name = peripheral.name.flatMap { $0.isEmpty ? nil : $0 } ?? desired.name
        let sensor = HeartRateSensor(id: desired.id, name: name)
        if pairing != nil {
            UserDefaults.standard.set(sensor.id, forKey: Self.pairingKey)
            completePairing(.success(()))
        }
        paired = sensor
        lastConnectedID = sensor.id
        publish(.connected(sensor))
        if self.desired == nil { reconcile() }
    }

    private func completePairing(_ result: Result<Void, any Error>) {
        guard let pairing else { return }
        self.pairing = nil
        pairing.timeout.cancel()
        pairing.reply.resume(with: result)
    }

    private func cancelPairing(_ id: UUID, error: any Error) {
        guard pairing?.id == id else { return }
        completePairing(.failure(error))
        if phase != .ready { disconnect() }
        reconcile()
    }

    private func profileFailed(_ error: LiveServiceError) {
        if pairing != nil {
            completePairing(.failure(error))
        } else {
            scheduleRetry()
        }
        if let desired {
            publish(lastConnectedID == desired.id ? .lost(desired) : .connecting(desired))
        }
        disconnect()
        reconcile()
    }

    private func scheduleRetry() {
        guard retry == nil, desired != nil else { return }
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self else { return }
            self.retry = nil
            self.reconcile()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetooth.send(bluetoothState)
        if central.state == .poweredOn {
            cancelUnpairedRestorations(on: central)
        } else {
            if let error = radioError { completePairing(.failure(error)) }
            if central.state != .unknown { clearLink() }
            discovered.removeAll()
            scans.send([])
        }
        reconcile()
    }

    func centralManager(_ central: CBCentralManager, willRestoreState restored: [String: Any]) {
        for restoredPeripheral in restored[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] {
            if restoredPeripheral.identifier.uuidString == paired?.id {
                peripheral = restoredPeripheral
                restoredPeripheral.delegate = self
                if !hasStartedObserving, pairing == nil { waitForRestorationConsumer() }
            } else {
                unpairedRestoredPeripherals.append(restoredPeripheral)
            }
        }
        if central.state == .poweredOn {
            cancelUnpairedRestorations(on: central)
            reconcile()
        }
    }

    private func waitForRestorationConsumer() {
        restorationWait?.cancel()
        // Restoration can arrive before the app finishes loading and attaches its streams.
        restorationWait = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self else { return }
            self.restorationWait = nil
            self.reconcile()
        }
    }

    private func endRestorationWait() {
        restorationWait?.cancel()
        restorationWait = nil
    }

    private func cancelUnpairedRestorations(on central: CBCentralManager) {
        for peripheral in unpairedRestoredPeripherals { central.cancelPeripheralConnection(peripheral) }
        unpairedRestoredPeripherals.removeAll()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard bluetoothState == .ready else { return }
        let id = peripheral.identifier
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let sensor = HeartRateSensor(id: id.uuidString, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? "Heart-rate sensor")
        if scans.hasListeners, discovered[id]?.1 != sensor {
            discovered[id] = (peripheral, sensor)
            scans.send(scanResults)
        }
        if id.uuidString == desired?.id, self.peripheral == nil, retry == nil {
            activate(peripheral, on: central)
            updateDiscovery()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral, phase == .connecting else { return }
        discoverProfile(on: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        linkEnded(peripheral, deferReconnect: true)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: (any Error)?) {
        linkEnded(peripheral, deferReconnect: false)
    }

    private func linkEnded(_ peripheral: CBPeripheral, deferReconnect: Bool) {
        guard self.peripheral === peripheral else { return }
        let endingPhase = phase
        clearLink()
        if endingPhase != .disconnecting {
            if pairing != nil {
                completePairing(.failure(radioError ?? .sensorDisconnected))
            } else if deferReconnect || endingPhase != .ready {
                scheduleRetry()
            }
        }
        reconcile()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard self.peripheral === peripheral, phase == .discoveringService else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            profileFailed(.sensorIncompatible)
            return
        }
        phase = .discoveringMeasurement
        peripheral.discoverCharacteristics([measurementID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: (any Error)?) {
        guard self.peripheral === peripheral, phase == .discoveringMeasurement, service.uuid == serviceID else { return }
        guard error == nil,
              let value = service.characteristics?.first(where: { $0.uuid == measurementID }),
              value.properties.contains(.notify) else {
            profileFailed(.sensorIncompatible)
            return
        }
        measurement = value
        if value.isNotifying {
            acceptPairing(for: peripheral)
        } else {
            phase = .enablingNotifications
            peripheral.setNotifyValue(true, for: value)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: (any Error)?) {
        guard self.peripheral === peripheral, measurement === characteristic,
              phase == .enablingNotifications || phase == .ready else { return }
        guard error == nil, characteristic.isNotifying else {
            profileFailed(.sensorIncompatible)
            return
        }
        if phase == .enablingNotifications { acceptPairing(for: peripheral) }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard self.peripheral === peripheral, phase != .disconnecting,
              invalidatedServices.contains(where: { $0.uuid == serviceID }) else { return }
        profileFailed(.sensorIncompatible)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: (any Error)?) {
        guard self.peripheral === peripheral, phase == .ready, measurement === characteristic else { return }
        if error != nil {
            profileFailed(.sensorDisconnected)
            return
        }
        guard let data = characteristic.value else { return }
        if Self.hasLostContact(data) {
            signalLost()
        } else if let bpm = Self.parseMeasurement(data) {
            hasLiveReading = true
            readings.send(HeartRateSample(bpm: bpm, at: .now))
            // A strap can stay connected and stop notifying. After the analyzer's own gap limit the reading
            // is withdrawn, so nothing shows it as live and the analyzer starts over.
            silence?.cancel()
            silence = Task { [weak self] in
                try? await Task.sleep(for: .seconds(HeartRateAnalyzer.maximumGap))
                guard !Task.isCancelled else { return }
                self?.signalLost()
            }
        }
    }

    /// Bit 2 advertises skin-contact support; bit 1 clear then means the strap is not on the skin.
    private static func hasLostContact(_ data: Data) -> Bool {
        guard let flags = data.first else { return false }
        return flags & 0b100 != 0 && flags & 0b010 == 0
    }

    private static func parseMeasurement(_ data: Data) -> Int? {
        var bytes = data.makeIterator()
        guard let flags = bytes.next(), let low = bytes.next() else { return nil }
        // Bit 2 advertises skin-contact support; bit 1 then says whether contact was detected.
        if flags & 0b100 != 0, flags & 0b010 == 0 { return nil }
        let bpm: Int
        if flags & 1 != 0 {
            guard let high = bytes.next() else { return nil }
            bpm = Int(low) | (Int(high) << 8)
        } else {
            bpm = Int(low)
        }
        if flags & 0x08 != 0 {
            guard bytes.next() != nil, bytes.next() != nil else { return nil }
        }
        if flags & 0x10 != 0 {
            // The rest of the packet contains one or more little-endian RR intervals.
            guard bytes.next() != nil, bytes.next() != nil else { return nil }
            while bytes.next() != nil {
                guard bytes.next() != nil else { return nil }
            }
        } else if bytes.next() != nil {
            return nil
        }
        return HeartRateAnalyzer.plausible.contains(bpm) ? bpm : nil
    }

    #if DEBUG
    static func checkMeasurementParser() {
        precondition(parseMeasurement(Data([0, 72])) == 72)
        precondition(parseMeasurement(Data([7, 220, 0])) == 220)
        precondition(parseMeasurement(Data([0x1e, 80, 1, 0, 2, 0, 3, 0])) == 80)
        precondition(parseMeasurement(Data([4, 72])) == nil)
        precondition(parseMeasurement(Data([2, 72])) == 72)
        precondition(parseMeasurement(Data([1, 72])) == nil)
        precondition(parseMeasurement(Data([1, 72, 1])) == nil)
        precondition(parseMeasurement(Data([0, 0])) == nil)
        precondition(parseMeasurement(Data([8, 80, 1])) == nil)
        precondition(parseMeasurement(Data([16, 80, 1, 0, 2])) == nil)
        precondition(parseMeasurement(Data([16, 80])) == nil)
        precondition(hasLostContact(Data([4, 72])))
        precondition(!hasLostContact(Data([6, 72])))
        precondition(!hasLostContact(Data([0, 72])))
    }
    #endif
}
