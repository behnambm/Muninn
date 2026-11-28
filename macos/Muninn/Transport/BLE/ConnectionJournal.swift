import Foundation

/// Observe gaps without imposing protocol timeouts or guessing whether the OS refused a bond.
struct CallbackGaps {
    enum Waiting { case encryptedSubscription, completeRecord }
    private var deadlines: [UUID: (Waiting, TimeInterval)] = [:]
    mutating func expect(_ step: Waiting, id: UUID, now: TimeInterval) {
        if deadlines[id]?.0 == step { return }
        if deadlines[id] == nil, deadlines.count >= 32 { return }
        deadlines[id] = (step, now + 12)
    }
    mutating func end(_ id: UUID) { deadlines.removeValue(forKey: id) }
    mutating func expired(now: TimeInterval) -> [(UUID, Waiting)] {
        let expired = deadlines.filter { $0.value.1 <= now }; for id in expired.keys { end(id) }
        return expired.map { ($0.key, $0.value.0) }
    }
}

/// Main-queue only. No disk, system logging, telemetry or general-purpose message-string API.
/// Separate budgets keep regular ATT traffic and radio retries from displacing pairing decisions.
final class ConnectionJournal {
    enum Lane: String, CaseIterable { case radio, pairing, io }
    enum Metric: String { case att, offset, bytes, records, queued, chunks, mtu, seconds, state, errorCode, visible, keyWindow }
    enum Record: String {
        case pair, probe, resume, test, ping, pong, challenge, ok, deny, busy, expired, unpaired, received, unknown
        init(classifying line: String) {
            switch line.split(separator: " ", maxSplits: 1).first {
            case "PAIR": self = .pair; case "PROBE": self = .probe; case "RESUME": self = .resume
            case "TEST": self = .test; case "PING": self = .ping; case "PONG": self = .pong
            case "CHALLENGE": self = .challenge; case "OK": self = .ok; case "DENY": self = .deny
            case "BUSY": self = .busy; case "EXPIRED": self = .expired; case "UNPAIRED": self = .unpaired
            case "RECEIVED": self = .received; default: self = .unknown
            }
        }
    }
    private struct Row {
        let seq: Int, utc: Date, elapsed: TimeInterval, fields: String
        var repeats = 1
    }
    private var rows: [Lane: [Row]] = [:], omitted: [Lane: Int] = [:]
    private var aliases: [UUID: Int] = [:], aliasOrder: [UUID] = []
    private var seq = 0, aliasSerial = 0, epoch = 0
    private var lastPair: [Row] = [], lastGap: [Row] = []
    private var pinnedLink: UUID?
    private var heartbeatCount = 0, lastHeartbeatSample: TimeInterval?
    func healthyHeartbeat(link: UUID) {
        heartbeatCount += 1; let now = uptime()
        guard lastHeartbeatSample.map({ now - $0 >= 300 }) ?? true else { return }
        lastHeartbeatSample = now; add(.io, "heartbeat.reply_queued_sample", link: link)
    }
    private func recent(_ n: Int) -> [Row] { Array(rows.values.flatMap({ $0 }).sorted { $0.seq < $1.seq }.suffix(n)) }
    private let capacity: Int
    private let wall: () -> Date, uptime: () -> TimeInterval, start: TimeInterval
    private let utc: ISO8601DateFormatter
    init(capacityPerLane: Int = 128, wall: @escaping () -> Date = Date.init,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        capacity = max(1, min(capacityPerLane, 256)); self.wall = wall; self.uptime = uptime; start = uptime()
        utc = ISO8601DateFormatter(); utc.timeZone = TimeZone(secondsFromGMT: 0)
        utc.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        add(.radio, "app.start")
    }
    func advanceEpoch() { epoch += 1; aliases.removeAll(); aliasOrder.removeAll(); add(.radio, "manager.epoch") }
    private func alias(_ id: UUID) -> Int {
        if let number = aliases[id] { return number }
        if aliasOrder.count >= 64 { aliases.removeValue(forKey: aliasOrder.removeFirst()) }
        aliasSerial += 1; aliases[id] = aliasSerial; aliasOrder.append(id); return aliasSerial
    }
    func add(_ lane: Lane, _ event: StaticString, reason: StaticString? = nil, peer: UUID? = nil, link: UUID? = nil,
             record: Record? = nil, _ numbers: [(Metric, Int)] = []) {
        var fields = "epoch=E\(epoch) lane=\(lane.rawValue) event=\(event)"
        if let peer { fields += " peer=P\(alias(peer))" }; if let link { fields += " link=L\(alias(link))" }
        if let reason { fields += " reason=\(reason)" }; if let record { fields += " record=\(record.rawValue)" }
        for (key, n) in numbers { fields += " \(key.rawValue)=\(n)" }
        let t = uptime() - start
        if var last = rows[lane]?.last, last.seq == seq, last.fields == fields, t - last.elapsed < 3 {
            last.repeats += 1; rows[lane]![rows[lane]!.count - 1] = last; return
        }
        if rows[lane, default: []].count == capacity { omitted[lane, default: 0] += rows[lane]!.removeFirst().repeats }
        seq += 1; let row = Row(seq: seq, utc: wall(), elapsed: t, fields: fields); rows[lane, default: []].append(row)
        if record == .pair { pinnedLink = link; lastPair = recent(24) }
        else if lane == .pairing, let link, pinnedLink == link, lastPair.count < 40 { lastPair.append(row) }
        if String(describing: event).hasPrefix("gap.") || String(describing: event) == "att.write_rejected" { lastGap = recent(16) }
    }
    /// The only variable display strings accepted here are a generated scan label and numeric app version.
    func snapshot(label: String, state: StaticString, pairing: StaticString, version: String) -> String {
        let labelOK = label.range(of: #"^M-[A-F0-9]{4}$"#, options: .regularExpression) != nil && label.utf8.count == 6
        let versionOK = version.count <= 20 && version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var result = ["Muninn Mac connection logs v1 | app=\(versionOK ? version : "unknown") os=\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                      "snapshot=\(utc.string(from: wall())) elapsedMs=\(Int((uptime()-start)*1000)) epoch=E\(epoch) label=\(labelOK ? label : "unavailable") radio=\(state) pairing=\(pairing)",
                      "CoreBluetooth does not report Android scanning, taps, physical connect attempts, or OS bond/CCCD failures before an ATT or subscription callback. Silence is not a denial. Show the phone log for the same UTC interval.",
                      "retainedPerLane=\(capacity) healthyHeartbeatReplies=\(heartbeatCount) evicted=" + Lane.allCases.map { "\($0.rawValue):\(omitted[$0, default: 0])" }.joined(separator: ",")]
        // Merge pinned rows by sequence, so history remains ordered even if the wall clock jumps.
        var retained: [Int: Row] = [:]
        for r in lastGap + lastPair { retained[r.seq] = r }; for bucket in rows.values { for r in bucket { retained[r.seq] = r } }
        for row in retained.values.sorted(by: { $0.seq < $1.seq }) {
            result.append("seq=\(row.seq) utc=\(utc.string(from: row.utc)) elapsedMs=\(Int(row.elapsed*1000)) \(row.fields)" + (row.repeats > 1 ? " repeats=\(row.repeats)" : ""))
        }
        return result.joined(separator: "\n")
    }
}
