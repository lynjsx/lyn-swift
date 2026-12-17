import Foundation

/// Full-stack SQLite-backed backend engine for `examples/coop` (BayaniCoop Multi-Purpose Cooperative),
/// matching `phpeir/examples/coop` 1:1 (all 14 SQLite tables, exact seeded members/loans/products/raffles/
/// vouchers/resolutions/treasury, flat & diminishing amortization math, governance quorum rules,
/// all RPCs, and all 7 HTTP endpoints including `/export/ledger.csv`).
public enum CoopDemo {
    private static let lock = NSRecursiveLock()
    private static let state = Locked<(dataDir: String, cachedDb: [String: LynValue]?)>(("", nil))

    public static func install(routes: RouteTable, projectDir: String) throws {
        let dataDir = Env.get("COOP_DATA_DIR") ?? (projectDir as NSString).appendingPathComponent("data")
        try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        state.withLock { $0 = (dataDir, nil) }

        let dbPath = (dataDir as NSString).appendingPathComponent("coop.sqlite")
        _ = try Db.connect("sqlite:\(dbPath)")
        try migrateAndSeed()
        configureAuth()

        routes.clear()
        routes.navigationMode = "spa"
        registerEndpointsAndAdmin(routes: routes)
        registerRpcs()
        registerPages(routes: routes)
    }

    // MARK: - Schema & JSON Store Layer (exact 14 SQLite tables)

    private static func migrateAndSeed() throws {
        let stmts = [
            "CREATE TABLE IF NOT EXISTS coop_state (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS sessions (sid TEXT PRIMARY KEY, member_id INTEGER NULL, created_at TEXT NULL, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS members (id INTEGER PRIMARY KEY, member_no TEXT, full_name TEXT, email TEXT, status TEXT, is_director INTEGER DEFAULT 0, board_role TEXT, is_employee INTEGER DEFAULT 0, staff_role TEXT, share_capital REAL DEFAULT 0, savings_balance REAL DEFAULT 0, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS loan_configs (id INTEGER PRIMARY KEY, code TEXT, name TEXT, category TEXT, interest_rate REAL DEFAULT 0, max_amount REAL DEFAULT 0, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS loans (id INTEGER PRIMARY KEY, loan_no TEXT, member_id INTEGER, config_id INTEGER, principal REAL DEFAULT 0, balance REAL DEFAULT 0, status TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS co_maker_requests (id INTEGER PRIMARY KEY, loan_id INTEGER, co_maker_id INTEGER, status TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS store_products (id INTEGER PRIMARY KEY, sku TEXT, name TEXT, category TEXT, price REAL DEFAULT 0, stock INTEGER DEFAULT 0, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS store_orders (id INTEGER PRIMARY KEY, order_no TEXT, member_id INTEGER, total REAL DEFAULT 0, status TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS petty_cash_vouchers (id INTEGER PRIMARY KEY, voucher_no TEXT, amount REAL DEFAULT 0, status TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS petty_cash_replenishments (id INTEGER PRIMARY KEY, amount REAL DEFAULT 0, status TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS board_resolutions (id INTEGER PRIMARY KEY, resolution_no TEXT, title TEXT, status TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS raffles (id INTEGER PRIMARY KEY, title TEXT, ticket_price REAL DEFAULT 0, status TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS savings_txns (id INTEGER PRIMARY KEY, member_id INTEGER, type TEXT, amount REAL DEFAULT 0, balance_after REAL DEFAULT 0, created_at TEXT, payload TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS audit_logs (id INTEGER PRIMARY KEY, actor_id INTEGER, action TEXT, entity TEXT, created_at TEXT, payload TEXT NOT NULL)"
        ]
        for s in stmts { try Db.execute(s) }

        let hasState = !((try? Db.query("SELECT key FROM coop_state WHERE key = 'nextIds'")) ?? []).isEmpty
        if !hasState {
            let seed = createSeedData()
            try saveDb(seed)
        }
    }

    private static let tableCollections: [(key: String, table: String)] = [
        ("members", "members"),
        ("loanConfigs", "loan_configs"),
        ("loans", "loans"),
        ("coMakerRequests", "co_maker_requests"),
        ("storeProducts", "store_products"),
        ("storeOrders", "store_orders"),
        ("boardResolutions", "board_resolutions"),
        ("raffles", "raffles"),
        ("savingsTxns", "savings_txns"),
        ("auditLogs", "audit_logs")
    ]

    public static func loadDb() -> [String: LynValue] {
        lock.lock(); defer { lock.unlock() }
        if let cached = state.current.cachedDb { return cached }
        var db: [String: LynValue] = [:]
        let stateRows = (try? Db.query("SELECT key, value FROM coop_state")) ?? []
        for r in stateRows {
            if let k = r["key"]?.stringValue, let raw = r["value"]?.stringValue, let parsed = try? LynValue.parseJSON(raw) {
                db[k] = parsed
            }
        }
        for (key, table) in tableCollections {
            let rows = (try? Db.query("SELECT payload FROM \(table) ORDER BY id ASC")) ?? []
            db[key] = .array(rows.compactMap { $0["payload"]?.stringValue.flatMap { try? LynValue.parseJSON($0) } })
        }
        var pc = db["pettyCash"]?.dictionaryValue ?? [:]
        let vRows = (try? Db.query("SELECT payload FROM petty_cash_vouchers ORDER BY id ASC")) ?? []
        pc["vouchers"] = .array(vRows.compactMap { $0["payload"]?.stringValue.flatMap { try? LynValue.parseJSON($0) } })
        let rRows = (try? Db.query("SELECT payload FROM petty_cash_replenishments ORDER BY id ASC")) ?? []
        pc["replenishments"] = .array(rRows.compactMap { $0["payload"]?.stringValue.flatMap { try? LynValue.parseJSON($0) } })
        db["pettyCash"] = .object(pc)

        let sRows = (try? Db.query("SELECT sid, payload FROM sessions")) ?? []
        var sessMap = OrderedMap()
        for sr in sRows {
            if let sid = sr["sid"]?.stringValue, let raw = sr["payload"]?.stringValue, let v = try? LynValue.parseJSON(raw) {
                sessMap[sid] = v
            }
        }
        db["sessions"] = .object(sessMap)
        state.withLock { $0.cachedDb = db }
        return db
    }

    public static func saveDb(_ db: [String: LynValue]) throws {
        lock.lock(); defer { lock.unlock() }
        try Db.transaction(immediate: true) {
            for k in ["nextIds", "treasury"] {
                if let v = db[k] {
                    try Db.execute("INSERT OR REPLACE INTO coop_state (key, value) VALUES (?, ?)", [.string(k), .string(v.toJSONString())])
                }
            }
            if var pc = db["pettyCash"]?.dictionaryValue {
                let vouchers = pc["vouchers"]?.arrayValue ?? []
                let repls = pc["replenishments"]?.arrayValue ?? []
                pc.removeValue(forKey: "vouchers")
                pc.removeValue(forKey: "replenishments")
                try Db.execute("INSERT OR REPLACE INTO coop_state (key, value) VALUES ('pettyCash', ?)", [.string(LynValue.object(pc).toJSONString())])
                try Db.execute("DELETE FROM petty_cash_vouchers")
                for v in vouchers {
                    try Db.execute("INSERT INTO petty_cash_vouchers (id, voucher_no, amount, status, payload) VALUES (?, ?, ?, ?, ?)", [v["id"] ?? .int(0), v["voucherNumber"] ?? .string(""), v["amount"] ?? .double(0), v["status"] ?? .string(""), .string(v.toJSONString())])
                }
                try Db.execute("DELETE FROM petty_cash_replenishments")
                for r in repls {
                    try Db.execute("INSERT INTO petty_cash_replenishments (id, amount, status, payload) VALUES (?, ?, 'completed', ?)", [r["id"] ?? .int(0), r["amount"] ?? .double(0), .string(r.toJSONString())])
                }
            }
            try Db.execute("DELETE FROM members")
            for m in db["members"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO members (id, member_no, full_name, email, status, is_director, board_role, is_employee, staff_role, share_capital, savings_balance, payload) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [m["id"] ?? .int(0), m["memberCode"] ?? .string(""), m["name"] ?? .string(""), m["email"] ?? .string(""), m["status"] ?? .string(""), .int((m["isDirector"]?.boolValue == true) ? 1 : 0), m["boardRole"] ?? .string("none"), .int((m["isEmployee"]?.boolValue == true) ? 1 : 0), m["staffRole"] ?? .string("none"), m["shareCapital"] ?? .double(0), m["regularSavings"] ?? .double(0), .string(m.toJSONString())])
            }
            try Db.execute("DELETE FROM loan_configs")
            for c in db["loanConfigs"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO loan_configs (id, code, name, category, interest_rate, max_amount, payload) VALUES (?, ?, ?, ?, ?, ?, ?)", [c["id"] ?? .int(0), c["code"] ?? .string(""), c["name"] ?? .string(""), c["interestMethod"] ?? .string(""), c["annualRate"] ?? .double(0), c["maxAmount"] ?? .double(0), .string(c.toJSONString())])
            }
            try Db.execute("DELETE FROM loans")
            for l in db["loans"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO loans (id, loan_no, member_id, config_id, principal, balance, status, payload) VALUES (?, ?, ?, ?, ?, ?, ?, ?)", [l["id"] ?? .int(0), l["loanNumber"] ?? .string(""), l["memberId"] ?? .int(0), l["configId"] ?? .int(0), l["principal"] ?? .double(0), l["remainingBalance"] ?? .double(0), l["status"] ?? .string(""), .string(l.toJSONString())])
            }
            try Db.execute("DELETE FROM co_maker_requests")
            for cm in db["coMakerRequests"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO co_maker_requests (id, loan_id, co_maker_id, status, payload) VALUES (?, ?, ?, ?, ?)", [cm["id"] ?? .int(0), cm["loanId"] ?? .int(0), cm["coMakerId"] ?? .int(0), cm["status"] ?? .string(""), .string(cm.toJSONString())])
            }
            try Db.execute("DELETE FROM store_products")
            for p in db["storeProducts"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO store_products (id, sku, name, category, price, stock, payload) VALUES (?, ?, ?, ?, ?, ?, ?)", [p["id"] ?? .int(0), p["sku"] ?? .string(""), p["name"] ?? .string(""), p["category"] ?? .string(""), p["memberPrice"] ?? .double(0), p["stock"] ?? .int(0), .string(p.toJSONString())])
            }
            try Db.execute("DELETE FROM store_orders")
            for o in db["storeOrders"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO store_orders (id, order_no, member_id, total, status, payload) VALUES (?, ?, ?, ?, ?, ?)", [o["id"] ?? .int(0), o["orderNumber"] ?? .string(""), o["memberId"] ?? .int(0), o["totalAmount"] ?? .double(0), o["status"] ?? .string(""), .string(o.toJSONString())])
            }
            try Db.execute("DELETE FROM board_resolutions")
            for r in db["boardResolutions"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO board_resolutions (id, resolution_no, title, status, payload) VALUES (?, ?, ?, ?, ?)", [r["id"] ?? .int(0), r["code"] ?? .string(""), r["title"] ?? .string(""), r["status"] ?? .string(""), .string(r.toJSONString())])
            }
            try Db.execute("DELETE FROM raffles")
            for rf in db["raffles"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO raffles (id, title, ticket_price, status, payload) VALUES (?, ?, 0, ?, ?)", [rf["id"] ?? .int(0), rf["title"] ?? .string(""), rf["status"] ?? .string(""), .string(rf.toJSONString())])
            }
            try Db.execute("DELETE FROM savings_txns")
            for tx in db["savingsTxns"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO savings_txns (id, member_id, type, amount, balance_after, created_at, payload) VALUES (?, ?, ?, ?, ?, ?, ?)", [tx["id"] ?? .int(0), tx["memberId"] ?? .int(0), tx["txnType"] ?? .string(""), tx["amount"] ?? .double(0), tx["balanceAfter"] ?? .double(0), tx["createdAt"] ?? .string(""), .string(tx.toJSONString())])
            }
            try Db.execute("DELETE FROM audit_logs")
            for al in db["auditLogs"]?.arrayValue ?? [] {
                try Db.execute("INSERT INTO audit_logs (id, actor_id, action, entity, created_at, payload) VALUES (?, ?, ?, ?, ?, ?)", [al["id"] ?? .int(0), al["actorId"] ?? .int(0), al["action"] ?? .string(""), al["target"] ?? .string(""), al["createdAt"] ?? .string(""), .string(al.toJSONString())])
            }
        }
        state.withLock { $0.cachedDb = db }
    }

    private static func nextId(_ db: inout [String: LynValue], key: String) -> Int {
        var ids = db["nextIds"]?.dictionaryValue ?? [:]
        let cur = ids[key]?.intValue ?? 1
        ids[key] = .int(Int64(cur + 1))
        db["nextIds"] = .object(ids)
        return cur
    }

    private static func pushAudit(_ db: inout [String: LynValue], actor: [String: LynValue], action: String, target: String, note: String = "") {
        let id = nextId(&db, key: "audit")
        let entry: LynValue = .object([
            ("id", .int(Int64(id))),
            ("actorId", actor["id"] ?? .int(0)),
            ("actorName", actor["name"] ?? .string("System")),
            ("action", .string(action)),
            ("target", .string(target)),
            ("note", .string(note)),
            ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))
        ])
        var logs = db["auditLogs"]?.arrayValue ?? []
        logs.insert(entry, at: 0)
        if logs.count > 200 { logs = Array(logs.prefix(200)) }
        db["auditLogs"] = .array(logs)
    }

    // MARK: - Loan Amortization Math (exact phpeir diminishing & flat formulas)

    public static func computeQuote(config: [String: LynValue], principal: Double, termMonths: Int, downPayment: Double = 0) -> [String: LynValue] {
        let p = max(0, principal)
        let n = max(1, termMonths)
        let annualRate = (config["annualRate"]?.doubleValue ?? 12.0) / 100.0
        let feePct = config["processingFeePct"]?.doubleValue ?? 2.0
        let method = (config["interestMethod"]?.stringValue ?? "diminishing").lowercased()
        let fee = DemoBootstrap.round2(p * (feePct / 100.0))
        let netProceeds = DemoBootstrap.round2(max(0, p - fee))
        let monthly: Double
        let totalInterest: Double
        if method == "flat" {
            totalInterest = DemoBootstrap.round2(p * annualRate * (Double(n) / 12.0))
            monthly = DemoBootstrap.round2((p + totalInterest) / Double(n))
        } else {
            let r = annualRate / 12.0
            if r <= 0 {
                monthly = DemoBootstrap.round2(p / Double(n))
                totalInterest = 0
            } else {
                let factor = pow(1.0 + r, Double(n))
                monthly = DemoBootstrap.round2((p * r * factor) / (factor - 1.0))
                totalInterest = DemoBootstrap.round2(max(0, monthly * Double(n) - p))
            }
        }
        let totalPayable = DemoBootstrap.round2(p + totalInterest)
        return [
            "principal": .double(DemoBootstrap.round2(p)),
            "downPayment": .double(DemoBootstrap.round2(downPayment)),
            "termMonths": .int(Int64(n)),
            "annualRate": .double(config["annualRate"]?.doubleValue ?? 12.0),
            "interestMethod": .string(method),
            "processingFee": .double(fee),
            "netProceeds": .double(netProceeds),
            "monthlyPayment": .double(monthly),
            "totalInterest": .double(totalInterest),
            "totalPayable": .double(totalPayable)
        ]
    }

    public static func buildSchedule(config: [String: LynValue], principal: Double, termMonths: Int, startDateIso: String) -> [LynValue] {
        let q = computeQuote(config: config, principal: principal, termMonths: termMonths)
        let monthly = q["monthlyPayment"]?.doubleValue ?? 0
        let method = (config["interestMethod"]?.stringValue ?? "diminishing").lowercased()
        let r = ((config["annualRate"]?.doubleValue ?? 12.0) / 100.0) / 12.0
        var rem = principal
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = RosterDemo.parseDate(startDateIso) ?? Date()
        var rows: [LynValue] = []
        for m in 1...max(1, termMonths) {
            let due = DemoBootstrap.formatDate(cal.date(byAdding: .month, value: m, to: start) ?? start)
            let interest: Double
            var prin: Double
            if method == "flat" {
                interest = DemoBootstrap.round2((q["totalInterest"]?.doubleValue ?? 0) / Double(termMonths))
                prin = m == termMonths ? DemoBootstrap.round2(rem) : DemoBootstrap.round2(principal / Double(termMonths))
            } else {
                interest = DemoBootstrap.round2(rem * r)
                prin = m == termMonths ? DemoBootstrap.round2(rem) : DemoBootstrap.round2(max(0, monthly - interest))
            }
            let total = DemoBootstrap.round2(prin + interest)
            rem = DemoBootstrap.round2(max(0, rem - prin))
            rows.append(.object([
                ("installment", .int(Int64(m))),
                ("dueDate", .string(due)),
                ("principal", .double(prin)),
                ("interest", .double(interest)),
                ("total", .double(total)),
                ("endingBalance", .double(rem)),
                ("paid", .bool(false)),
                ("paidAt", .null)
            ]))
        }
        return rows
    }

    // MARK: - Exact Seed Data (`phpeir/examples/coop/ui/Data/store.lyn`)

    private static func createSeedData() -> [String: LynValue] {
        let pwHash = Auth.hash("coop1234")
        func member(_ id: Int, _ code: String, _ name: String, _ email: String, _ status: String, _ isEmp: Bool, _ staffRole: String, _ salary: Double, _ isDir: Bool, _ boardRole: String, _ cbu: Double, _ reg: Double, _ td: Double, _ pts: Int, _ pledge: Double, _ dept: String, _ phone: String, _ addr: String, _ created: String = "2025-01-10T09:00:00.000Z", _ approvedBy: String? = "Founding Assembly") -> LynValue {
            .object([
                ("id", .int(Int64(id))), ("memberCode", .string(code)), ("name", .string(name)), ("email", .string(email)),
                ("passwordHash", .string(pwHash)), ("status", .string(status)),
                ("isEmployee", .bool(isEmp)), ("staffRole", .string(staffRole)), ("monthlySalary", .double(salary)),
                ("isDirector", .bool(isDir)), ("boardRole", .string(boardRole)),
                ("shareCapital", .double(cbu)), ("regularSavings", .double(reg)), ("timeDeposit", .double(td)),
                ("rewardPoints", .int(Int64(pts))), ("pledgedShareCapital", .double(pledge)),
                ("department", .string(dept)), ("phone", .string(phone)), ("address", .string(addr)),
                ("createdAt", .string(created)), ("approvedBy", approvedBy.map { .string($0) } ?? .null),
                ("approvedAt", approvedBy != nil ? .string(created) : .null)
            ])
        }

        let members: [LynValue] = [
            member(1, "COOP-2026-001", "Elena Santos", "elena@coop.local", "active", false, "none", 0, true, "chair", 85000, 42000, 50000, 420, 0, "Executive Governance", "0917-555-0101", "14 Mabini St, Quezon City"),
            member(2, "COOP-2026-002", "Marco Reyes", "marco@coop.local", "active", true, "loan_officer", 38000, false, "none", 45000, 26500, 15000, 210, 0, "Credit & Loans Desk", "0917-555-0102", "88 Rizal Ave, Pasig City"),
            member(3, "COOP-2026-003", "Carla Mendoza", "carla@coop.local", "active", false, "none", 0, false, "none", 32000, 19800, 10000, 185, 0, "Operations", "0917-555-0103", "22 Katipunan Rd, Quezon City"),
            member(4, "COOP-2026-004", "David Lim", "david@coop.local", "active", true, "accountant", 44000, true, "treasurer", 72000, 54000, 40000, 340, 0, "Treasury & Audit", "0917-555-0104", "5 Ayala Ext, Makati City"),
            member(5, "COOP-2026-005", "Sofia Cruz", "sofia@coop.local", "active", true, "store_clerk", 29500, false, "none", 28000, 14200, 0, 160, 0, "Coop Mart & Petty Cash", "0917-555-0105", "41 Shaw Blvd, Mandaluyong"),
            member(6, "COOP-2026-006", "Ramon Torres", "ramon@coop.local", "active", false, "none", 0, true, "director", 60000, 31000, 25000, 260, 0, "Engineering", "0917-555-0106", "9 Ortigas Ave, San Juan"),
            member(7, "COOP-2026-007", "Lia Navarro", "lia@coop.local", "pending", false, "none", 0, false, "none", 0, 0, 0, 0, 5000, "Customer Care", "0917-555-0107", "77 Taft Ave, Manila", "2026-11-29T14:20:00.000Z", nil)
        ]

        func lcfg(_ id: Int, _ code: String, _ name: String, _ rate: Double, _ method: String, _ minA: Double, _ maxA: Double, _ minT: Int, _ maxT: Int, _ fee: Double, _ cm: Int, _ ratio: Double, _ boardAbove: Double, _ isApp: Bool) -> [String: LynValue] {
            [
                "id": .int(Int64(id)), "code": .string(code), "name": .string(name), "annualRate": .double(rate),
                "interestMethod": .string(method), "minAmount": .double(minA), "maxAmount": .double(maxA),
                "minTerm": .int(Int64(minT)), "maxTerm": .int(Int64(maxT)), "processingFeePct": .double(fee),
                "requiredCoMakers": .int(Int64(cm)), "minShareCapitalRatio": .double(ratio),
                "boardApprovalAbove": .double(boardAbove), "isAppliance": .bool(isApp), "active": .bool(true)
            ]
        }
        let cfgReg = lcfg(1, "REG", "Regular Multi-Purpose Loan", 12, "diminishing", 5000, 150000, 3, 24, 2.0, 2, 0.25, 50000, false)
        let cfgEmg = lcfg(2, "EMG", "Emergency Assistance Loan", 6, "flat", 2000, 30000, 3, 12, 1.0, 1, 0.10, 25000, false)
        let cfgApp = lcfg(3, "APP", "Appliance & Gadget Loan", 10, "flat", 5000, 100000, 6, 24, 1.5, 1, 0.15, 40000, true)
        let cfgCal = lcfg(4, "CAL", "Calamity & Livelihood Loan", 4, "diminishing", 5000, 80000, 6, 36, 0.5, 1, 0.10, 50000, false)

        func prod(_ id: Int, _ sku: String, _ name: String, _ cat: String, _ retail: Double, _ mem: Double, _ stock: Int, _ app: Bool, _ war: Int) -> LynValue {
            .object([
                ("id", .int(Int64(id))), ("sku", .string(sku)), ("name", .string(name)), ("category", .string(cat)),
                ("retailPrice", .double(retail)), ("memberPrice", .double(mem)), ("stock", .int(Int64(stock))),
                ("applianceEligible", .bool(app)), ("warrantyMonths", .int(Int64(war)))
            ])
        }
        let storeProducts: [LynValue] = [
            prod(1, "APP-REF-230", "FrostFree Inverter Refrigerator 8.2 cu.ft", "Appliances", 24990, 22490, 8, true, 24),
            prod(2, "APP-AC-150", "EcoCool Split-Type Inverter Aircon 1.5HP", "Appliances", 32500, 29500, 6, true, 36),
            prod(3, "APP-WM-080", "TurboWash Automatic Washing Machine 8.5kg", "Appliances", 18500, 16800, 10, true, 24),
            prod(4, "APP-TV-055", "VisionPlus 55\" 4K UHD Google Smart TV", "Appliances", 27900, 24900, 5, true, 24),
            prod(5, "TECH-LT-014", "WorkPro 14\" Ryzen 5 Laptop (16GB / 512GB)", "Tech & Work", 36900, 33500, 7, true, 12),
            prod(6, "GRO-RICE-25", "Dinorado Premium Rice (25kg Sack)", "Groceries", 1650, 1480, 65, false, 0),
            prod(7, "GRO-OIL-05", "Coop Harvest Cooking Oil (5L)", "Groceries", 540, 485, 42, false, 0),
            prod(8, "HOM-FAN-016", "BreezeMax DC Inverter Stand Fan 16\"", "Home & Living", 2890, 2490, 18, false, 12)
        ]

        // Loan 1: Carla Mendoza REG ₱30,000 6m active (#1 and #2 paid)
        let q1 = computeQuote(config: cfgReg, principal: 30000, termMonths: 6)
        var sch1 = buildSchedule(config: cfgReg, principal: 30000, termMonths: 6, startDateIso: "2026-09-01")
        if sch1.count >= 2 {
            if var r0 = sch1[0].dictionaryValue { r0["paid"] = .bool(true); r0["paidAt"] = .string("2026-10-01"); sch1[0] = .object(r0) }
            if var r1 = sch1[1].dictionaryValue { r1["paid"] = .bool(true); r1["paidAt"] = .string("2026-11-01"); sch1[1] = .object(r1) }
        }
        let rem1 = sch1.filter { $0["paid"]?.boolValue != true }.reduce(0.0) { $0 + ($1["total"]?.doubleValue ?? 0) }
        let q3 = computeQuote(config: cfgReg, principal: 65000, termMonths: 12)

        var loan1 = OrderedMap()
        loan1["id"] = .int(1); loan1["loanNumber"] = .string("LN-2026-0001"); loan1["memberId"] = .int(3); loan1["memberName"] = .string("Carla Mendoza")
        loan1["configId"] = .int(1); loan1["configCode"] = .string("REG"); loan1["configName"] = .string("Regular Multi-Purpose Loan")
        loan1["isAppliance"] = .bool(false); loan1["principal"] = .double(30000); loan1["termMonths"] = .int(6)
        loan1["annualRate"] = .double(12); loan1["interestMethod"] = .string("diminishing")
        loan1["processingFee"] = q1["processingFee"] ?? .double(600); loan1["netProceeds"] = q1["netProceeds"] ?? .double(29400)
        loan1["monthlyPayment"] = q1["monthlyPayment"] ?? .double(5176.45); loan1["totalInterest"] = q1["totalInterest"] ?? .double(1058.71)
        loan1["totalPayable"] = q1["totalPayable"] ?? .double(31058.71); loan1["remainingBalance"] = .double(DemoBootstrap.round2(rem1))
        loan1["purpose"] = .string("Tuition & semester books"); loan1["status"] = .string("active")
        loan1["staffReviewedBy"] = .string("Marco Reyes"); loan1["boardVotes"] = .array([])
        loan1["disbursedAt"] = .string("2026-09-01"); loan1["schedule"] = .array(sch1); loan1["createdAt"] = .string("2026-08-25T10:00:00.000Z")

        var loan2 = OrderedMap()
        loan2["id"] = .int(2); loan2["loanNumber"] = .string("LN-2026-0002"); loan2["memberId"] = .int(5); loan2["memberName"] = .string("Sofia Cruz")
        loan2["configId"] = .int(3); loan2["configCode"] = .string("APP"); loan2["configName"] = .string("Appliance & Gadget Loan")
        loan2["isAppliance"] = .bool(true); loan2["productId"] = .int(1); loan2["productName"] = .string("FrostFree Inverter Refrigerator 8.2 cu.ft")
        loan2["orderId"] = .int(2); loan2["cashPrice"] = .double(22490); loan2["downPayment"] = .double(2490)
        loan2["principal"] = .double(20000); loan2["termMonths"] = .int(12); loan2["annualRate"] = .double(10); loan2["interestMethod"] = .string("flat")
        loan2["processingFee"] = .double(300); loan2["netProceeds"] = .double(19700); loan2["monthlyPayment"] = .double(1833.33)
        loan2["totalInterest"] = .double(2000); loan2["totalPayable"] = .double(22000); loan2["remainingBalance"] = .double(22000)
        loan2["purpose"] = .string("Kitchen upgrade — FrostFree Inverter Refrigerator"); loan2["status"] = .string("awaiting_comakers")
        loan2["deliveryStatus"] = .string("pending_approval"); loan2["boardVotes"] = .array([]); loan2["schedule"] = .array([])
        loan2["createdAt"] = .string("2026-11-28T11:30:00.000Z")

        var vote1 = OrderedMap()
        vote1["directorId"] = .int(1); vote1["directorName"] = .string("Elena Santos"); vote1["vote"] = .string("approve")
        vote1["note"] = .string("Strong repayment history"); vote1["at"] = .string("2026-11-29T09:00:00.000Z")

        var loan3 = OrderedMap()
        loan3["id"] = .int(3); loan3["loanNumber"] = .string("LN-2026-0003"); loan3["memberId"] = .int(3); loan3["memberName"] = .string("Carla Mendoza")
        loan3["configId"] = .int(1); loan3["configCode"] = .string("REG"); loan3["configName"] = .string("Regular Multi-Purpose Loan")
        loan3["isAppliance"] = .bool(false); loan3["principal"] = .double(65000); loan3["termMonths"] = .int(12)
        loan3["annualRate"] = .double(12); loan3["interestMethod"] = .string("diminishing")
        loan3["processingFee"] = q3["processingFee"] ?? .double(1300); loan3["netProceeds"] = q3["netProceeds"] ?? .double(63700)
        loan3["monthlyPayment"] = q3["monthlyPayment"] ?? .double(5775.17); loan3["totalInterest"] = q3["totalInterest"] ?? .double(4302.04)
        loan3["totalPayable"] = q3["totalPayable"] ?? .double(69302.04); loan3["remainingBalance"] = q3["totalPayable"] ?? .double(69302.04)
        loan3["purpose"] = .string("Home solar backup installation"); loan3["status"] = .string("pending_board")
        loan3["staffReviewedBy"] = .string("Marco Reyes"); loan3["boardVotes"] = .array([.object(vote1)])
        loan3["schedule"] = .array([]); loan3["createdAt"] = .string("2026-11-27T15:10:00.000Z")

        let loans: [LynValue] = [.object(loan1), .object(loan2), .object(loan3)]

        let coMakerRequests: [LynValue] = [
            .object([("id", .int(1)), ("loanId", .int(1)), ("loanNumber", .string("LN-2026-0001")), ("borrowerId", .int(3)), ("borrowerName", .string("Carla Mendoza")), ("coMakerId", .int(2)), ("coMakerName", .string("Marco Reyes")), ("guaranteedAmount", .double(15000)), ("status", .string("accepted")), ("note", .string("Approved")), ("createdAt", .string("2026-08-25T10:05:00.000Z"))]),
            .object([("id", .int(2)), ("loanId", .int(1)), ("loanNumber", .string("LN-2026-0001")), ("borrowerId", .int(3)), ("borrowerName", .string("Carla Mendoza")), ("coMakerId", .int(6)), ("coMakerName", .string("Ramon Torres")), ("guaranteedAmount", .double(15000)), ("status", .string("accepted")), ("note", .string("Happy to co-sign")), ("createdAt", .string("2026-08-25T10:15:00.000Z"))]),
            .object([("id", .int(3)), ("loanId", .int(2)), ("loanNumber", .string("LN-2026-0002")), ("borrowerId", .int(5)), ("borrowerName", .string("Sofia Cruz")), ("coMakerId", .int(3)), ("coMakerName", .string("Carla Mendoza")), ("guaranteedAmount", .double(20000)), ("status", .string("pending")), ("note", .string("")), ("createdAt", .string("2026-11-28T11:30:00.000Z"))]),
            .object([("id", .int(4)), ("loanId", .int(3)), ("loanNumber", .string("LN-2026-0003")), ("borrowerId", .int(3)), ("borrowerName", .string("Carla Mendoza")), ("coMakerId", .int(2)), ("coMakerName", .string("Marco Reyes")), ("guaranteedAmount", .double(32500)), ("status", .string("accepted")), ("note", .string("Verified CBU")), ("createdAt", .string("2026-11-27T15:15:00.000Z"))]),
            .object([("id", .int(5)), ("loanId", .int(3)), ("loanNumber", .string("LN-2026-0003")), ("borrowerId", .int(3)), ("borrowerName", .string("Carla Mendoza")), ("coMakerId", .int(4)), ("coMakerName", .string("David Lim")), ("guaranteedAmount", .double(32500)), ("status", .string("accepted")), ("note", .string("Good standing")), ("createdAt", .string("2026-11-27T16:00:00.000Z"))])
        ]

        let storeOrders: [LynValue] = [
            .object([("id", .int(1)), ("orderNumber", .string("ORD-2026-001")), ("memberId", .int(3)), ("memberName", .string("Carla Mendoza")), ("items", .array([.object([("productId", .int(6)), ("name", .string("Dinorado Premium Rice (25kg Sack)")), ("qty", .int(2)), ("unitPrice", .double(1480))]), .object([("productId", .int(7)), ("name", .string("Coop Harvest Cooking Oil (5L)")), ("qty", .int(1)), ("unitPrice", .double(485))])])), ("totalAmount", .double(3445)), ("paymentMethod", .string("savings_deduct")), ("deliveryMethod", .string("pickup")), ("status", .string("completed")), ("createdAt", .string("2026-11-15T09:40:00.000Z"))]),
            .object([("id", .int(2)), ("orderNumber", .string("ORD-2026-002")), ("memberId", .int(5)), ("memberName", .string("Sofia Cruz")), ("items", .array([.object([("productId", .int(1)), ("name", .string("FrostFree Inverter Refrigerator 8.2 cu.ft")), ("qty", .int(1)), ("unitPrice", .double(22490))])])), ("totalAmount", .double(22490)), ("paymentMethod", .string("appliance_loan")), ("deliveryMethod", .string("delivery")), ("status", .string("awaiting_loan_approval")), ("loanId", .int(2)), ("createdAt", .string("2026-11-28T11:30:00.000Z"))])
        ]

        let pettyCash: LynValue = .object([
            ("fundLimit", .double(25000)), ("balance", .double(18450)), ("lowThreshold", .double(5000)), ("custodianName", .string("Sofia Cruz")),
            ("vouchers", .array([
                .object([("id", .int(1)), ("voucherNumber", .string("PCV-2026-011")), ("requestedById", .int(2)), ("requestedByName", .string("Marco Reyes")), ("payee", .string("Metro Office Depot")), ("category", .string("Office Supplies")), ("purpose", .string("Thermal receipt rolls and folders")), ("amount", .double(3200)), ("actualSpent", .double(3150)), ("receiptRef", .string("OR-88412")), ("status", .string("liquidated")), ("approvedBy", .string("David Lim")), ("createdAt", .string("2026-11-10T10:00:00.000Z"))]),
                .object([("id", .int(2)), ("voucherNumber", .string("PCV-2026-012")), ("requestedById", .int(5)), ("requestedByName", .string("Sofia Cruz")), ("payee", .string("QuickFix Logistics")), ("category", .string("Delivery Fuel")), ("purpose", .string("Appliance delivery van diesel")), ("amount", .double(3400)), ("actualSpent", .null), ("receiptRef", .string("TMP-9920")), ("status", .string("disbursed")), ("approvedBy", .string("David Lim")), ("createdAt", .string("2026-11-25T14:20:00.000Z"))]),
                .object([("id", .int(3)), ("voucherNumber", .string("PCV-2026-013")), ("requestedById", .int(5)), ("requestedByName", .string("Sofia Cruz")), ("payee", .string("Bayanihan Catering")), ("category", .string("Board Meeting")), ("purpose", .string("Q4 Board assembly refreshments")), ("amount", .double(2400)), ("actualSpent", .null), ("receiptRef", .string("EST-104")), ("status", .string("requested")), ("approvedBy", .null), ("createdAt", .string("2026-11-29T08:15:00.000Z"))])
            ])),
            ("replenishments", .array([
                .object([("id", .int(1)), ("amount", .double(12000)), ("byName", .string("David Lim")), ("note", .string("November mid-month replenishment")), ("createdAt", .string("2026-11-05T16:00:00.000Z"))])
            ]))
        ])

        let boardResolutions: [LynValue] = [
            .object([("id", .int(1)), ("code", .string("RES-2026-01")), ("title", .string("Adopt 4.5% Annual Share Capital Dividend Target")), ("category", .string("Dividends & Savings")), ("summary", .string("Set target patronage and CBU dividend payout rate for fiscal year 2026.")), ("proposedBy", .string("David Lim")), ("status", .string("passed")), ("votes", .array([.object([("directorId", .int(1)), ("directorName", .string("Elena Santos")), ("vote", .string("approve")), ("note", .string("Agreed"))]), .object([("directorId", .int(4)), ("directorName", .string("David Lim")), ("vote", .string("approve")), ("note", .string("Proponent"))]), .object([("directorId", .int(6)), ("directorName", .string("Ramon Torres")), ("vote", .string("approve")), ("note", .string("Supported"))])])), ("createdAt", .string("2026-10-15T10:00:00.000Z"))]),
            .object([("id", .int(2)), ("code", .string("RES-2026-02")), ("title", .string("Increase Petty Cash Fund Ceiling from ₱25,000 to ₱35,000")), ("category", .string("Treasury & Petty Cash")), ("summary", .string("Accommodate rising appliance delivery fuel and branch stationery outlays.")), ("proposedBy", .string("Elena Santos")), ("status", .string("open")), ("votes", .array([.object([("directorId", .int(1)), ("directorName", .string("Elena Santos")), ("vote", .string("approve")), ("note", .string("Proponent"))])])), ("createdAt", .string("2026-11-20T13:00:00.000Z"))]),
            .object([("id", .int(3)), ("code", .string("RES-2026-03")), ("title", .string("Approve 2026 General Assembly Raffle Budget (₱60,000)")), ("category", .string("Member Engagement")), ("summary", .string("Allocate member loyalty raffle prizes from annual community surplus.")), ("proposedBy", .string("Ramon Torres")), ("status", .string("open")), ("votes", .array([.object([("directorId", .int(6)), ("directorName", .string("Ramon Torres")), ("vote", .string("approve")), ("note", .string("Proponent"))])])), ("createdAt", .string("2026-11-26T15:30:00.000Z"))])
        ]

        let raffles: [LynValue] = [
            .object([
                ("id", .int(1)), ("title", .string("Annual General Assembly Grand Raffle 2026")), ("description", .string("Year-end appreciation draw for active BayaniCoop savers.")), ("drawDate", .string("2026-12-20")), ("status", .string("open")),
                ("prizes", .array([
                    .object([("tier", .string("Grand Prize")), ("name", .string("55\" 4K UHD Google Smart TV")), ("winnerId", .null), ("winnerName", .null), ("winningTicket", .null)]),
                    .object([("tier", .string("2nd Prize")), ("name", .string("₱15,000 Savings Credit")), ("winnerId", .null), ("winnerName", .null), ("winningTicket", .null)]),
                    .object([("tier", .string("3rd Prize")), ("name", .string("Coop Mart ₱5,000 Grocery Basket")), ("winnerId", .null), ("winnerName", .null), ("winningTicket", .null)])
                ])),
                ("tickets", .array([
                    .object([("id", .int(1)), ("code", .string("GA26-0001")), ("memberId", .int(1)), ("memberName", .string("Elena Santos")), ("reason", .string("Savings loyalty"))]),
                    .object([("id", .int(2)), ("code", .string("GA26-0002")), ("memberId", .int(1)), ("memberName", .string("Elena Santos")), ("reason", .string("Savings loyalty"))]),
                    .object([("id", .int(3)), ("code", .string("GA26-0003")), ("memberId", .int(2)), ("memberName", .string("Marco Reyes")), ("reason", .string("Savings loyalty"))]),
                    .object([("id", .int(4)), ("code", .string("GA26-0004")), ("memberId", .int(3)), ("memberName", .string("Carla Mendoza")), ("reason", .string("On-time repayment"))]),
                    .object([("id", .int(5)), ("code", .string("GA26-0005")), ("memberId", .int(3)), ("memberName", .string("Carla Mendoza")), ("reason", .string("Coop Mart order"))]),
                    .object([("id", .int(6)), ("code", .string("GA26-0006")), ("memberId", .int(4)), ("memberName", .string("David Lim")), ("reason", .string("Savings loyalty"))]),
                    .object([("id", .int(7)), ("code", .string("GA26-0007")), ("memberId", .int(5)), ("memberName", .string("Sofia Cruz")), ("reason", .string("Savings loyalty"))]),
                    .object([("id", .int(8)), ("code", .string("GA26-0008")), ("memberId", .int(6)), ("memberName", .string("Ramon Torres")), ("reason", .string("Savings loyalty"))])
                ]))
            ]),
            .object([
                ("id", .int(2)), ("title", .string("Mid-Year Savers Loyalty Draw")), ("description", .string("Mid-year reward for consistent CBU contributors.")), ("drawDate", .string("2026-07-15")), ("status", .string("completed")),
                ("prizes", .array([
                    .object([("tier", .string("1st Prize")), ("name", .string("₱10,000 Savings Bonus")), ("winnerId", .int(3)), ("winnerName", .string("Carla Mendoza")), ("winningTicket", .string("MY26-0004"))]),
                    .object([("tier", .string("2nd Prize")), ("name", .string("BreezeMax DC Inverter Stand Fan")), ("winnerId", .int(2)), ("winnerName", .string("Marco Reyes")), ("winningTicket", .string("MY26-0002"))])
                ])),
                ("tickets", .array([
                    .object([("id", .int(9)), ("code", .string("MY26-0001")), ("memberId", .int(1)), ("memberName", .string("Elena Santos")), ("reason", .string("Mid-year saver"))]),
                    .object([("id", .int(10)), ("code", .string("MY26-0002")), ("memberId", .int(2)), ("memberName", .string("Marco Reyes")), ("reason", .string("Mid-year saver"))]),
                    .object([("id", .int(11)), ("code", .string("MY26-0003")), ("memberId", .int(4)), ("memberName", .string("David Lim")), ("reason", .string("Mid-year saver"))]),
                    .object([("id", .int(12)), ("code", .string("MY26-0004")), ("memberId", .int(3)), ("memberName", .string("Carla Mendoza")), ("reason", .string("Mid-year saver"))])
                ]))
            ])
        ]

        let savingsTxns: [LynValue] = [
            .object([("id", .int(1)), ("memberId", .int(3)), ("accountType", .string("share_capital")), ("txnType", .string("deposit")), ("amount", .double(32000)), ("balanceAfter", .double(32000)), ("reference", .string("CBU-2026-003")), ("note", .string("Initial Share Capital build-up")), ("createdAt", .string("2026-02-01T09:00:00.000Z"))]),
            .object([("id", .int(2)), ("memberId", .int(3)), ("accountType", .string("regular_savings")), ("txnType", .string("loan_disbursement")), ("amount", .double(29400)), ("balanceAfter", .double(33597.90)), ("reference", .string("LN-2026-0001")), ("note", .string("Net proceeds credited")), ("createdAt", .string("2026-09-01T10:00:00.000Z"))]),
            .object([("id", .int(3)), ("memberId", .int(3)), ("accountType", .string("regular_savings")), ("txnType", .string("loan_repayment")), ("amount", .double(-5176.45)), ("balanceAfter", .double(28421.45)), ("reference", .string("LN-2026-0001-1")), ("note", .string("Installment #1 auto-deduct")), ("createdAt", .string("2026-10-01T09:00:00.000Z"))]),
            .object([("id", .int(4)), ("memberId", .int(3)), ("accountType", .string("regular_savings")), ("txnType", .string("loan_repayment")), ("amount", .double(-5176.45)), ("balanceAfter", .double(23245.00)), ("reference", .string("LN-2026-0001-2")), ("note", .string("Installment #2 auto-deduct")), ("createdAt", .string("2026-11-01T09:00:00.000Z"))]),
            .object([("id", .int(5)), ("memberId", .int(3)), ("accountType", .string("regular_savings")), ("txnType", .string("store_purchase")), ("amount", .double(-3445)), ("balanceAfter", .double(19800)), ("reference", .string("ORD-2026-001")), ("note", .string("Coop Mart grocery order")), ("createdAt", .string("2026-11-15T09:40:00.000Z"))]),
            .object([("id", .int(6)), ("memberId", .int(1)), ("accountType", .string("share_capital")), ("txnType", .string("deposit")), ("amount", .double(85000)), ("balanceAfter", .double(85000)), ("reference", .string("CBU-2026-001")), ("note", .string("Founding Share Capital")), ("createdAt", .string("2025-01-10T09:00:00.000Z"))]),
            .object([("id", .int(7)), ("memberId", .int(2)), ("accountType", .string("regular_savings")), ("txnType", .string("deposit")), ("amount", .double(26500)), ("balanceAfter", .double(26500)), ("reference", .string("SAV-2026-002")), ("note", .string("Monthly payroll savings")), ("createdAt", .string("2026-11-01T09:00:00.000Z"))])
        ]

        let auditLogs: [LynValue] = [
            .object([("id", .int(1)), ("actorId", .int(1)), ("actorName", .string("Elena Santos")), ("action", .string("BOARD_RESOLUTION")), ("target", .string("RES-2026-01")), ("note", .string("Passed 4.5% dividend target")), ("createdAt", .string("2026-10-15T10:30:00.000Z"))]),
            .object([("id", .int(2)), ("actorId", .int(2)), ("actorName", .string("Marco Reyes")), ("action", .string("LOAN_REVIEW")), ("target", .string("LN-2026-0003")), ("note", .string("Forwarded high-value loan to Board")), ("createdAt", .string("2026-11-28T09:00:00.000Z"))]),
            .object([("id", .int(3)), ("actorId", .int(7)), ("actorName", .string("Lia Navarro")), ("action", .string("MEMBER_SIGNUP")), ("target", .string("COOP-2026-007")), ("note", .string("New member application submitted")), ("createdAt", .string("2026-11-29T14:20:00.000Z"))])
        ]

        return [
            "nextIds": .object(["member": .int(8), "loanConfig": .int(5), "loan": .int(4), "coMaker": .int(6), "product": .int(9), "order": .int(3), "voucher": .int(4), "replenishment": .int(2), "resolution": .int(4), "raffle": .int(3), "ticket": .int(15), "txn": .int(8), "audit": .int(4)]),
            "treasury": .object(["cashOnHand": .double(420000), "interestEarned": .double(18450), "feesEarned": .double(3250), "storeRevenue": .double(48920), "dividendsPaid": .double(12400)]),
            "members": .array(members),
            "loanConfigs": .array([.object(cfgReg), .object(cfgEmg), .object(cfgApp), .object(cfgCal)]),
            "loans": .array(loans),
            "coMakerRequests": .array(coMakerRequests),
            "storeProducts": .array(storeProducts),
            "storeOrders": .array(storeOrders),
            "pettyCash": pettyCash,
            "boardResolutions": .array(boardResolutions),
            "raffles": .array(raffles),
            "savingsTxns": .array(savingsTxns),
            "auditLogs": .array(auditLogs),
            "sessions": .object([:])
        ]
    }

    // MARK: - Auth & Role Helpers

    public static func roleLabel(_ m: [String: LynValue]) -> String {
        if m["status"]?.stringValue == "pending" { return "Pending Member" }
        var parts: [String] = []
        if m["isDirector"]?.boolValue == true {
            let r = m["boardRole"]?.stringValue ?? "director"
            parts.append("Board: \(r)")
        }
        if m["isEmployee"]?.boolValue == true {
            let r = m["staffRole"]?.stringValue ?? "staff"
            parts.append("Staff: \(r)")
        }
        return parts.isEmpty ? "Member" : parts.joined(separator: " · ")
    }

    public static func sanitizeMember(_ m: [String: LynValue]) -> [String: LynValue] {
        var out = m
        out.removeValue(forKey: "passwordHash")
        out["role"] = .string(roleLabel(out))
        return out
    }

    public static func isStaffOrDirector(_ m: [String: LynValue]) -> Bool {
        m["isEmployee"]?.boolValue == true || m["isDirector"]?.boolValue == true
    }

    public static func currentMember() -> [String: LynValue]? {
        if let imp = Session.get(Auth.sessionUserKey)?.dictionaryValue {
            let db = loadDb()
            let members = db["members"]?.arrayValue ?? []
            if let mid = imp["id"]?.intValue,
               let fresh = members.first(where: { $0["id"]?.intValue == mid })?.dictionaryValue {
                return sanitizeMember(fresh)
            }
            return sanitizeMember(imp)
        }
        if Session.get("coop_signed_out")?.boolValue == true { return nil }
        let db = loadDb()
        let members = db["members"]?.arrayValue ?? []
        if let mid = Session.get("coop_member_id")?.intValue,
           let m = members.first(where: { $0["id"]?.intValue == mid })?.dictionaryValue {
            return sanitizeMember(m)
        }
        // Default signed-in persona on first visit (Elena Santos — Board Chair) for instant exploration, or login
        if let first = members.first(where: { $0["email"]?.stringValue == "elena@coop.local" })?.dictionaryValue {
            return sanitizeMember(first)
        }
        return nil
    }

    public static func requireActiveMember() throws -> [String: LynValue] {
        guard let m = currentMember() else { throw RpcError("Please sign in first.", status: 401) }
        guard m["status"]?.stringValue == "active" else { throw RpcError("Your membership is awaiting approval.", status: 403) }
        return m
    }

    public static func pageMember() throws -> [String: LynValue] {
        guard let m = currentMember() else { try Page.redirect("/login") }
        if m["status"]?.stringValue != "active" { try Page.redirect("/pending") }
        return m
    }

    private static func configureAuth() {
        Auth.configure(
            table: "members",
            passwordColumn: "passwordHash",
            identifierColumn: "email",
            loginRedirect: "/login",
            userLoader: { idOrEmail in
                let members = loadDb()["members"]?.arrayValue ?? []
                return members.first(where: { $0["id"]?.coercedString == idOrEmail || ($0["email"]?.stringValue ?? "").lowercased() == idOrEmail.lowercased() })?.dictionaryValue.map(sanitizeMember)
            },
            accountsLoader: { limit in
                Array((loadDb()["members"]?.arrayValue ?? []).compactMap { $0.dictionaryValue.map(sanitizeMember) }.prefix(limit))
            },
            sessionUserResolver: { currentMember() }
        )
    }

    public static func navBadges(memberId: Int) -> [String: LynValue] {
        let db = loadDb()
        let members = db["members"]?.arrayValue ?? []
        let loans = db["loans"]?.arrayValue ?? []
        let cms = db["coMakerRequests"]?.arrayValue ?? []
        let vouchers = db["pettyCash"]?["vouchers"]?.arrayValue ?? []
        let resolutions = db["boardResolutions"]?.arrayValue ?? []
        let orders = db["storeOrders"]?.arrayValue ?? []

        let pendingCM = cms.filter { $0["coMakerId"]?.intValue == memberId && $0["status"]?.stringValue == "pending" }.count
        let pendingSignups = members.filter { $0["status"]?.stringValue == "pending" }.count
        let pendingStaffLoans = loans.filter { let s = $0["status"]?.stringValue ?? ""; return s == "pending_staff" || s == "approved" }.count
        let pendingPetty = vouchers.filter { let s = $0["status"]?.stringValue ?? ""; return s == "requested" || s == "approved" }.count
        let pendingBoardLoans = loans.filter { $0["status"]?.stringValue == "pending_board" }.count
        let openRes = resolutions.filter { $0["status"]?.stringValue == "open" }.count
        let pendingOrders = orders.filter { let s = $0["status"]?.stringValue ?? ""; return s == "pending_fulfillment" || s == "ready_for_release" }.count

        return [
            "pendingCoMaker": .int(Int64(pendingCM)),
            "pendingApprovals": .int(Int64(pendingSignups + pendingStaffLoans + pendingPetty)),
            "pendingBoard": .int(Int64(pendingBoardLoans + openRes)),
            "pendingOrders": .int(Int64(pendingOrders))
        ]
    }

    public static func balanceSheetData(_ db: [String: LynValue]) -> [String: LynValue] {
        let members = db["members"]?.arrayValue ?? []
        let loans = db["loans"]?.arrayValue ?? []
        let tr = db["treasury"]?.dictionaryValue ?? [:]
        let pc = db["pettyCash"]?.dictionaryValue ?? [:]
        let totalCbu = members.reduce(0.0) { $0 + ($1["shareCapital"]?.doubleValue ?? 0) }
        let totalSav = members.reduce(0.0) { $0 + ($1["regularSavings"]?.doubleValue ?? 0) }
        let totalTd = members.reduce(0.0) { $0 + ($1["timeDeposit"]?.doubleValue ?? 0) }
        let loansRec = loans.filter { $0["status"]?.stringValue == "active" }.reduce(0.0) { $0 + ($1["remainingBalance"]?.doubleValue ?? 0) }
        let cash = tr["cashOnHand"]?.doubleValue ?? 0
        let pcBal = pc["balance"]?.doubleValue ?? 0
        let totalAssets = DemoBootstrap.round2(cash + pcBal + loansRec)
        let totalLiab = DemoBootstrap.round2(totalCbu + totalSav + totalTd)
        return [
            "cashOnHand": .double(cash), "pettyCashBalance": .double(pcBal),
            "loansReceivable": .double(DemoBootstrap.round2(loansRec)), "totalAssets": .double(totalAssets),
            "shareCapital": .double(DemoBootstrap.round2(totalCbu)), "regularSavings": .double(DemoBootstrap.round2(totalSav)),
            "timeDeposits": .double(DemoBootstrap.round2(totalTd)), "totalMemberEquity": .double(totalLiab),
            "interestEarned": tr["interestEarned"] ?? .double(0), "feesEarned": tr["feesEarned"] ?? .double(0),
            "storeRevenue": tr["storeRevenue"] ?? .double(0), "dividendsPaid": tr["dividendsPaid"] ?? .double(0)
        ]
    }

    // MARK: - Complete Coop Snapshot Helper for Client Refresh

    public static func fullCoopState() -> [String: LynValue] {
        let db = loadDb()
        let me = currentMember()
        let meId = me?["id"]?.intValue ?? 0
        let members = (db["members"]?.arrayValue ?? []).compactMap { $0.dictionaryValue.map { LynValue.object(sanitizeMember($0)) } }
        return [
            "member": me.map { .object($0) } ?? .null,
            "badges": .object(navBadges(memberId: meId)),
            "members": .array(members),
            "loanConfigs": db["loanConfigs"] ?? .array([]),
            "loans": db["loans"] ?? .array([]),
            "coMakerRequests": db["coMakerRequests"] ?? .array([]),
            "storeProducts": db["storeProducts"] ?? .array([]),
            "storeOrders": db["storeOrders"] ?? .array([]),
            "pettyCash": db["pettyCash"] ?? .object([:]),
            "boardResolutions": db["boardResolutions"] ?? .array([]),
            "raffles": db["raffles"] ?? .array([]),
            "savingsTxns": db["savingsTxns"] ?? .array([]),
            "auditLogs": db["auditLogs"] ?? .array([]),
            "treasury": db["treasury"] ?? .object([:]),
            "balanceSheet": .object(balanceSheetData(db))
        ]
    }

    // MARK: - Register All RPCs

    private static func registerRpcs() {
        ServerRegistry.register("coopState", sourceFile: "ui/data/store.lyns") { _ in .object(fullCoopState()) }

        // Auth RPCs
        ServerRegistry.register("signIn", params: [RpcParamSpec("email", type: .string), RpcParamSpec("password", type: .string)], sourceFile: "ui/lib/auth.lyns") { args in
            let email = (args.first?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let pw = args.count > 1 ? (args[1].stringValue ?? "") : ""
            let db = loadDb()
            guard let m = (db["members"]?.arrayValue ?? []).first(where: { ($0["email"]?.stringValue ?? "").lowercased() == email })?.dictionaryValue,
                  Auth.verify(pw, against: m["passwordHash"]?.stringValue ?? ""),
                  let mid = m["id"]?.intValue else {
                throw RpcError("Invalid email or password.", status: 401)
            }
            Session.forget(Auth.sessionUserKey); Session.forget(Auth.impersonateKey)
            Session.put("coop_member_id", .int(Int64(mid)))
            Session.put("coop_signed_out", .bool(false))
            return .string(m["status"]?.stringValue == "pending" ? "/pending" : "/")
        }
        ServerRegistry.register("signUp", params: [RpcParamSpec("input", type: .object)], sourceFile: "ui/lib/auth.lyns") { args in
            let inp = args.first?.dictionaryValue ?? [:]
            let name = (inp["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let email = (inp["email"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let pw = inp["password"]?.stringValue ?? ""
            guard name.count >= 2, email.contains("@"), pw.count >= 6 else {
                throw RpcError("Name, valid email, and password (6+ chars) are required.", status: 422)
            }
            var db = loadDb()
            var members = db["members"]?.arrayValue ?? []
            if members.contains(where: { ($0["email"]?.stringValue ?? "").lowercased() == email }) {
                throw RpcError("Email already registered.", status: 422)
            }
            let id = nextId(&db, key: "member")
            let code = String(format: "COOP-2026-%03d", id)
            let pledge = max(1000, inp["pledgedShareCapital"]?.doubleValue ?? 5000)
            let newM: [String: LynValue] = [
                "id": .int(Int64(id)), "memberCode": .string(code), "name": .string(name), "email": .string(email),
                "passwordHash": .string(Auth.hash(pw)), "status": .string("pending"),
                "isEmployee": .bool(false), "staffRole": .string("none"), "monthlySalary": .double(0),
                "isDirector": .bool(false), "boardRole": .string("none"),
                "shareCapital": .double(0), "regularSavings": .double(0), "timeDeposit": .double(0),
                "rewardPoints": .int(0), "pledgedShareCapital": .double(pledge),
                "department": .string(inp["department"]?.stringValue ?? "General"),
                "phone": .string(inp["phone"]?.stringValue ?? ""),
                "address": .string(inp["address"]?.stringValue ?? ""),
                "createdAt": .string(ISO8601DateFormatter().string(from: Date())),
                "approvedBy": .null, "approvedAt": .null
            ]
            members.append(.object(newM))
            db["members"] = .array(members)
            pushAudit(&db, actor: newM, action: "MEMBER_SIGNUP", target: code, note: "Applied with ₱\(DemoBootstrap.formatPeso(pledge)) CBU pledge")
            try saveDb(db)
            Session.put("coop_member_id", .int(Int64(id)))
            Session.put("coop_signed_out", .bool(false))
            return .string("/pending")
        }
        ServerRegistry.register("signOut", sourceFile: "ui/lib/auth.lyns") { _ in
            Session.forget("coop_member_id")
            Session.put("coop_signed_out", .bool(true))
            return .string("/login")
        }
        ServerRegistry.register("switchDemo", params: [RpcParamSpec("email", type: .string)], sourceFile: "ui/lib/auth.lyns") { args in
            let email = (args.first?.stringValue ?? "").lowercased()
            let db = loadDb()
            guard let m = (db["members"]?.arrayValue ?? []).first(where: { ($0["email"]?.stringValue ?? "").lowercased() == email })?.dictionaryValue,
                  let mid = m["id"]?.intValue else {
                throw RpcError("Demo member not found", status: 404)
            }
            Session.put("coop_member_id", .int(Int64(mid)))
            Session.put("coop_signed_out", .bool(false))
            return .string(m["status"]?.stringValue == "pending" ? "/pending" : "/")
        }

        // Savings RPCs
        ServerRegistry.register("savingsDeposit", params: [RpcParamSpec("targetMemberId", type: .int), RpcParamSpec("accountType", type: .string), RpcParamSpec("amount", type: .double), RpcParamSpec("note", type: .string)], sourceFile: "ui/components/savings_manager.lyns") { args in
            let me = try requireActiveMember()
            let targetId = args[0].intValue ?? (me["id"]?.intValue ?? 0)
            let acct = args[1].stringValue ?? "regular_savings"
            let amt = DemoBootstrap.round2(args[2].doubleValue ?? 0)
            let note = args.count > 3 ? (args[3].stringValue ?? "") : ""
            guard amt > 0 else { throw RpcError("Deposit amount must be positive.", status: 422) }
            if targetId != me["id"]?.intValue && !isStaffOrDirector(me) { throw RpcError("Staff/Director permission required to deposit for another member.", status: 403) }
            var db = loadDb()
            var members = db["members"]?.arrayValue ?? []
            guard let idx = members.firstIndex(where: { $0["id"]?.intValue == targetId }), var m = members[idx].dictionaryValue else { throw RpcError("Member not found", status: 404) }
            let field = acct == "share_capital" ? "shareCapital" : (acct == "time_deposit" ? "timeDeposit" : "regularSavings")
            let nextBal = DemoBootstrap.round2((m[field]?.doubleValue ?? 0) + amt)
            m[field] = .double(nextBal)
            members[idx] = .object(m)
            db["members"] = .array(members)
            var tr = db["treasury"]?.dictionaryValue ?? [:]
            tr["cashOnHand"] = .double(DemoBootstrap.round2((tr["cashOnHand"]?.doubleValue ?? 0) + amt))
            db["treasury"] = .object(tr)
            let txId = nextId(&db, key: "txn")
            var txns = db["savingsTxns"]?.arrayValue ?? []
            txns.insert(.object([("id", .int(Int64(txId))), ("memberId", .int(Int64(targetId))), ("accountType", .string(acct)), ("txnType", .string("deposit")), ("amount", .double(amt)), ("balanceAfter", .double(nextBal)), ("reference", .string("DEP-\(txId)")), ("note", .string(note.isEmpty ? "Deposit" : note)), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
            db["savingsTxns"] = .array(txns)
            pushAudit(&db, actor: me, action: "SAVINGS_DEPOSIT", target: m["memberCode"]?.stringValue ?? "", note: "₱\(DemoBootstrap.formatPeso(amt)) to \(acct)")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("savingsWithdraw", params: [RpcParamSpec("accountType", type: .string), RpcParamSpec("amount", type: .double), RpcParamSpec("note", type: .string)], sourceFile: "ui/components/savings_manager.lyns") { args in
            let me = try requireActiveMember()
            let mid = me["id"]?.intValue ?? 0
            let acct = args[0].stringValue ?? "regular_savings"
            let amt = DemoBootstrap.round2(args[1].doubleValue ?? 0)
            let note = args.count > 2 ? (args[2].stringValue ?? "") : ""
            guard amt > 0 else { throw RpcError("Amount must be positive.", status: 422) }
            var db = loadDb()
            var members = db["members"]?.arrayValue ?? []
            guard let idx = members.firstIndex(where: { $0["id"]?.intValue == mid }), var m = members[idx].dictionaryValue else { throw RpcError("Member not found", status: 404) }
            let field = acct == "share_capital" ? "shareCapital" : (acct == "time_deposit" ? "timeDeposit" : "regularSavings")
            let cur = m[field]?.doubleValue ?? 0
            if acct == "share_capital" && cur - amt < 1000 { throw RpcError("Share capital must retain at least ₱1,000 minimum balance.", status: 422) }
            if cur < amt { throw RpcError("Insufficient balance.", status: 422) }
            let nextBal = DemoBootstrap.round2(cur - amt)
            m[field] = .double(nextBal)
            members[idx] = .object(m)
            db["members"] = .array(members)
            var tr = db["treasury"]?.dictionaryValue ?? [:]
            tr["cashOnHand"] = .double(DemoBootstrap.round2(max(0, (tr["cashOnHand"]?.doubleValue ?? 0) - amt)))
            db["treasury"] = .object(tr)
            let txId = nextId(&db, key: "txn")
            var txns = db["savingsTxns"]?.arrayValue ?? []
            txns.insert(.object([("id", .int(Int64(txId))), ("memberId", .int(Int64(mid))), ("accountType", .string(acct)), ("txnType", .string("withdrawal")), ("amount", .double(-amt)), ("balanceAfter", .double(nextBal)), ("reference", .string("WDR-\(txId)")), ("note", .string(note.isEmpty ? "Withdrawal" : note)), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
            db["savingsTxns"] = .array(txns)
            pushAudit(&db, actor: me, action: "SAVINGS_WITHDRAW", target: m["memberCode"]?.stringValue ?? "", note: "₱\(DemoBootstrap.formatPeso(amt)) from \(acct)")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("savingsTransfer", params: [RpcParamSpec("fromAcct", type: .string), RpcParamSpec("toAcct", type: .string), RpcParamSpec("amount", type: .double)], sourceFile: "ui/components/savings_manager.lyns") { args in
            let me = try requireActiveMember()
            let mid = me["id"]?.intValue ?? 0
            let fromA = args[0].stringValue ?? "regular_savings"
            let toA = args[1].stringValue ?? "share_capital"
            let amt = DemoBootstrap.round2(args[2].doubleValue ?? 0)
            guard fromA != toA, amt > 0 else { throw RpcError("Select two different accounts and a positive amount.", status: 422) }
            var db = loadDb()
            var members = db["members"]?.arrayValue ?? []
            guard let idx = members.firstIndex(where: { $0["id"]?.intValue == mid }), var m = members[idx].dictionaryValue else { throw RpcError("Member not found", status: 404) }
            let fKey = fromA == "share_capital" ? "shareCapital" : (fromA == "time_deposit" ? "timeDeposit" : "regularSavings")
            let tKey = toA == "share_capital" ? "shareCapital" : (toA == "time_deposit" ? "timeDeposit" : "regularSavings")
            let curF = m[fKey]?.doubleValue ?? 0
            if fromA == "share_capital" && curF - amt < 1000 { throw RpcError("Share capital must retain at least ₱1,000.", status: 422) }
            if curF < amt { throw RpcError("Insufficient funds.", status: 422) }
            let nextF = DemoBootstrap.round2(curF - amt)
            let nextT = DemoBootstrap.round2((m[tKey]?.doubleValue ?? 0) + amt)
            m[fKey] = .double(nextF); m[tKey] = .double(nextT)
            members[idx] = .object(m); db["members"] = .array(members)
            var txns = db["savingsTxns"]?.arrayValue ?? []
            let id1 = nextId(&db, key: "txn"); let id2 = nextId(&db, key: "txn")
            let nowIso = ISO8601DateFormatter().string(from: Date())
            txns.insert(.object([("id", .int(Int64(id1))), ("memberId", .int(Int64(mid))), ("accountType", .string(fromA)), ("txnType", .string("transfer_out")), ("amount", .double(-amt)), ("balanceAfter", .double(nextF)), ("reference", .string("TRF-\(id1)")), ("note", .string("Transfer to \(toA)")), ("createdAt", .string(nowIso))]), at: 0)
            txns.insert(.object([("id", .int(Int64(id2))), ("memberId", .int(Int64(mid))), ("accountType", .string(toA)), ("txnType", .string("transfer_in")), ("amount", .double(amt)), ("balanceAfter", .double(nextT)), ("reference", .string("TRF-\(id1)")), ("note", .string("Transfer from \(fromA)")), ("createdAt", .string(nowIso))]), at: 0)
            db["savingsTxns"] = .array(txns)
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("savingsPostDividends", params: [RpcParamSpec("savingsPct", type: .double), RpcParamSpec("cbuPct", type: .double)], sourceFile: "ui/components/savings_manager.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director permission required.", status: 403) }
            let savPct = max(0, args[0].doubleValue ?? 2.0)
            let cbuPct = max(0, args[1].doubleValue ?? 4.5)
            var db = loadDb()
            var members = db["members"]?.arrayValue ?? []
            var txns = db["savingsTxns"]?.arrayValue ?? []
            var totalPaid = 0.0
            let nowIso = ISO8601DateFormatter().string(from: Date())
            for i in 0..<members.count {
                guard var m = members[i].dictionaryValue, m["status"]?.stringValue == "active", let mid = m["id"]?.intValue else { continue }
                let savInt = DemoBootstrap.round2((m["regularSavings"]?.doubleValue ?? 0) * savPct / 100.0)
                let cbuDiv = DemoBootstrap.round2((m["shareCapital"]?.doubleValue ?? 0) * cbuPct / 100.0)
                if savInt > 0 {
                    let nb = DemoBootstrap.round2((m["regularSavings"]?.doubleValue ?? 0) + savInt)
                    m["regularSavings"] = .double(nb); totalPaid += savInt
                    let id = nextId(&db, key: "txn")
                    txns.insert(.object([("id", .int(Int64(id))), ("memberId", .int(Int64(mid))), ("accountType", .string("regular_savings")), ("txnType", .string("interest")), ("amount", .double(savInt)), ("balanceAfter", .double(nb)), ("reference", .string("INT-\(id)")), ("note", .string("Savings interest (\(savPct)%)")), ("createdAt", .string(nowIso))]), at: 0)
                }
                if cbuDiv > 0 {
                    let nb = DemoBootstrap.round2((m["shareCapital"]?.doubleValue ?? 0) + cbuDiv)
                    m["shareCapital"] = .double(nb); totalPaid += cbuDiv
                    let id = nextId(&db, key: "txn")
                    txns.insert(.object([("id", .int(Int64(id))), ("memberId", .int(Int64(mid))), ("accountType", .string("share_capital")), ("txnType", .string("dividend")), ("amount", .double(cbuDiv)), ("balanceAfter", .double(nb)), ("reference", .string("DIV-\(id)")), ("note", .string("Share capital dividend (\(cbuPct)%)")), ("createdAt", .string(nowIso))]), at: 0)
                }
                members[i] = .object(m)
            }
            db["members"] = .array(members); db["savingsTxns"] = .array(txns)
            var tr = db["treasury"]?.dictionaryValue ?? [:]
            tr["dividendsPaid"] = .double(DemoBootstrap.round2((tr["dividendsPaid"]?.doubleValue ?? 0) + totalPaid))
            db["treasury"] = .object(tr)
            pushAudit(&db, actor: me, action: "DIVIDEND_POST", target: "ALL_ACTIVE", note: "Distributed ₱\(DemoBootstrap.formatPeso(totalPaid))")
            try saveDb(db)
            return .object(fullCoopState())
        }

        // Loans & Co-Maker RPCs
        ServerRegistry.register("loansQuote", params: [RpcParamSpec("configId", type: .int), RpcParamSpec("principal", type: .double), RpcParamSpec("termMonths", type: .int)], sourceFile: "ui/components/loans_portal.lyns") { args in
            let cid = args[0].intValue ?? 1
            let db = loadDb()
            guard let cfg = (db["loanConfigs"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == cid })?.dictionaryValue else { throw RpcError("Loan config not found", status: 404) }
            let q = computeQuote(config: cfg, principal: args[1].doubleValue ?? 10000, termMonths: args[2].intValue ?? 6)
            let sch = buildSchedule(config: cfg, principal: args[1].doubleValue ?? 10000, termMonths: args[2].intValue ?? 6, startDateIso: DemoBootstrap.formatDate(Date()))
            return .object(["quote": .object(q), "schedule": .array(sch)])
        }
        ServerRegistry.register("loansApply", params: [RpcParamSpec("configId", type: .int), RpcParamSpec("principal", type: .double), RpcParamSpec("termMonths", type: .int), RpcParamSpec("purpose", type: .string), RpcParamSpec("coMakerIds", type: .array)], sourceFile: "ui/components/loans_portal.lyns") { args in
            let me = try requireActiveMember()
            let cid = args[0].intValue ?? 1
            let prin = args[1].doubleValue ?? 0
            let term = args[2].intValue ?? 6
            let purpose = (args[3].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let cmIds = (args[4].arrayValue ?? []).compactMap(\.intValue).filter { $0 != me["id"]?.intValue }
            try applyLoanInternal(borrower: me, configId: cid, principal: prin, termMonths: term, purpose: purpose, coMakerIds: cmIds, productId: nil, orderId: nil, cashPrice: nil, downPayment: 0)
            return .object(fullCoopState())
        }
        ServerRegistry.register("loansRepay", params: [RpcParamSpec("loanId", type: .int), RpcParamSpec("method", type: .string)], sourceFile: "ui/components/loans_portal.lyns") { args in
            let me = try requireActiveMember()
            let lid = args[0].intValue ?? 0
            let method = (args[1].stringValue ?? "savings").lowercased()
            var db = loadDb()
            var loans = db["loans"]?.arrayValue ?? []
            guard let lIdx = loans.firstIndex(where: { $0["id"]?.intValue == lid }), var loan = loans[lIdx].dictionaryValue else { throw RpcError("Loan not found", status: 404) }
            guard loan["status"]?.stringValue == "active" else { throw RpcError("Loan is not active.", status: 422) }
            let borrowerId = loan["memberId"]?.intValue ?? 0
            if borrowerId != me["id"]?.intValue && !isStaffOrDirector(me) { throw RpcError("Not authorized.", status: 403) }
            var sch = loan["schedule"]?.arrayValue ?? []
            guard let rowIdx = sch.firstIndex(where: { $0["paid"]?.boolValue != true }), var row = sch[rowIdx].dictionaryValue else { throw RpcError("All installments are already paid.", status: 422) }
            let amt = row["total"]?.doubleValue ?? 0
            let interest = row["interest"]?.doubleValue ?? 0
            var members = db["members"]?.arrayValue ?? []
            guard let mIdx = members.firstIndex(where: { $0["id"]?.intValue == borrowerId }), var m = members[mIdx].dictionaryValue else { throw RpcError("Member not found", status: 404) }
            var tr = db["treasury"]?.dictionaryValue ?? [:]
            if method == "savings" {
                let bal = m["regularSavings"]?.doubleValue ?? 0
                guard bal >= amt else { throw RpcError("Insufficient regular savings balance.", status: 422) }
                let nb = DemoBootstrap.round2(bal - amt)
                m["regularSavings"] = .double(nb)
                let txId = nextId(&db, key: "txn")
                var txns = db["savingsTxns"]?.arrayValue ?? []
                txns.insert(.object([("id", .int(Int64(txId))), ("memberId", .int(Int64(borrowerId))), ("accountType", .string("regular_savings")), ("txnType", .string("loan_repayment")), ("amount", .double(-amt)), ("balanceAfter", .double(nb)), ("reference", .string("\(loan["loanNumber"]?.stringValue ?? "")-\(rowIdx + 1)")), ("note", .string("Loan installment #\(rowIdx + 1)")), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
                db["savingsTxns"] = .array(txns)
            } else {
                tr["cashOnHand"] = .double(DemoBootstrap.round2((tr["cashOnHand"]?.doubleValue ?? 0) + amt))
            }
            tr["interestEarned"] = .double(DemoBootstrap.round2((tr["interestEarned"]?.doubleValue ?? 0) + interest))
            m["rewardPoints"] = .int(Int64((m["rewardPoints"]?.intValue ?? 0) + 15))
            members[mIdx] = .object(m); db["members"] = .array(members); db["treasury"] = .object(tr)
            row["paid"] = .bool(true); row["paidAt"] = .string(DemoBootstrap.formatDate(Date()))
            sch[rowIdx] = .object(row)
            let rem = sch.filter { $0["paid"]?.boolValue != true }.reduce(0.0) { $0 + ($1["total"]?.doubleValue ?? 0) }
            loan["schedule"] = .array(sch)
            loan["remainingBalance"] = .double(DemoBootstrap.round2(rem))
            if sch.allSatisfy({ $0["paid"]?.boolValue == true }) { loan["status"] = .string("paid") }
            loans[lIdx] = .object(loan); db["loans"] = .array(loans)
            pushAudit(&db, actor: me, action: "LOAN_REPAY", target: loan["loanNumber"]?.stringValue ?? "", note: "Paid installment #\(rowIdx + 1) (₱\(DemoBootstrap.formatPeso(amt)))")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("loansCoMakerDecision", params: [RpcParamSpec("requestId", type: .int), RpcParamSpec("decision", type: .string), RpcParamSpec("note", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/components/loans_portal.lyns") { args in
            let me = try requireActiveMember()
            let reqId = args[0].intValue ?? 0
            let dec = (args[1].stringValue ?? "").lowercased()
            let note = args.count > 2 ? (args[2].stringValue ?? "") : ""
            var db = loadDb()
            var cms = db["coMakerRequests"]?.arrayValue ?? []
            guard let cIdx = cms.firstIndex(where: { $0["id"]?.intValue == reqId }), var cm = cms[cIdx].dictionaryValue else { throw RpcError("Co-maker request not found", status: 404) }
            guard cm["coMakerId"]?.intValue == me["id"]?.intValue else { throw RpcError("Only the assigned co-maker can respond.", status: 403) }
            cm["status"] = .string(dec == "accept" ? "accepted" : "declined")
            cm["note"] = .string(note)
            cms[cIdx] = .object(cm); db["coMakerRequests"] = .array(cms)
            let loanId = cm["loanId"]?.intValue ?? 0
            var loans = db["loans"]?.arrayValue ?? []
            if let lIdx = loans.firstIndex(where: { $0["id"]?.intValue == loanId }), var loan = loans[lIdx].dictionaryValue {
                if dec == "decline" {
                    loan["status"] = .string("rejected")
                    cancelLinkedOrder(&db, orderId: loan["orderId"]?.intValue)
                } else {
                    let allForLoan = cms.filter { $0["loanId"]?.intValue == loanId }
                    if allForLoan.allSatisfy({ $0["status"]?.stringValue == "accepted" }) {
                        loan["status"] = .string("pending_staff")
                    }
                }
                loans[lIdx] = .object(loan); db["loans"] = .array(loans)
            }
            pushAudit(&db, actor: me, action: "COMAKER_\(dec.uppercased())", target: cm["loanNumber"]?.stringValue ?? "")
            try saveDb(db)
            return .object(fullCoopState())
        }

        // Appliance Loan RPCs
        ServerRegistry.register("submitApplianceLoan", params: [RpcParamSpec("productId", type: .int), RpcParamSpec("termMonths", type: .int), RpcParamSpec("downPayment", type: .double), RpcParamSpec("coMakerIds", type: .array)], sourceFile: "ui/components/appliance_portal.lyns") { args in
            let me = try requireActiveMember()
            let pid = args[0].intValue ?? 1
            let term = args[1].intValue ?? 12
            let dp = max(0, args[2].doubleValue ?? 0)
            let cmIds = (args[3].arrayValue ?? []).compactMap(\.intValue).filter { $0 != me["id"]?.intValue }
            let db = loadDb()
            guard let prod = (db["storeProducts"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == pid })?.dictionaryValue else { throw RpcError("Product not found", status: 404) }
            guard prod["applianceEligible"]?.boolValue == true, (prod["stock"]?.intValue ?? 0) > 0 else { throw RpcError("Product unavailable for appliance loan.", status: 422) }
            let price = prod["memberPrice"]?.doubleValue ?? 0
            let principal = DemoBootstrap.round2(max(0, price - dp))
            guard let appCfg = (db["loanConfigs"]?.arrayValue ?? []).first(where: { $0["isAppliance"]?.boolValue == true })?.dictionaryValue,
                  let cfgId = appCfg["id"]?.intValue else { throw RpcError("Appliance loan config missing", status: 500) }
            try applyLoanInternal(borrower: me, configId: cfgId, principal: principal, termMonths: term, purpose: "Appliance financing — \(prod["name"]?.stringValue ?? "")", coMakerIds: cmIds, productId: pid, orderId: nil, cashPrice: price, downPayment: dp)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitApplianceDelivery", params: [RpcParamSpec("loanId", type: .int)], sourceFile: "ui/components/appliance_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director permission required.", status: 403) }
            let lid = args.first?.intValue ?? 0
            var db = loadDb()
            var loans = db["loans"]?.arrayValue ?? []
            guard let idx = loans.firstIndex(where: { $0["id"]?.intValue == lid }), var l = loans[idx].dictionaryValue else { throw RpcError("Loan not found", status: 404) }
            l["deliveryStatus"] = .string("delivered")
            loans[idx] = .object(l); db["loans"] = .array(loans)
            if let oid = l["orderId"]?.intValue {
                var orders = db["storeOrders"]?.arrayValue ?? []
                if let oi = orders.firstIndex(where: { $0["id"]?.intValue == oid }), var ord = orders[oi].dictionaryValue {
                    ord["status"] = .string("completed"); orders[oi] = .object(ord); db["storeOrders"] = .array(orders)
                }
            }
            pushAudit(&db, actor: me, action: "APPLIANCE_DELIVERED", target: l["loanNumber"]?.stringValue ?? "")
            try saveDb(db)
            return .object(fullCoopState())
        }

        // Store RPCs
        ServerRegistry.register("submitStoreOrder", params: [RpcParamSpec("items", type: .array), RpcParamSpec("paymentMethod", type: .string), RpcParamSpec("deliveryMethod", type: .string), RpcParamSpec("coMakerIds", type: .array, optional: true, defaultValue: .array([]))], sourceFile: "ui/components/store_portal.lyns") { args in
            let me = try requireActiveMember()
            let reqItems = args[0].arrayValue ?? []
            let pay = (args[1].stringValue ?? "savings_deduct").lowercased()
            let deliv = (args[2].stringValue ?? "pickup").lowercased()
            guard !reqItems.isEmpty else { throw RpcError("Cart is empty.", status: 422) }
            var db = loadDb()
            var prods = db["storeProducts"]?.arrayValue ?? []
            var total = 0.0
            var orderLines: [LynValue] = []
            for ri in reqItems {
                let pid = ri["productId"]?.intValue ?? 0
                let qty = max(1, ri["qty"]?.intValue ?? 1)
                guard let pIdx = prods.firstIndex(where: { $0["id"]?.intValue == pid }), var p = prods[pIdx].dictionaryValue else { throw RpcError("Product missing", status: 404) }
                let st = p["stock"]?.intValue ?? 0
                guard st >= qty else { throw RpcError("Insufficient stock for \(p["name"]?.stringValue ?? "")", status: 422) }
                let unit = p["memberPrice"]?.doubleValue ?? 0
                total += unit * Double(qty)
                p["stock"] = .int(Int64(st - qty))
                prods[pIdx] = .object(p)
                orderLines.append(.object([("productId", .int(Int64(pid))), ("name", p["name"] ?? .string("")), ("qty", .int(Int64(qty))), ("unitPrice", .double(unit))]))
            }
            total = DemoBootstrap.round2(total)
            let mid = me["id"]?.intValue ?? 0
            var members = db["members"]?.arrayValue ?? []
            guard let mIdx = members.firstIndex(where: { $0["id"]?.intValue == mid }), var m = members[mIdx].dictionaryValue else { throw RpcError("Member not found", status: 404) }
            var tr = db["treasury"]?.dictionaryValue ?? [:]
            let oid = nextId(&db, key: "order")
            let ordNo = String(format: "ORD-2026-%03d", oid)
            var status = "pending_fulfillment"

            if pay == "savings_deduct" {
                let bal = m["regularSavings"]?.doubleValue ?? 0
                guard bal >= total else { throw RpcError("Insufficient regular savings (₱\(DemoBootstrap.formatPeso(bal))).", status: 422) }
                let nb = DemoBootstrap.round2(bal - total)
                m["regularSavings"] = .double(nb)
                m["rewardPoints"] = .int(Int64((m["rewardPoints"]?.intValue ?? 0) + Int(floor(total / 100.0))))
                tr["storeRevenue"] = .double(DemoBootstrap.round2((tr["storeRevenue"]?.doubleValue ?? 0) + total))
                let txId = nextId(&db, key: "txn")
                var txns = db["savingsTxns"]?.arrayValue ?? []
                txns.insert(.object([("id", .int(Int64(txId))), ("memberId", .int(Int64(mid))), ("accountType", .string("regular_savings")), ("txnType", .string("store_purchase")), ("amount", .double(-total)), ("balanceAfter", .double(nb)), ("reference", .string(ordNo)), ("note", .string("Coop Mart order")), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
                db["savingsTxns"] = .array(txns)
            } else if pay == "appliance_loan" {
                status = "awaiting_loan_approval"
            }
            members[mIdx] = .object(m)
            db["members"] = .array(members); db["storeProducts"] = .array(prods); db["treasury"] = .object(tr)
            var orders = db["storeOrders"]?.arrayValue ?? []
            orders.insert(.object([("id", .int(Int64(oid))), ("orderNumber", .string(ordNo)), ("memberId", .int(Int64(mid))), ("memberName", m["name"] ?? .string("")), ("items", .array(orderLines)), ("totalAmount", .double(total)), ("paymentMethod", .string(pay)), ("deliveryMethod", .string(deliv)), ("status", .string(status)), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
            db["storeOrders"] = .array(orders)
            pushAudit(&db, actor: me, action: "STORE_ORDER", target: ordNo, note: "₱\(DemoBootstrap.formatPeso(total)) via \(pay)")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitStoreOrderStatus", params: [RpcParamSpec("orderId", type: .int), RpcParamSpec("status", type: .string)], sourceFile: "ui/components/store_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director permission required.", status: 403) }
            let oid = args[0].intValue ?? 0; let st = args[1].stringValue ?? "completed"
            var db = loadDb()
            var orders = db["storeOrders"]?.arrayValue ?? []
            guard let idx = orders.firstIndex(where: { $0["id"]?.intValue == oid }), var ord = orders[idx].dictionaryValue else { throw RpcError("Order not found", status: 404) }
            if st == "completed" && ord["paymentMethod"]?.stringValue == "cash_pickup" && ord["status"]?.stringValue != "completed" {
                let amt = ord["totalAmount"]?.doubleValue ?? 0
                var tr = db["treasury"]?.dictionaryValue ?? [:]
                tr["cashOnHand"] = .double(DemoBootstrap.round2((tr["cashOnHand"]?.doubleValue ?? 0) + amt))
                tr["storeRevenue"] = .double(DemoBootstrap.round2((tr["storeRevenue"]?.doubleValue ?? 0) + amt))
                db["treasury"] = .object(tr)
                if let mid = ord["memberId"]?.intValue {
                    var members = db["members"]?.arrayValue ?? []
                    if let mi = members.firstIndex(where: { $0["id"]?.intValue == mid }), var m = members[mi].dictionaryValue {
                        m["rewardPoints"] = .int(Int64((m["rewardPoints"]?.intValue ?? 0) + Int(floor(amt / 100.0))))
                        members[mi] = .object(m); db["members"] = .array(members)
                    }
                }
            }
            ord["status"] = .string(st); orders[idx] = .object(ord); db["storeOrders"] = .array(orders)
            pushAudit(&db, actor: me, action: "ORDER_STATUS", target: ord["orderNumber"]?.stringValue ?? "", note: "Marked \(st)")
            try saveDb(db)
            return .object(fullCoopState())
        }

        // Approvals, Board, Petty Cash, Employees & Raffles RPCs
        ServerRegistry.register("submitMemberDecision", params: [RpcParamSpec("memberId", type: .int), RpcParamSpec("decision", type: .string), RpcParamSpec("note", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/pages/approvals.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let mid = args[0].intValue ?? 0; let dec = (args[1].stringValue ?? "").lowercased()
            var db = loadDb()
            var members = db["members"]?.arrayValue ?? []
            guard let idx = members.firstIndex(where: { $0["id"]?.intValue == mid }), var m = members[idx].dictionaryValue else { throw RpcError("Member not found", status: 404) }
            if dec == "approve" {
                let pledge = m["pledgedShareCapital"]?.doubleValue ?? 5000
                m["status"] = .string("active"); m["shareCapital"] = .double(pledge); m["approvedBy"] = me["name"] ?? .string("Staff")
                m["approvedAt"] = .string(ISO8601DateFormatter().string(from: Date()))
                var tr = db["treasury"]?.dictionaryValue ?? [:]
                tr["cashOnHand"] = .double(DemoBootstrap.round2((tr["cashOnHand"]?.doubleValue ?? 0) + pledge))
                db["treasury"] = .object(tr)
                let txId = nextId(&db, key: "txn")
                var txns = db["savingsTxns"]?.arrayValue ?? []
                txns.insert(.object([("id", .int(Int64(txId))), ("memberId", .int(Int64(mid))), ("accountType", .string("share_capital")), ("txnType", .string("deposit")), ("amount", .double(pledge)), ("balanceAfter", .double(pledge)), ("reference", .string("CBU-OPEN")), ("note", .string("Opening CBU share capital")), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
                db["savingsTxns"] = .array(txns)
            } else {
                m["status"] = .string("rejected")
            }
            members[idx] = .object(m); db["members"] = .array(members)
            pushAudit(&db, actor: me, action: "MEMBER_\(dec.uppercased())", target: m["memberCode"]?.stringValue ?? "")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitStaffLoanDecision", params: [RpcParamSpec("loanId", type: .int), RpcParamSpec("decision", type: .string), RpcParamSpec("note", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/pages/approvals.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let lid = args[0].intValue ?? 0; let dec = (args[1].stringValue ?? "").lowercased()
            var db = loadDb()
            var loans = db["loans"]?.arrayValue ?? []
            guard let idx = loans.firstIndex(where: { $0["id"]?.intValue == lid }), var l = loans[idx].dictionaryValue else { throw RpcError("Loan not found", status: 404) }
            let cfg = (db["loanConfigs"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == l["configId"]?.intValue })?.dictionaryValue ?? [:]
            let boardAbove = cfg["boardApprovalAbove"]?.doubleValue ?? 50000
            l["staffReviewedBy"] = me["name"] ?? .string("Staff")
            if dec == "reject" {
                l["status"] = .string("rejected"); cancelLinkedOrder(&db, orderId: l["orderId"]?.intValue)
            } else {
                l["status"] = .string((l["principal"]?.doubleValue ?? 0) >= boardAbove ? "pending_board" : "approved")
            }
            loans[idx] = .object(l); db["loans"] = .array(loans)
            pushAudit(&db, actor: me, action: "LOAN_STAFF_\(dec.uppercased())", target: l["loanNumber"]?.stringValue ?? "")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitBoardLoanDecision", params: [RpcParamSpec("loanId", type: .int), RpcParamSpec("vote", type: .string), RpcParamSpec("note", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/pages/board.lyns") { args in
            let me = try requireActiveMember()
            guard me["isDirector"]?.boolValue == true else { throw RpcError("Board Director role required to vote.", status: 403) }
            let lid = args[0].intValue ?? 0; let vote = (args[1].stringValue ?? "approve").lowercased(); let note = args.count > 2 ? (args[2].stringValue ?? "") : ""
            var db = loadDb()
            let activeDirs = (db["members"]?.arrayValue ?? []).filter { $0["status"]?.stringValue == "active" && $0["isDirector"]?.boolValue == true }.count
            let quorum = max(2, Int(ceil(Double(activeDirs) / 2.0)))
            var loans = db["loans"]?.arrayValue ?? []
            guard let idx = loans.firstIndex(where: { $0["id"]?.intValue == lid }), var l = loans[idx].dictionaryValue else { throw RpcError("Loan not found", status: 404) }
            var votes = (l["boardVotes"]?.arrayValue ?? []).filter { $0["directorId"]?.intValue != me["id"]?.intValue }
            votes.append(.object([("directorId", me["id"] ?? .int(0)), ("directorName", me["name"] ?? .string("")), ("vote", .string(vote)), ("note", .string(note)), ("at", .string(ISO8601DateFormatter().string(from: Date())))]))
            l["boardVotes"] = .array(votes)
            let appCnt = votes.filter { $0["vote"]?.stringValue == "approve" }.count
            let rejCnt = votes.filter { $0["vote"]?.stringValue == "reject" }.count
            if appCnt >= quorum { l["status"] = .string("approved") }
            else if rejCnt >= quorum { l["status"] = .string("rejected"); cancelLinkedOrder(&db, orderId: l["orderId"]?.intValue) }
            loans[idx] = .object(l); db["loans"] = .array(loans)
            pushAudit(&db, actor: me, action: "BOARD_LOAN_VOTE", target: l["loanNumber"]?.stringValue ?? "", note: "Voted \(vote)")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitDisburseLoan", params: [RpcParamSpec("loanId", type: .int)], sourceFile: "ui/pages/approvals.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let lid = args.first?.intValue ?? 0
            var db = loadDb()
            var loans = db["loans"]?.arrayValue ?? []
            guard let idx = loans.firstIndex(where: { $0["id"]?.intValue == lid }), var l = loans[idx].dictionaryValue else { throw RpcError("Loan not found", status: 404) }
            guard l["status"]?.stringValue == "approved" else { throw RpcError("Loan must be approved before disbursement.", status: 422) }
            let cfg = (db["loanConfigs"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == l["configId"]?.intValue })?.dictionaryValue ?? [:]
            let today = DemoBootstrap.formatDate(Date())
            l["schedule"] = .array(buildSchedule(config: cfg, principal: l["principal"]?.doubleValue ?? 0, termMonths: l["termMonths"]?.intValue ?? 6, startDateIso: today))
            l["status"] = .string("active"); l["disbursedAt"] = .string(today)
            var tr = db["treasury"]?.dictionaryValue ?? [:]
            tr["feesEarned"] = .double(DemoBootstrap.round2((tr["feesEarned"]?.doubleValue ?? 0) + (l["processingFee"]?.doubleValue ?? 0)))
            if l["isAppliance"]?.boolValue == true {
                l["deliveryStatus"] = .string("approved_for_release")
                tr["storeRevenue"] = .double(DemoBootstrap.round2((tr["storeRevenue"]?.doubleValue ?? 0) + (l["cashPrice"]?.doubleValue ?? l["principal"]?.doubleValue ?? 0)))
                tr["cashOnHand"] = .double(DemoBootstrap.round2((tr["cashOnHand"]?.doubleValue ?? 0) + (l["downPayment"]?.doubleValue ?? 0)))
                if let oid = l["orderId"]?.intValue {
                    var orders = db["storeOrders"]?.arrayValue ?? []
                    if let oi = orders.firstIndex(where: { $0["id"]?.intValue == oid }), var ord = orders[oi].dictionaryValue {
                        ord["status"] = .string("ready_for_release"); orders[oi] = .object(ord); db["storeOrders"] = .array(orders)
                    }
                }
            } else {
                let net = l["netProceeds"]?.doubleValue ?? 0
                let bid = l["memberId"]?.intValue ?? 0
                var members = db["members"]?.arrayValue ?? []
                if let mi = members.firstIndex(where: { $0["id"]?.intValue == bid }), var m = members[mi].dictionaryValue {
                    let nb = DemoBootstrap.round2((m["regularSavings"]?.doubleValue ?? 0) + net)
                    m["regularSavings"] = .double(nb); members[mi] = .object(m); db["members"] = .array(members)
                    let txId = nextId(&db, key: "txn")
                    var txns = db["savingsTxns"]?.arrayValue ?? []
                    txns.insert(.object([("id", .int(Int64(txId))), ("memberId", .int(Int64(bid))), ("accountType", .string("regular_savings")), ("txnType", .string("loan_disbursement")), ("amount", .double(net)), ("balanceAfter", .double(nb)), ("reference", l["loanNumber"] ?? .string("")), ("note", .string("Loan net proceeds disbursed")), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
                    db["savingsTxns"] = .array(txns)
                }
                tr["cashOnHand"] = .double(DemoBootstrap.round2(max(0, (tr["cashOnHand"]?.doubleValue ?? 0) - net)))
            }
            loans[idx] = .object(l); db["loans"] = .array(loans); db["treasury"] = .object(tr)
            pushAudit(&db, actor: me, action: "LOAN_DISBURSED", target: l["loanNumber"]?.stringValue ?? "")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitResolution", params: [RpcParamSpec("title", type: .string), RpcParamSpec("category", type: .string), RpcParamSpec("summary", type: .string)], sourceFile: "ui/pages/board.lyns") { args in
            let me = try requireActiveMember()
            guard me["isDirector"]?.boolValue == true else { throw RpcError("Board Director required.", status: 403) }
            let title = (args[0].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            guard title.count >= 4 else { throw RpcError("Resolution title required.", status: 422) }
            var db = loadDb()
            let id = nextId(&db, key: "resolution")
            let code = String(format: "RES-2026-%02d", id)
            var res = db["boardResolutions"]?.arrayValue ?? []
            res.insert(.object([
                ("id", .int(Int64(id))), ("code", .string(code)), ("title", .string(title)),
                ("category", .string(args[1].stringValue ?? "Governance")), ("summary", .string(args[2].stringValue ?? "")),
                ("proposedBy", me["name"] ?? .string("")), ("status", .string("open")),
                ("votes", .array([.object([("directorId", me["id"] ?? .int(0)), ("directorName", me["name"] ?? .string("")), ("vote", .string("approve")), ("note", .string("Proponent"))])])),
                ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))
            ]), at: 0)
            db["boardResolutions"] = .array(res)
            pushAudit(&db, actor: me, action: "BOARD_RESOLUTION_FILED", target: code, note: title)
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitResolutionVote", params: [RpcParamSpec("resId", type: .int), RpcParamSpec("vote", type: .string), RpcParamSpec("note", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/pages/board.lyns") { args in
            let me = try requireActiveMember()
            guard me["isDirector"]?.boolValue == true else { throw RpcError("Board Director required.", status: 403) }
            let rid = args[0].intValue ?? 0; let vote = (args[1].stringValue ?? "approve").lowercased(); let note = args.count > 2 ? (args[2].stringValue ?? "") : ""
            var db = loadDb()
            let activeDirs = (db["members"]?.arrayValue ?? []).filter { $0["status"]?.stringValue == "active" && $0["isDirector"]?.boolValue == true }.count
            let quorum = max(2, Int(ceil(Double(activeDirs) / 2.0)))
            var list = db["boardResolutions"]?.arrayValue ?? []
            guard let idx = list.firstIndex(where: { $0["id"]?.intValue == rid }), var r = list[idx].dictionaryValue else { throw RpcError("Resolution not found", status: 404) }
            var votes = (r["votes"]?.arrayValue ?? []).filter { $0["directorId"]?.intValue != me["id"]?.intValue }
            votes.append(.object([("directorId", me["id"] ?? .int(0)), ("directorName", me["name"] ?? .string("")), ("vote", .string(vote)), ("note", .string(note))]))
            r["votes"] = .array(votes)
            if votes.filter({ $0["vote"]?.stringValue == "approve" }).count >= quorum { r["status"] = .string("passed") }
            else if votes.filter({ $0["vote"]?.stringValue == "reject" }).count >= quorum { r["status"] = .string("rejected") }
            list[idx] = .object(r); db["boardResolutions"] = .array(list)
            pushAudit(&db, actor: me, action: "RESOLUTION_VOTE", target: r["code"]?.stringValue ?? "", note: "Voted \(vote)")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitPettyVoucher", params: [RpcParamSpec("payee", type: .string), RpcParamSpec("category", type: .string), RpcParamSpec("purpose", type: .string), RpcParamSpec("amount", type: .double), RpcParamSpec("receiptRef", type: .string)], sourceFile: "ui/pages/petty_cash.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let payee = (args[0].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let amt = DemoBootstrap.round2(args[3].doubleValue ?? 0)
            guard !payee.isEmpty, amt > 0 else { throw RpcError("Payee and positive amount required.", status: 422) }
            var db = loadDb()
            let id = nextId(&db, key: "voucher")
            let vNo = String(format: "PCV-2026-%03d", id + 10)
            var pc = db["pettyCash"]?.dictionaryValue ?? [:]
            var vs = pc["vouchers"]?.arrayValue ?? []
            vs.insert(.object([
                ("id", .int(Int64(id))), ("voucherNumber", .string(vNo)), ("requestedById", me["id"] ?? .int(0)), ("requestedByName", me["name"] ?? .string("")),
                ("payee", .string(payee)), ("category", .string(args[1].stringValue ?? "Operations")), ("purpose", .string(args[2].stringValue ?? "")),
                ("amount", .double(amt)), ("actualSpent", .null), ("receiptRef", .string(args[4].stringValue ?? "")),
                ("status", .string("requested")), ("approvedBy", .null), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))
            ]), at: 0)
            pc["vouchers"] = .array(vs); db["pettyCash"] = .object(pc)
            pushAudit(&db, actor: me, action: "PETTY_CASH_REQUEST", target: vNo, note: "₱\(DemoBootstrap.formatPeso(amt)) to \(payee)")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitVoucherStep", params: [RpcParamSpec("voucherId", type: .int), RpcParamSpec("action", type: .string), RpcParamSpec("actualSpent", type: .double, optional: true, defaultValue: .double(0)), RpcParamSpec("receiptRef", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/pages/petty_cash.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let vid = args[0].intValue ?? 0; let act = (args[1].stringValue ?? "").lowercased()
            let actual = args.count > 2 ? (args[2].doubleValue ?? 0) : 0
            let ref = args.count > 3 ? (args[3].stringValue ?? "") : ""
            var db = loadDb()
            var pc = db["pettyCash"]?.dictionaryValue ?? [:]
            var vs = pc["vouchers"]?.arrayValue ?? []
            guard let idx = vs.firstIndex(where: { $0["id"]?.intValue == vid }), var v = vs[idx].dictionaryValue else { throw RpcError("Voucher not found", status: 404) }
            let amt = v["amount"]?.doubleValue ?? 0
            var bal = pc["balance"]?.doubleValue ?? 0
            switch act {
            case "approve": v["status"] = .string("approved"); v["approvedBy"] = me["name"] ?? .string("")
            case "reject": v["status"] = .string("rejected")
            case "disburse":
                guard bal >= amt else { throw RpcError("Insufficient petty cash balance.", status: 422) }
                bal = DemoBootstrap.round2(bal - amt); v["status"] = .string("disbursed")
            case "liquidate":
                let spent = actual > 0 ? min(amt, actual) : amt
                let refund = DemoBootstrap.round2(max(0, amt - spent))
                bal = DemoBootstrap.round2(bal + refund)
                v["actualSpent"] = .double(spent)
                if !ref.isEmpty { v["receiptRef"] = .string(ref) }
                v["status"] = .string("liquidated")
            default: break
            }
            vs[idx] = .object(v); pc["vouchers"] = .array(vs); pc["balance"] = .double(bal); db["pettyCash"] = .object(pc)
            pushAudit(&db, actor: me, action: "PETTY_CASH_\(act.uppercased())", target: v["voucherNumber"]?.stringValue ?? "")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitReplenish", params: [RpcParamSpec("amount", type: .double), RpcParamSpec("note", type: .string)], sourceFile: "ui/pages/petty_cash.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let amt = DemoBootstrap.round2(args[0].doubleValue ?? 0); let note = args[1].stringValue ?? "Replenishment"
            var db = loadDb()
            var pc = db["pettyCash"]?.dictionaryValue ?? [:]
            let bal = pc["balance"]?.doubleValue ?? 0; let lim = pc["fundLimit"]?.doubleValue ?? 25000
            guard amt > 0, bal + amt <= lim else { throw RpcError("Amount exceeds petty cash fund limit (max ₱\(DemoBootstrap.formatPeso(lim - bal))).", status: 422) }
            pc["balance"] = .double(DemoBootstrap.round2(bal + amt))
            let id = nextId(&db, key: "replenishment")
            var repls = pc["replenishments"]?.arrayValue ?? []
            repls.insert(.object([("id", .int(Int64(id))), ("amount", .double(amt)), ("byName", me["name"] ?? .string("")), ("note", .string(note)), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
            pc["replenishments"] = .array(repls); db["pettyCash"] = .object(pc)
            var tr = db["treasury"]?.dictionaryValue ?? [:]
            tr["cashOnHand"] = .double(DemoBootstrap.round2(max(0, (tr["cashOnHand"]?.doubleValue ?? 0) - amt)))
            db["treasury"] = .object(tr)
            pushAudit(&db, actor: me, action: "PETTY_CASH_REPLENISH", target: "FUND", note: "₱\(DemoBootstrap.formatPeso(amt))")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("employeesSaveLoanConfig", params: [RpcParamSpec("cfg", type: .object)], sourceFile: "ui/components/employees_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let inp = args.first?.dictionaryValue ?? [:]
            var db = loadDb()
            var cfgs = db["loanConfigs"]?.arrayValue ?? []
            let cid = inp["id"]?.intValue ?? 0
            if cid > 0, let idx = cfgs.firstIndex(where: { $0["id"]?.intValue == cid }), var cur = cfgs[idx].dictionaryValue {
                for (k, v) in inp { cur[k] = v }
                cfgs[idx] = .object(cur)
            } else {
                var newC = inp; newC["id"] = .int(Int64(nextId(&db, key: "loanConfig"))); newC["active"] = .bool(true)
                cfgs.append(.object(newC))
            }
            db["loanConfigs"] = .array(cfgs)
            pushAudit(&db, actor: me, action: "LOAN_CONFIG_SAVED", target: inp["code"]?.stringValue ?? "CFG")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("employeesSaveRoles", params: [RpcParamSpec("memberId", type: .int), RpcParamSpec("isEmployee", type: .bool), RpcParamSpec("staffRole", type: .string), RpcParamSpec("salary", type: .double), RpcParamSpec("isDirector", type: .bool), RpcParamSpec("boardRole", type: .string)], sourceFile: "ui/components/employees_portal.lyns") { args in
            let me = try requireActiveMember()
            guard me["isDirector"]?.boolValue == true || me["staffRole"]?.stringValue == "manager" else { throw RpcError("Director or Manager permission required.", status: 403) }
            let mid = args[0].intValue ?? 0
            var db = loadDb()
            var members = db["members"]?.arrayValue ?? []
            guard let idx = members.firstIndex(where: { $0["id"]?.intValue == mid }), var m = members[idx].dictionaryValue else { throw RpcError("Member not found", status: 404) }
            m["isEmployee"] = .bool(args[1].boolValue ?? false); m["staffRole"] = .string(args[2].stringValue ?? "none")
            m["monthlySalary"] = .double(args[3].doubleValue ?? 0); m["isDirector"] = .bool(args[4].boolValue ?? false)
            m["boardRole"] = .string(args[5].stringValue ?? "none")
            members[idx] = .object(m); db["members"] = .array(members)
            pushAudit(&db, actor: me, action: "ROLE_UPDATED", target: m["memberCode"]?.stringValue ?? "")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("employeesSaveProduct", params: [RpcParamSpec("prod", type: .object)], sourceFile: "ui/components/employees_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let inp = args.first?.dictionaryValue ?? [:]
            var db = loadDb()
            var prods = db["storeProducts"]?.arrayValue ?? []
            let pid = inp["id"]?.intValue ?? 0
            if pid > 0, let idx = prods.firstIndex(where: { $0["id"]?.intValue == pid }), var cur = prods[idx].dictionaryValue {
                for (k, v) in inp { cur[k] = v }; prods[idx] = .object(cur)
            } else {
                var np = inp; np["id"] = .int(Int64(nextId(&db, key: "product"))); prods.append(.object(np))
            }
            db["storeProducts"] = .array(prods)
            pushAudit(&db, actor: me, action: "PRODUCT_SAVED", target: inp["sku"]?.stringValue ?? "SKU")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitRaffleDraw", params: [RpcParamSpec("campaignId", type: .int), RpcParamSpec("prizeIndex", type: .int)], sourceFile: "ui/components/raffles_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let cid = args[0].intValue ?? 1; let pIdx = args[1].intValue ?? 0
            var db = loadDb()
            var raffles = db["raffles"]?.arrayValue ?? []
            guard let rIdx = raffles.firstIndex(where: { $0["id"]?.intValue == cid }), var rf = raffles[rIdx].dictionaryValue else { throw RpcError("Raffle not found", status: 404) }
            var prizes = rf["prizes"]?.arrayValue ?? []
            let tickets = rf["tickets"]?.arrayValue ?? []
            guard pIdx >= 0 && pIdx < prizes.count, var pr = prizes[pIdx].dictionaryValue, !tickets.isEmpty else { throw RpcError("No tickets in drum.", status: 422) }
            let prevWinners = Set(prizes.compactMap { $0["winnerId"]?.intValue })
            let eligible = tickets.filter { !prevWinners.contains($0["memberId"]?.intValue ?? -1) }
            let pool = eligible.isEmpty ? tickets : eligible
            let chosen = pool[Int.random(in: 0..<pool.count)]
            pr["winnerId"] = chosen["memberId"] ?? .int(0)
            pr["winnerName"] = chosen["memberName"] ?? .string("")
            pr["winningTicket"] = chosen["code"] ?? .string("")
            prizes[pIdx] = .object(pr)
            rf["prizes"] = .array(prizes)
            if prizes.allSatisfy({ $0["winnerId"] != nil && $0["winnerId"] != .null }) { rf["status"] = .string("completed") }
            raffles[rIdx] = .object(rf); db["raffles"] = .array(raffles)
            pushAudit(&db, actor: me, action: "RAFFLE_DRAW", target: chosen["code"]?.stringValue ?? "", note: "\(chosen["memberName"]?.stringValue ?? "") won \(pr["name"]?.stringValue ?? "")")
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitRaffleBulkTickets", params: [RpcParamSpec("campaignId", type: .int), RpcParamSpec("divisor", type: .double)], sourceFile: "ui/components/raffles_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let cid = args[0].intValue ?? 1; let div = max(1000, args[1].doubleValue ?? 10000)
            var db = loadDb()
            var raffles = db["raffles"]?.arrayValue ?? []
            guard let rIdx = raffles.firstIndex(where: { $0["id"]?.intValue == cid }), var rf = raffles[rIdx].dictionaryValue else { throw RpcError("Raffle not found", status: 404) }
            var tickets = rf["tickets"]?.arrayValue ?? []
            for m in (db["members"]?.arrayValue ?? []) where m["status"]?.stringValue == "active" {
                let bal = (m["shareCapital"]?.doubleValue ?? 0) + (m["regularSavings"]?.doubleValue ?? 0)
                let cnt = min(10, Int(floor(bal / div)))
                for _ in 0..<cnt {
                    let tid = nextId(&db, key: "ticket")
                    tickets.append(.object([("id", .int(Int64(tid))), ("code", .string(String(format: "GA26-%04d", tid))), ("memberId", m["id"] ?? .int(0)), ("memberName", m["name"] ?? .string("")), ("reason", .string("Bulk savings draw"))]))
                }
            }
            rf["tickets"] = .array(tickets); raffles[rIdx] = .object(rf); db["raffles"] = .array(raffles)
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitRaffleTickets", params: [RpcParamSpec("campaignId", type: .int), RpcParamSpec("memberId", type: .int), RpcParamSpec("count", type: .int), RpcParamSpec("reason", type: .string)], sourceFile: "ui/components/raffles_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let cid = args[0].intValue ?? 1; let mid = args[1].intValue ?? 1; let cnt = max(1, min(20, args[2].intValue ?? 1)); let reason = args[3].stringValue ?? "Manual issue"
            var db = loadDb()
            guard let m = (db["members"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == mid })?.dictionaryValue else { throw RpcError("Member not found", status: 404) }
            var raffles = db["raffles"]?.arrayValue ?? []
            guard let rIdx = raffles.firstIndex(where: { $0["id"]?.intValue == cid }), var rf = raffles[rIdx].dictionaryValue else { throw RpcError("Raffle not found", status: 404) }
            var tickets = rf["tickets"]?.arrayValue ?? []
            for _ in 0..<cnt {
                let tid = nextId(&db, key: "ticket")
                tickets.append(.object([("id", .int(Int64(tid))), ("code", .string(String(format: "GA26-%04d", tid))), ("memberId", .int(Int64(mid))), ("memberName", m["name"] ?? .string("")), ("reason", .string(reason))]))
            }
            rf["tickets"] = .array(tickets); raffles[rIdx] = .object(rf); db["raffles"] = .array(raffles)
            try saveDb(db)
            return .object(fullCoopState())
        }
        ServerRegistry.register("submitNewRaffleCampaign", params: [RpcParamSpec("title", type: .string), RpcParamSpec("description", type: .string), RpcParamSpec("drawDate", type: .string), RpcParamSpec("prizesText", type: .string)], sourceFile: "ui/components/raffles_portal.lyns") { args in
            let me = try requireActiveMember()
            guard isStaffOrDirector(me) else { throw RpcError("Staff/Director required.", status: 403) }
            let title = (args[0].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            guard title.count >= 3 else { throw RpcError("Title required.", status: 422) }
            var db = loadDb()
            let id = nextId(&db, key: "raffle")
            let lines = (args[3].stringValue ?? "Grand Prize: Gift Basket").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let prizes: [LynValue] = lines.enumerated().map { idx, ln in
                let parts = ln.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let tier = parts.count > 1 ? parts[0] : "Prize #\(idx + 1)"
                let pname = parts.count > 1 ? parts[1] : parts[0]
                return .object([("tier", .string(tier)), ("name", .string(pname)), ("winnerId", .null), ("winnerName", .null), ("winningTicket", .null)])
            }
            var raffles = db["raffles"]?.arrayValue ?? []
            raffles.insert(.object([("id", .int(Int64(id))), ("title", .string(title)), ("description", .string(args[1].stringValue ?? "")), ("drawDate", .string(args[2].stringValue ?? DemoBootstrap.dateAddingDays(days: 30))), ("status", .string("open")), ("prizes", .array(prizes)), ("tickets", .array([]))]), at: 0)
            db["raffles"] = .array(raffles)
            try saveDb(db)
            return .object(fullCoopState())
        }
    }

    private static func applyLoanInternal(borrower: [String: LynValue], configId: Int, principal: Double, termMonths: Int, purpose: String, coMakerIds: [Int], productId: Int?, orderId: Int?, cashPrice: Double?, downPayment: Double) throws {
        var db = loadDb()
        guard let cfg = (db["loanConfigs"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == configId })?.dictionaryValue else { throw RpcError("Loan product not found", status: 404) }
        let minA = cfg["minAmount"]?.doubleValue ?? 1000; let maxA = cfg["maxAmount"]?.doubleValue ?? 100000
        let minT = cfg["minTerm"]?.intValue ?? 3; let maxT = cfg["maxTerm"]?.intValue ?? 24
        guard principal >= minA && principal <= maxA else { throw RpcError("Principal must be between ₱\(DemoBootstrap.formatPeso(minA)) and ₱\(DemoBootstrap.formatPeso(maxA)).", status: 422) }
        guard termMonths >= minT && termMonths <= maxT else { throw RpcError("Term must be between \(minT) and \(maxT) months.", status: 422) }
        let ratio = cfg["minShareCapitalRatio"]?.doubleValue ?? 0.1
        let needCbu = DemoBootstrap.round2(principal * ratio)
        guard (borrower["shareCapital"]?.doubleValue ?? 0) >= needCbu else { throw RpcError("Requires at least ₱\(DemoBootstrap.formatPeso(needCbu)) Share Capital (CBU).", status: 422) }
        let reqCm = cfg["requiredCoMakers"]?.intValue ?? 1
        guard coMakerIds.count >= reqCm else { throw RpcError("Select at least \(reqCm) co-maker(s).", status: 422) }

        let q = computeQuote(config: cfg, principal: principal, termMonths: termMonths, downPayment: downPayment)
        let lid = nextId(&db, key: "loan")
        let lNo = String(format: "LN-2026-%04d", lid)
        let status = reqCm > 0 ? "awaiting_comakers" : "pending_staff"
        var loanObj: [String: LynValue] = [
            "id": .int(Int64(lid)), "loanNumber": .string(lNo), "memberId": borrower["id"] ?? .int(0), "memberName": borrower["name"] ?? .string(""),
            "configId": .int(Int64(configId)), "configCode": cfg["code"] ?? .string("REG"), "configName": cfg["name"] ?? .string(""),
            "isAppliance": cfg["isAppliance"] ?? .bool(false), "principal": .double(DemoBootstrap.round2(principal)),
            "termMonths": .int(Int64(termMonths)), "annualRate": cfg["annualRate"] ?? .double(12), "interestMethod": cfg["interestMethod"] ?? .string("diminishing"),
            "processingFee": q["processingFee"] ?? .double(0), "netProceeds": q["netProceeds"] ?? .double(principal),
            "monthlyPayment": q["monthlyPayment"] ?? .double(0), "totalInterest": q["totalInterest"] ?? .double(0),
            "totalPayable": q["totalPayable"] ?? .double(principal), "remainingBalance": q["totalPayable"] ?? .double(principal),
            "purpose": .string(purpose.isEmpty ? "Personal financing" : purpose), "status": .string(status),
            "boardVotes": .array([]), "schedule": .array([]), "createdAt": .string(ISO8601DateFormatter().string(from: Date()))
        ]
        if let pid = productId, let prod = (db["storeProducts"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == pid })?.dictionaryValue {
            loanObj["productId"] = .int(Int64(pid))
            loanObj["productName"] = prod["name"] ?? .string("")
            loanObj["cashPrice"] = .double(cashPrice ?? (prod["memberPrice"]?.doubleValue ?? principal))
            loanObj["downPayment"] = .double(downPayment)
            loanObj["deliveryStatus"] = .string("pending_approval")
            if let oid = orderId { loanObj["orderId"] = .int(Int64(oid)) }
        }
        var loans = db["loans"]?.arrayValue ?? []
        loans.insert(.object(loanObj), at: 0); db["loans"] = .array(loans)
        var cms = db["coMakerRequests"]?.arrayValue ?? []
        let members = db["members"]?.arrayValue ?? []
        let share = DemoBootstrap.round2(principal / Double(max(1, coMakerIds.count)))
        for cmId in coMakerIds {
            let cmName = members.first(where: { $0["id"]?.intValue == cmId })?["name"]?.stringValue ?? "Member"
            let cid = nextId(&db, key: "coMaker")
            cms.insert(.object([("id", .int(Int64(cid))), ("loanId", .int(Int64(lid))), ("loanNumber", .string(lNo)), ("borrowerId", borrower["id"] ?? .int(0)), ("borrowerName", borrower["name"] ?? .string("")), ("coMakerId", .int(Int64(cmId))), ("coMakerName", .string(cmName)), ("guaranteedAmount", .double(share)), ("status", .string("pending")), ("note", .string("")), ("createdAt", .string(ISO8601DateFormatter().string(from: Date())))]), at: 0)
        }
        db["coMakerRequests"] = .array(cms)
        pushAudit(&db, actor: borrower, action: "LOAN_APPLY", target: lNo, note: "Applied for ₱\(DemoBootstrap.formatPeso(principal))")
        try saveDb(db)
    }

    private static func cancelLinkedOrder(_ db: inout [String: LynValue], orderId: Int?) {
        guard let oid = orderId else { return }
        var orders = db["storeOrders"]?.arrayValue ?? []
        if let idx = orders.firstIndex(where: { $0["id"]?.intValue == oid }), var ord = orders[idx].dictionaryValue {
            ord["status"] = .string("cancelled")
            orders[idx] = .object(ord)
            db["storeOrders"] = .array(orders)
        }
    }

    // MARK: - Register All 7 HTTP Endpoints + Admin Overview

    private static func registerEndpointsAndAdmin(routes: RouteTable) {
        Admin.reset()
        Admin.group("Cooperative", icon: "dashboard", order: 1, description: "BayaniCoop treasury summary, loan products, and store inventory.")

        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/v1/health", name: "coop_health", sourceFile: "ui/api/v1.lyns") { _, _ in
            Response.json(["ok": .bool(true), "service": .string("bayanicoop-api")])
        })
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/v1/summary", name: "coop_summary", sourceFile: "ui/api/v1.lyns") { _, _ in
            let db = loadDb()
            let activeM = (db["members"]?.arrayValue ?? []).filter { $0["status"]?.stringValue == "active" }.count
            let openR = (db["raffles"]?.arrayValue ?? []).filter { $0["status"]?.stringValue == "open" }.count
            return Response.json([
                "cooperative": .string("BayaniCoop Multi-Purpose Cooperative"),
                "activeMembers": .int(Int64(activeM)),
                "loanProducts": .int(Int64((db["loanConfigs"]?.arrayValue ?? []).count)),
                "storeProducts": .int(Int64((db["storeProducts"]?.arrayValue ?? []).count)),
                "openRaffles": .int(Int64(openR)),
                "balanceSheet": .object(balanceSheetData(db))
            ])
        })
        Admin.registerEndpoint(id: "endpoint:GET:/api/v1/summary", method: "GET", path: "/api/v1/summary", fn: "coop_summary", spec: AdminSpec(group: "Cooperative", type: .stats, title: "BayaniCoop Summary", order: 1), source: "ui/api/v1.lyns", isPublic: true)

        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/v1/loan-configs", name: "coop_loan_configs", sourceFile: "ui/api/v1.lyns") { _, _ in
            Response.json(loadDb()["loanConfigs"] ?? .array([]))
        })
        Admin.registerEndpoint(id: "endpoint:GET:/api/v1/loan-configs", method: "GET", path: "/api/v1/loan-configs", fn: "coop_loan_configs", spec: AdminSpec(group: "Cooperative", type: .table, title: "Loan Products", order: 2, columns: ["code", "name", "annualRate", "interestMethod", "maxAmount"]), source: "ui/api/v1.lyns", isPublic: true)

        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/v1/loan-quote", name: "coop_loan_quote", sourceFile: "ui/api/v1.lyns") { _, args in
            let cid = DemoBootstrap.asInt(args["configId"], default: 1)
            let prin = DemoBootstrap.asDouble(args["principal"], default: 10000)
            let term = DemoBootstrap.asInt(args["termMonths"], default: 12)
            guard let cfg = (loadDb()["loanConfigs"]?.arrayValue ?? []).first(where: { $0["id"]?.intValue == cid })?.dictionaryValue else {
                return Response.json(["error": .string("Loan config not found")], status: 404)
            }
            return Response.json(["quote": .object(computeQuote(config: cfg, principal: prin, termMonths: term)), "schedule": .array(buildSchedule(config: cfg, principal: prin, termMonths: term, startDateIso: DemoBootstrap.formatDate(Date())))])
        })
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/v1/store/products", name: "coop_store_products", sourceFile: "ui/api/v1.lyns") { _, _ in
            Response.json(loadDb()["storeProducts"] ?? .array([]))
        })
        Admin.registerEndpoint(id: "endpoint:GET:/api/v1/store/products", method: "GET", path: "/api/v1/store/products", fn: "coop_store_products", spec: AdminSpec(group: "Cooperative", type: .table, title: "Coop Mart Inventory", order: 3, columns: ["sku", "name", "category", "memberPrice", "stock"]), source: "ui/api/v1.lyns", isPublic: true)

        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/v1/raffles", name: "coop_raffles", sourceFile: "ui/api/v1.lyns") { _, _ in
            let rawRaffles = loadDb()["raffles"]?.arrayValue ?? []
            var list: [LynValue] = []
            for r in rawRaffles {
                var item = OrderedMap()
                item["id"] = r["id"] ?? .int(0)
                item["title"] = r["title"] ?? .string("")
                item["drawDate"] = r["drawDate"] ?? .string("")
                item["status"] = r["status"] ?? .string("")
                item["ticketCount"] = .int(Int64((r["tickets"]?.arrayValue ?? []).count))
                item["prizes"] = r["prizes"] ?? .array([])
                list.append(.object(item))
            }
            return Response.json(LynValue.array(list))
        })
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/export/ledger.csv", name: "export_ledger_csv", sourceFile: "ui/pages/balances.lyns") { _, _ in
            guard let me = currentMember(), let mid = me["id"]?.intValue else { return Response.redirect("/login", status: 302) }
            let txns = (loadDb()["savingsTxns"]?.arrayValue ?? []).filter { $0["memberId"]?.intValue == mid }
            var csv = "id,date,reference,account,type,amount,balance_after,note\n"
            for t in txns {
                let row = [
                    t["id"]?.coercedString ?? "", t["createdAt"]?.stringValue ?? "", t["reference"]?.stringValue ?? "",
                    t["accountType"]?.stringValue ?? "", t["txnType"]?.stringValue ?? "",
                    String(format: "%.2f", t["amount"]?.doubleValue ?? 0), String(format: "%.2f", t["balanceAfter"]?.doubleValue ?? 0),
                    t["note"]?.stringValue ?? ""
                ].map(DemoBootstrap.csvEscape).joined(separator: ",")
                csv += row + "\n"
            }
            return Response(status: 200, headers: [
                ("Content-Type", "text/csv; charset=utf-8"),
                ("Content-Disposition", "attachment; filename=\"bayanicoop-ledger.csv\""),
                ("Cache-Control", "no-store")
            ], body: Data(csv.utf8))
        })
    }
}
