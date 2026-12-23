import Foundation

/// Studio's Activity tab: the live channels, the scheduled tasks with Run now, and the sent mail. Looking at any of it makes
/// and changes nothing of the app's.
extension Studio {
    /// Where mails and runs are kept; nil without a project's folder.
    var store: ActivityStore? { project.map { ActivityStore(cacheDir: $0.cacheDir) } }

    // MARK: Live Hub

    func live() -> LynValue {
        let transport = Live.transport, history = transport as? any LiveHistory
        var kept: (events: [KeptEvent], channels: [String])?, problem = LynValue.null
        do {
            guard let history else { throw LynFrameworkError("\(type(of: transport)) is the app's own: Lyn can't list its events") }
            kept = try history.kept(50)
        } catch { problem = .string(Mask.message(error)) }

        let followers = LivePush.shared.isOn ? LivePush.shared.followers : nil // (pages that ask now and then can't be counted)
        var listed: Set<String> = [], channels: [LynValue] = []
        func add(_ name: String, _ isPattern: Bool) {
            guard listed.insert(name).inserted else { return }
            let count = followers.map { all in isPattern ? all.filter { Live.matches($0.key, pattern: name) }.reduce(0) { $0 + $1.value } : all[name] ?? 0 }
            channels.append(["name": .string(name), "pattern": .bool(isPattern), "subscribers": count.map { .int(Int64($0)) } ?? .null])
        }
        for name in Live.registered { add(name, Live.isPattern(name)) }
        for name in kept?.channels ?? [] { add(name, false) }
        for name in (followers ?? [:]).keys.sorted() { add(name, false) }

        return [
            "transport": .string(history?.kind ?? "\(type(of: transport))"), "scope": history?.isShared ?? false ? "shared" : "process", "history": "all", "payloads": true, "error": problem,
            "channels": .array(Array(channels.prefix(200))),
            "events": kept.map { k in
                .array(k.events.map { e in
                    [
                        "id": LynValue.int(e.id).pageSafe, "channel": .string(e.channel), "event": .string(e.event), "payload": .string(Mask.start(e.payload, 8 << 10)),
                        "createdAt": e.createdAt.map { .int($0) } ?? .null
                    ]
                })
            } ?? .null
        ]
    }

    func liveSend(_ body: JsonBody) throws -> LynValue {
        let channel = try body.trimmed("channel"), json = try body.text("payload")
        if channel.isEmpty { throw RpcError("A channel is required", status: 400) }
        if Live.isPattern(channel) { throw RpcError("\"\(Mask.cut(channel, 100))\" stands for many channels: write the name of one", status: 422) }
        if json.utf8.count > 64 << 10 { throw RpcError("\"payload\" is longer than 64 KiB", status: 422) }
        let isBlank = json.utf8.allSatisfy { [0x20, 0x09, 0x0A, 0x0D].contains($0) }
        guard let payload = isBlank ? .null : try? LynValue.parseJSON(json, maxDepth: 100) else { throw RpcError("\"payload\" isn't valid JSON", status: 422) }
        do { try Live.send(channel: channel, payload: payload) } catch {
            ErrorLog.report(error, at: "live/send in Lyn Studio")
            throw LynFrameworkError("The event wasn't published: the server's log says why")
        }
        return ["ok": true, "registered": .bool(Live.isRegistered(channel))]
    }

    // MARK: Schedules

    func schedules() -> LynValue {
        let keeping = ActivityStore.keeping(), kept = keeping?.runs() ?? [:], now = Date()
        let all = Schedule.list(), keys = ActivityStore.taskKeys(all.map(\.name))
        return ["scope": keeping == nil ? "process" : "shared", "tasks": .array(all.enumerated().map { i, t in
            let here = t.known.current, there = kept[keys[i]]
            var last = here.last
            if let other = there?.last, last.map({ other.startedAt >= $0.startedAt }) ?? true { last = other }
            return [
                "id": .string(RunNow.id(i, t)), "name": .string(t.name), "description": t.description.isEmpty ? .null : .string(t.description), "expression": .string(t.expression),
                "timezone": .string(t.timeZone.identifier == "GMT" ? "UTC" : t.timeZone.identifier), "problem": t.problem.map { .string(Mask.message($0)) } ?? .null,
                "nextRun": t.problem == nil ? t.cron.nextRunDate(after: now, timeZone: t.timeZone).map { .int(Int64($0.timeIntervalSince1970)) } ?? .null : .null,
                "running": .bool(here.going > 0 || there?.isRunning ?? false), "lastRun": last?.json ?? .null
            ]
        })]
    }

    func runTask(_ body: JsonBody) throws -> LynValue {
        let id = try body.text("id")
        if id.isEmpty { throw RpcError("An id is required", status: 400) }
        guard let (_, task) = RunNow.find(id) else { throw RpcError("No task has this id", status: 404) }
        return RunNow.start(id, task, store ?? ActivityStore(cacheDir: FilePermissions.temporary("lyn-swift"))).json
    }

    // MARK: Sent Mail

    private static let inList = ["id", "sentAt", "to", "recipients", "subject", "transport", "status", "error"]

    func mail() -> LynValue {
        ["scope": "shared", "messages": .array((store?.mails() ?? []).map { m in .object(OrderedMap(Self.inList.map { ($0, m[$0] ?? .null) })) })]
    }

    func mailMessage(_ request: Request) throws -> LynValue {
        let id = request.query["id"] ?? ""
        if id.isEmpty { throw RpcError("An id is required", status: 400) }
        // Looked for among those that are kept: what a request says is never a part of a path
        guard let found = store?.mails().first(where: { $0["id"]?.stringValue == id }) else { throw RpcError("This mail is no longer kept", status: 404) }
        return found
    }
}
