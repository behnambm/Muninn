import Foundation
import AppKit
import CoreBluetooth

protocol PeripheralServing: AnyObject {
    var status: String { get }
    var diagnosticState: String { get }
    var changed: () -> Void { get set }
    func logSnapshot() -> String
    func start()
    func resetPeers()
    func pruneConnection() -> Bool
}

/// All delegate callbacks, power events, timers and UI actions run on the main queue.
final class Peripheral: NSObject, PeripheralServing, CBPeripheralManagerDelegate {
    static let service = CBUUID(string: "6b960001-12ab-4cd3-9012-789abcde0001")
    static let rxID = CBUUID(string: "6b960002-12ab-4cd3-9012-789abcde0001")
    static let txID = CBUUID(string: "6b960003-12ab-4cd3-9012-789abcde0001")
    static let hintID = CBUUID(string: "6b960004-12ab-4cd3-9012-789abcde0001")
    private enum Phase { case waiting, installing, advertising, ready }
    private let journal: ConnectionJournal
    private var gaps = CallbackGaps()
    private let session: Session
    private let scanLabel = "M-" + String(UUID().uuidString.prefix(4))
    private func matches(_ characteristic: CBCharacteristic, _ uuid: CBUUID) -> Bool {
        characteristic.uuid == uuid && (characteristic.service == nil || characteristic.service?.uuid == Self.service)
    }
    private var manager: CBPeripheralManager?
    private var rx: CBMutableCharacteristic?, tx: CBMutableCharacteristic?, hint: CBMutableCharacteristic?
    private var serviceInstance: CBMutableService?
    private var peers = SubscriptionTable<CBCentral>()
    private var buffers: [UUID: RecordBuffer] = [:]
    private var fifo = NotificationFIFO()
    private var phase = Phase.waiting, backoff = RecoveryBackoff()
    private var timeout: DispatchWorkItem?, retry: DispatchWorkItem?, timer: DispatchSourceTimer?
    private var stalledSince: TimeInterval?, readySince: TimeInterval?
    private var lifecycle = RadioGeneration()
    private var sleeping: Bool { lifecycle.asleep }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var diagnosticState: String { String(describing: radioState) }
    private var radioState: StaticString {
        if sleeping { return "sleeping" }; if retry != nil { return "retry scheduled" }
        guard let manager else { return "not started" }
        switch manager.state {
        case .poweredOff: return "powered off"
        case .unauthorized: return "permission denied"
        case .unsupported: return "unsupported"
        case .resetting: return "resetting"
        case .unknown: return "unknown"
        case .poweredOn: return manager.isAdvertising ? "powered on / advertising" : "powered on / not advertising"
        @unknown default: return "unavailable"
        }
    }
    private(set) var status = "Starting Bluetooth…" { didSet { changed() } }
    var changed: () -> Void = {}
    func logSnapshot() -> String {
        journal.snapshot(label: scanLabel, state: radioState,
            pairing: session.storageError ? "storage_unavailable" : (session.active != nil ? "verified" : (session.prompt != nil ? "approval_pending" : (session.paired == nil ? "unpaired" : "paired"))),
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")
    }
    init(session: Session, journal: ConnectionJournal) {
        self.journal = journal; self.session = session; super.init(); session.send = { [weak self] peer, record in self?.reply(to: peer, record: record) }
    }
    private var started = false
    func start() {
        guard !started else { return }; started = true; journal.add(.radio, "receiver.start")
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleepNow), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        begin()
    }
    private func startInspection() {
        let generation = lifecycle.id
        let heartbeat = DispatchSource.makeTimerSource(queue: .main)
        heartbeat.schedule(deadline: .now()+2, repeating: 2, leeway: .milliseconds(300))
        heartbeat.setEventHandler { [weak self] in
            guard let self, self.lifecycle.accepts(generation) else { return }; self.inspect()
        }; heartbeat.resume(); timer = heartbeat
    }
    deinit { timer?.cancel(); NSWorkspace.shared.notificationCenter.removeObserver(self) }
    @objc private func sleepNow() { journal.add(.radio, "radio.sleep"); lifecycle.sleep(); invalidate(); status = "Mac asleep • link paused; pairing is saved." }
    @objc private func wake() { journal.add(.radio, "radio.wake"); lifecycle.wake(); backoff.clear(); begin() }
    func resetPeers() { journal.add(.radio, "radio.user_restart"); backoff.clear(); begin() }
    func pruneConnection() -> Bool {
        invalidate(); backoff.clear()
        guard session.revoke() else {
            status = "Prune incomplete • receiver paused. Unlock Keychain and retry Prune connection."; return false
        }
        begin(); return true
    }
    private func invalidate() {
        timer?.cancel(); timer = nil
        journal.add(.radio, "manager.retire"); gaps = .init(); lifecycle.invalidate(); timeout?.cancel(); timeout = nil; retry?.cancel(); retry = nil
        if let old = manager {
            manager = nil; old.delegate = nil
            if old.state == .poweredOn { old.stopAdvertising(); old.removeAllServices() }
        }
        rx = nil; tx = nil; hint = nil; serviceInstance = nil; peers = .init(); buffers.removeAll(); fifo = .init()
        stalledSince = nil; readySince = nil; phase = .waiting; session.reset()
    }
    private func begin() {
        invalidate()
        guard !session.prunePending else { status = "Prune incomplete • receiver paused. Unlock Keychain and retry Prune connection."; return }
        guard !sleeping else { return }; startInspection(); session.reloadPairing(); status = "Checking Bluetooth…"
        journal.advanceEpoch(); journal.add(.radio, "manager.create"); manager = CBPeripheralManager(delegate: self, queue: .main); watchdog("Bluetooth did not report its state")
    }
    private func watchdog(_ why: StaticString) {
        timeout?.cancel(); let generation = lifecycle.id
        let item = DispatchWorkItem { [weak self] in guard let self, self.lifecycle.accepts(generation) else { return }; self.recover(why) }
        timeout = item; DispatchQueue.main.asyncAfter(deadline: .now()+12, execute: item)
    }
    private func recover(_ why: StaticString) {
        journal.add(.radio, "radio.recover", reason: why); invalidate(); guard !sleeping else { return }; let delay = backoff.next(), generation = lifecycle.id
        journal.add(.radio, "radio.retry_scheduled", [(.seconds, Int(delay))]); status = "\(why). Retrying in \(Int(delay))s…"
        let item = DispatchWorkItem { [weak self] in guard let self, self.lifecycle.accepts(generation) else { return }; self.begin() }
        retry = item; DispatchQueue.main.asyncAfter(deadline: .now()+delay, execute: item)
    }
    private func inspect() {
        for (id, step) in gaps.expired(now: now) {
            switch step {
            case .encryptedSubscription: journal.add(.pairing, "gap.no_subscription_after_hint", peer: id, [(.seconds,12)])
            case .completeRecord: journal.add(.pairing, "gap.no_complete_record_after_subscription", link: id, [(.seconds,12)])
            }
        }
        session.expire(); guard !sleeping, phase == .ready, let manager else { return }
        if !manager.isAdvertising { recover("Advertising stopped"); return }
        if let t = stalledSince, now - t > 15 { recover("Bluetooth delivery stalled"); return }
        if let readySince, now - readySince >= 30 { backoff.clear() }
        // Reconcile missed disconnect callbacks (for example after radio interruption).
        if let subscribed = tx?.subscribedCentrals {
            let live = Set(subscribed.map(\.identifier))
            for (radio, link) in peers.byRadio where !live.contains(radio) { remove(radio, id: link.id) }
        }
    }
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard manager === peripheral, !sleeping else { return }; journal.add(.radio, "manager.state", reason: radioState, [(.state, peripheral.state.rawValue)])
        if peripheral.state == .poweredOn, phase != .waiting { return }
        timeout?.cancel(); timeout = nil
        if peripheral.state != .poweredOn, serviceInstance != nil {
            // Retire this manager entirely. Its untagged callbacks must not apply to a new service.
            begin(); return
        }
        switch peripheral.state {
        case .poweredOn:
            guard phase == .waiting else { return }; phase = .installing
            // No GATT-layer encryption required: Android↔macOS OS pairing is unreliable, and the app
            // already authenticates with an HMAC challenge-response. Bonds must never gate discovery.
            let input = CBMutableCharacteristic(type: Self.rxID, properties: [.write], value: nil, permissions: [.writeable])
            let output = CBMutableCharacteristic(type: Self.txID, properties: [.notify], value: nil, permissions: [])
            let discovery = CBMutableCharacteristic(type: Self.hintID, properties: [.read], value: nil, permissions: [.readable])
            let service = CBMutableService(type: Self.service, primary: true); service.characteristics = [input, output, discovery]
            rx = input; tx = output; hint = discovery; serviceInstance = service
            journal.add(.radio, "service.register"); status = "Preparing Bluetooth service…"; watchdog("Service registration timed out"); peripheral.add(service)
        case .poweredOff: status = "Bluetooth is off. Turn it on in System Settings."
        case .unauthorized: status = "Bluetooth permission denied. Allow Muninn in Privacy & Security → Bluetooth."
        case .unsupported: status = "This Mac cannot act as a Bluetooth LE peripheral."
        case .resetting: status = "Bluetooth is restarting…"; watchdog("Bluetooth reset timed out")
        case .unknown: status = "Checking Bluetooth readiness…"; watchdog("Bluetooth is not responding")
        @unknown default: status = "Bluetooth unavailable."
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard manager === peripheral, service.uuid == Self.service, phase == .installing, peripheral.state == .poweredOn else { return }
        if let error { journal.add(.radio, "service.register_failed", [(.errorCode, (error as NSError).code)]); recover("Could not register Bluetooth service"); return }; journal.add(.radio, "service.registered")
        phase = .advertising; watchdog("Advertising timed out")
        journal.add(.radio, "advertising.start"); peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service], CBAdvertisementDataLocalNameKey: scanLabel])
    }
    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard manager === peripheral, phase == .advertising else { return }
        if let error { journal.add(.radio, "advertising.failed", [(.errorCode, (error as NSError).code)]); recover("Could not start advertising"); return }; journal.add(.radio, "advertising.ready")
        timeout?.cancel(); timeout = nil; phase = .ready; readySince = now; status = "Ready • look for \(scanLabel) on your phone"
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let id = request.central.identifier
        func finish(_ code: CBATTError.Code, _ reason: StaticString) {
            journal.add(.pairing, "att.read", reason: reason, peer: id, [(.att,code.rawValue),(.offset,request.offset),(.bytes,request.value?.count ?? 0)])
            peripheral.respond(to: request, withResult: code)
        }
        guard manager === peripheral, peripheral.state == .poweredOn else { finish(.requestNotSupported,"inactive_manager"); return }
        guard hint != nil, matches(request.characteristic, Self.hintID) else { finish(.requestNotSupported,"not_hint"); return }
        guard request.offset == 0 else { finish(.invalidOffset,"invalid_offset"); return }
        guard let value = session.discoveryHint() else { finish(.unlikelyError,"pairing_store_unavailable"); return }
        request.value = value; finish(.success,session.paired == nil ? "hint_unpaired" : "hint_paired")
        if peers.byRadio[id] == nil { gaps.expect(.encryptedSubscription, id: id, now: now) }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        let id = central.identifier
        guard manager === peripheral, tx != nil, matches(characteristic, Self.txID) else { journal.add(.pairing,"subscription.ignored",reason:"inactive_or_wrong_characteristic",peer:id); return }
        guard let update = peers.replace(id, central) else { journal.add(.pairing,"subscription.ignored",reason:"capacity",peer:id); return }
        gaps.end(id); gaps.expect(.completeRecord, id:update.fresh, now:now)
        journal.add(.pairing,"subscription.accepted",peer:id,link:update.fresh,[(.mtu,central.maximumUpdateValueLength)])
        if let old = update.retired { retire(old) }
    }
    private func retire(_ id: UUID) { journal.add(.pairing,"link.retired",link:id,[(.bytes,buffers[id]?.pendingBytes ?? 0)]); gaps.end(id); buffers[id] = nil; fifo.clear(id); session.disconnected(id); if fifo.count == 0 { stalledSince = nil } }
    private func remove(_ radio: UUID, id: UUID) { if peers.remove(radio, matching: id) != nil { retire(id); flush() } }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard manager === peripheral, tx != nil, matches(characteristic, Self.txID), let link = peers.byRadio[central.identifier] else { return }
        // Some stacks reuse the central UUID. Ignore an old unsubscribe if a current subscription is still present.
        if tx?.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) == true { journal.add(.io,"subscription.unsubscribe_still_listed",peer:central.identifier,link:link.id); return }; journal.add(.pairing,"subscription.unsubscribed",peer:central.identifier,link:link.id)
        remove(central.identifier, id: link.id)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        func reject(_ req: CBATTRequest, _ code: CBATTError.Code, _ reason: StaticString) {
            journal.add(.pairing,"att.write_rejected",reason:reason,peer:req.central.identifier,
                        link:peers.byRadio[req.central.identifier]?.id,[(.att,code.rawValue),(.offset,req.offset),(.bytes,req.value?.count ?? 0)])
            peripheral.respond(to: first, withResult: code)
        }
        guard manager === peripheral, peripheral.state == .poweredOn else { reject(first,.requestNotSupported,"inactive_manager"); return }
        var validated: [(UUID, Data)] = [], records = 0
        for req in requests {
            guard rx != nil, matches(req.characteristic, Self.rxID) else { reject(req,.requestNotSupported,"wrong_characteristic"); return }
            guard req.offset == 0 else { reject(req,.requestNotSupported,"invalid_offset"); return }
            guard let link = peers.byRadio[req.central.identifier] else { reject(req,.insufficientAuthorization,"tx_not_subscribed"); return }
            guard let data = req.value, (1...20).contains(data.count) else { reject(req,.invalidAttributeValueLength,"chunk_size"); return }
            records += data.filter { $0 == 10 }.count; validated.append((link.id, data))
        }
        guard fifo.canReply(toLines: records) else { reject(first,.insufficientResources,"reply_capacity"); return }
        peripheral.respond(to: first, withResult: .success)
        for (id, bytes) in validated {
            guard peers.link(id: id) != nil else { continue }; var buffer = buffers[id] ?? RecordBuffer()
            let quietPing = session.active == id && buffer.pendingBytes == 0 && bytes == Data("PING\n".utf8)
            if !quietPing { journal.add(.io,"att.write_accepted",link:id,[(.att,0),(.offset,0),(.bytes,bytes.count)]) }
            buffer.append(bytes) { line in
                guard self.peers.link(id: id) != nil else { return }
                self.gaps.end(id)
                let kind = line.map(ConnectionJournal.Record.init(classifying:)) ?? .unknown
                if !quietPing { self.journal.add(kind == .pair || kind == .unknown ? .pairing : .io,"record.assembled",reason:line == nil ? "malformed_or_oversized" : "complete",link:id,record:kind) }
                if let line { self.session.handle(line, from: id) } else { self.reply(to: id, record: "DENY") }
            }
            if peers.link(id: id) != nil { buffers[id] = buffer; if buffer.pendingBytes > 0 { journal.add(.io,"record.partial",link:id,[(.bytes,buffer.pendingBytes)]) } }
        }
    }
    private func reply(to id: UUID, record: String) {
        guard let peer = peers.link(id: id) else { journal.add(.io,"reply.dropped",reason:"retired_link",link:id); return }
        let ticket = record == "OK" ? session.pendingOKID(for: id) : nil
        guard record != "OK" || ticket != nil else { return }
        let wire = session.encryptOutgoing(record, to: id) ?? record
        guard fifo.enqueue(peer: id, record: wire, ticket: ticket, mtu: peer.central.maximumUpdateValueLength) else { recover("Bluetooth queue limit reached"); return }
        let kind = ConnectionJournal.Record(classifying: record)
        if kind == .pong { journal.healthyHeartbeat(link:id) }
        else { journal.add(kind == .deny || kind == .ok || kind == .busy ? .pairing : .io,"reply.enqueued",link:id,record:kind,[(.queued,fifo.count)]) }
        flush()
    }
    private func flush() {
        guard let tx, let manager, manager.state == .poweredOn else { return }; let before = fifo.count
        fifo.drain(isCurrent: { chunk in
            self.peers.link(id: chunk.peer) != nil && (chunk.ticket == nil || self.session.pendingOKID(for: chunk.peer) == chunk.ticket)
        }, send: { chunk in
            guard let central = self.peers.link(id: chunk.peer)?.central else { return false }
            let sent = manager.updateValue(chunk.data, for: tx, onSubscribedCentrals: [central])
            if !sent || chunk.data != Data("PONG\n".utf8) { self.journal.add(.io, sent ? "notify.chunk_submitted" : "notify.backpressure",link:chunk.peer,[(.bytes,chunk.data.count)]) }; return sent
        }, completed: { self.session.sentOK(to: $0, ticket: $1) })
        if fifo.count == 0 { stalledSince = nil } else if stalledSince == nil || fifo.count < before { stalledSince = now }
    }
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { if manager === peripheral { journal.add(.io,"notify.credit_ready",[(.queued,fifo.count)]); flush() } }
}
