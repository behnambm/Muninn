import Foundation

@main struct ConnectionJournalTests {
    static func main() {
        var now = 0.0, wall = Date(timeIntervalSince1970: 1000), checks = 0
        func expect(_ result: @autoclosure () -> Bool, _ name: String) { precondition(result(), name); checks += 1 }
        let j = ConnectionJournal(capacityPerLane: 6, wall: { wall }, uptime: { now })
        let peer = UUID(), link = UUID(), privateName = "PersonalPhone", privateCode = "135792", token = String(repeating:"bc",count:16)
        func snapshot() -> String { j.snapshot(label:"M-ABCD",state:"powered off",pairing:"unpaired",version:"0.2.2") }
        let startup = snapshot(); expect(startup.contains("1970-01-01T00:16:40.000Z"),"UTC"); expect(startup.contains("radio=powered off pairing=unpaired"),"works without phone")
        expect(startup.contains("label=M-ABCD"),"cross-platform advertisement label"); j.advanceEpoch(); now += 1; wall.addTimeInterval(-30)
        j.add(.pairing,"att.read",reason:"hint_unpaired",peer:peer,[(.att,0),(.offset,0),(.bytes,1)])
        j.add(.pairing,"subscription.accepted",peer:peer,link:link); j.add(.io,"record.partial",link:link,[(.bytes,12)])
        j.add(.pairing,"record.assembled",link:link,record:.init(classifying:"PAIR \(token) \(privateName)"))
        j.add(.pairing,"pair.approval_requested",link:link)
        j.add(.io,"record.assembled",link:link,record:.init(classifying:"\(privateCode):private"))
        let first = snapshot(); expect(first.contains("record=pair"),"safe command type"); expect(first.contains("record=unknown"),"unknown not echoed")
        expect(![privateName,privateCode,token,peer.uuidString,link.uuidString].contains(where:first.contains),"raw contents and UUIDs never exported")
        expect(first.contains("peer=P1 link=L2"),"anonymous correlated peers"); expect(first.contains("elapsedMs=1000"),"relative monotonic clock")
        for _ in 0..<400 { j.healthyHeartbeat(link:link); now += 0.05 }
        expect(snapshot().components(separatedBy:"event=heartbeat.reply_queued_sample").count == 2,"idle traffic sampled"); expect(snapshot().contains("healthyHeartbeatReplies=400"),"heartbeat counter")
        j.add(.pairing,"att.write_rejected",reason:"tx_not_subscribed",peer:peer,[(.att,8),(.offset,0),(.bytes,20)])
        for i in 0..<300 { j.add(.radio,"manager.state",[(.state,i % 6)]); j.add(.io,"att.write_accepted",[(.bytes,i % 20+1)]); j.add(.pairing,"att.read",reason:"hint_paired",peer:peer,[(.offset,i)]) }
        let full = snapshot(); expect(full.contains("event=record.assembled record=pair") || full.contains("record=pair"),"retain real pairing context through retry flood"); expect(full.contains("reason=tx_not_subscribed"),"retain preapproval failure"); expect(full.contains("event=pair.approval_requested"),"keep result")
        let seqs = full.components(separatedBy:"\n").filter{$0.hasPrefix("seq=")}.map{Int($0.dropFirst(4).prefix(while:{$0 != " "}))!}
        expect(seqs == seqs.sorted() && seqs.count == Set(seqs).count,"chronological and deduplicated under wall-clock change"); expect(seqs.count <= 6*3+40+16,"bounded memory/export")
        expect(!j.snapshot(label:privateName,state:"off",pairing:"unpaired",version:privateName).contains(privateName),"no user strings in header")
        var gaps = CallbackGaps(); gaps.expect(.encryptedSubscription,id:peer,now:0); gaps.expect(.encryptedSubscription,id:peer,now:11)
        expect(gaps.expired(now:11).isEmpty,"no early timeout"); expect(gaps.expired(now:12).first?.1 == .encryptedSubscription,"missing encrypted subscription visible even with repeated reads"); expect(gaps.expired(now:13).isEmpty,"one observation per gap")
        gaps.expect(.completeRecord,id:link,now:14); gaps.end(link); expect(gaps.expired(now:40).isEmpty,"no spurious missing record after completion")
        print("PASS: \(checks) Mac diagnostic privacy, retention, timing and callback boundary checks")
    }
}
