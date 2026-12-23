import LynSwift

/// The cooperative a new database starts with: seven members (password coop1234), their savings, loans and orders.
func seedIfEmpty() throws {
    guard try Db.table("members").count() == 0 else { return }
    try Store.change {
        try seedMembers()
        try seedLoans()
        try seedStore()
        try seedGovernance()
        try seedLedgers()
    }
}

private func seedMembers() throws {
    let hash = try Auth.hash(firstPassword()), founded = "2025-01-10T09:00:00.000Z"
    func member(
        _ id: Int, _ name: String, staff: String? = nil, salary: Double = 0, board: String? = nil, cbu: Double, savings: Double, deposit: Double, points: Int,
        _ department: String, _ phone: String, _ address: String
    ) throws {
        try Store.add(Member(
            id: id, memberCode: "COOP-2026-00\(id)", name: name, email: "\(name.split(separator: " ")[0].lowercased())@coop.local", passwordHash: hash, status: "active",
            isEmployee: staff != nil, staffRole: staff ?? "none", monthlySalary: salary, isDirector: board != nil, boardRole: board ?? "none",
            shareCapital: cbu, regularSavings: savings, timeDeposit: deposit, rewardPoints: points,
            department: department, phone: phone, address: address, createdAt: founded, approvedBy: "Founding Assembly", approvedAt: founded
        ))
    }
    try member(1, "Elena Santos", board: "chair", cbu: 85000, savings: 42000, deposit: 50000, points: 420, "Executive Governance", "0917-555-0101", "14 Mabini St, Quezon City")
    try member(2, "Marco Reyes", staff: "loan_officer", salary: 38000, cbu: 45000, savings: 26500, deposit: 15000, points: 210, "Credit & Loans Desk", "0917-555-0102", "88 Rizal Ave, Pasig City")
    try member(3, "Carla Mendoza", cbu: 32000, savings: 19800, deposit: 10000, points: 185, "Operations", "0917-555-0103", "22 Katipunan Rd, Quezon City")
    try member(4, "David Lim", staff: "accountant", salary: 44000, board: "treasurer", cbu: 72000, savings: 54000, deposit: 40000, points: 340, "Treasury & Audit", "0917-555-0104", "5 Ayala Ext, Makati City")
    try member(5, "Sofia Cruz", staff: "store_clerk", salary: 29500, cbu: 28000, savings: 14200, deposit: 0, points: 160, "Coop Mart & Petty Cash", "0917-555-0105", "41 Shaw Blvd, Mandaluyong")
    try member(6, "Ramon Torres", board: "director", cbu: 60000, savings: 31000, deposit: 25000, points: 260, "Engineering", "0917-555-0106", "9 Ortigas Ave, San Juan")
    try Store.add(Member(
        id: 7, memberCode: "COOP-2026-007", name: "Lia Navarro", email: "lia@coop.local", passwordHash: hash, status: "pending", pledgedShareCapital: 5000,
        department: "Customer Care", phone: "0917-555-0107", address: "77 Taft Ave, Manila", createdAt: "2026-11-29T14:20:00.000Z"
    ))
}

private func seedLoans() throws {
    func config(
        _ id: Int, _ code: String, _ name: String, _ rate: Double, _ method: String, _ amounts: ClosedRange<Double>, _ months: ClosedRange<Int>,
        fee: Double, coMakers: Int, capital: Double, board: Double, appliance: Bool = false
    ) throws -> LoanConfig {
        let c = LoanConfig(
            id: id, code: code, name: name, annualRate: rate, interestMethod: method, minAmount: amounts.lowerBound, maxAmount: amounts.upperBound,
            minTerm: months.lowerBound, maxTerm: months.upperBound, processingFeePct: fee, requiredCoMakers: coMakers, minShareCapitalRatio: capital,
            boardApprovalAbove: board, isAppliance: appliance
        )
        try Store.add(c)
        return c
    }
    let regular = try config(1, "REG", "Regular Multi-Purpose Loan", 12, "diminishing", 5000...150000, 3...24, fee: 2, coMakers: 2, capital: 0.25, board: 50000)
    _ = try config(2, "EMG", "Emergency Assistance Loan", 6, "flat", 2000...30000, 3...12, fee: 1, coMakers: 1, capital: 0.1, board: 25000)
    let appliance = try config(3, "APP", "Appliance & Gadget Loan", 10, "flat", 5000...100000, 6...24, fee: 1.5, coMakers: 1, capital: 0.15, board: 40000, appliance: true)
    _ = try config(4, "CAL", "Calamity & Livelihood Loan", 4, "diminishing", 5000...80000, 6...36, fee: 0.5, coMakers: 1, capital: 0.1, board: 50000)

    func loan(_ id: Int, _ member: Int, _ name: String, _ c: LoanConfig, _ principal: Double, _ months: Int, _ purpose: String, _ status: String, _ at: String) -> Loan {
        let q = c.quote(principal, months: months)
        return Loan(
            id: id, loanNumber: "LN-2026-000\(id)", memberId: member, memberName: name, configId: c.id, configName: c.name, isAppliance: c.isAppliance,
            principal: principal, termMonths: months, annualRate: c.annualRate, interestMethod: c.interestMethod, processingFee: q.processingFee, netProceeds: q.netProceeds,
            monthlyPayment: q.monthlyPayment, totalInterest: q.totalInterest, totalPayable: q.totalPayable, remainingBalance: q.totalPayable,
            purpose: purpose, status: status, createdAt: at
        )
    }
    var tuition = loan(1, 3, "Carla Mendoza", regular, 30000, 6, "Tuition & semester books", "active", "2026-08-25T10:00:00.000Z")
    (tuition.staffReviewedBy, tuition.disbursedAt) = ("Marco Reyes", "2026-09-01")
    tuition.schedule = regular.schedule(30000, months: 6, from: "2026-09-01")
    for i in 0..<2 { (tuition.schedule[i].paid, tuition.schedule[i].paidAt) = (true, tuition.schedule[i].dueDate) }
    tuition.remainingBalance = round2(tuition.schedule.filter { !$0.paid }.reduce(0) { $0 + $1.total })
    try Store.add(tuition)

    var fridge = loan(2, 5, "Sofia Cruz", appliance, 20000, 12, "Kitchen upgrade — FrostFree Inverter Refrigerator", "awaiting_comakers", "2026-11-28T11:30:00.000Z")
    (fridge.productId, fridge.productName, fridge.orderId, fridge.cashPrice, fridge.downPayment) = (1, "FrostFree Inverter Refrigerator 8.2 cu.ft", 2, 22490, 2490)
    fridge.deliveryStatus = "pending_approval"
    try Store.add(fridge)

    var solar = loan(3, 3, "Carla Mendoza", regular, 65000, 12, "Home solar backup installation", "pending_board", "2026-11-27T15:10:00.000Z")
    (solar.staffReviewedBy, solar.boardVotes) = ("Marco Reyes", [Vote(directorId: 1, directorName: "Elena Santos", vote: "approve", note: "Strong repayment history")])
    try Store.add(solar)

    try Store.add(CoMakerRequest(id: 1, loanId: 1, loanNumber: "LN-2026-0001", borrowerId: 3, borrowerName: "Carla Mendoza", coMakerId: 2, coMakerName: "Marco Reyes", guaranteedAmount: 15000, status: "accepted", note: "Approved", createdAt: "2026-08-25T10:05:00.000Z"))
    try Store.add(CoMakerRequest(id: 2, loanId: 1, loanNumber: "LN-2026-0001", borrowerId: 3, borrowerName: "Carla Mendoza", coMakerId: 6, coMakerName: "Ramon Torres", guaranteedAmount: 15000, status: "accepted", note: "Happy to co-sign", createdAt: "2026-08-25T10:15:00.000Z"))
    try Store.add(CoMakerRequest(id: 3, loanId: 2, loanNumber: "LN-2026-0002", borrowerId: 5, borrowerName: "Sofia Cruz", coMakerId: 3, coMakerName: "Carla Mendoza", guaranteedAmount: 20000, status: "pending", note: "", createdAt: "2026-11-28T11:30:00.000Z"))
    try Store.add(CoMakerRequest(id: 4, loanId: 3, loanNumber: "LN-2026-0003", borrowerId: 3, borrowerName: "Carla Mendoza", coMakerId: 2, coMakerName: "Marco Reyes", guaranteedAmount: 32500, status: "accepted", note: "Verified CBU", createdAt: "2026-11-27T15:15:00.000Z"))
    try Store.add(CoMakerRequest(id: 5, loanId: 3, loanNumber: "LN-2026-0003", borrowerId: 3, borrowerName: "Carla Mendoza", coMakerId: 4, coMakerName: "David Lim", guaranteedAmount: 32500, status: "accepted", note: "Good standing", createdAt: "2026-11-27T16:00:00.000Z"))
}

private func seedStore() throws {
    func product(_ id: Int, _ sku: String, _ name: String, _ category: String, _ retail: Double, _ member: Double, _ stock: Int, financed: Bool = false, warranty: Int = 0) throws {
        try Store.add(Product(id: id, sku: sku, name: name, category: category, retailPrice: retail, memberPrice: member, stock: stock, applianceEligible: financed, warrantyMonths: warranty))
    }
    try product(1, "APP-REF-230", "FrostFree Inverter Refrigerator 8.2 cu.ft", "Appliances", 24990, 22490, 8, financed: true, warranty: 24)
    try product(2, "APP-AC-150", "EcoCool Split-Type Inverter Aircon 1.5HP", "Appliances", 32500, 29500, 6, financed: true, warranty: 36)
    try product(3, "APP-WM-080", "TurboWash Automatic Washing Machine 8.5kg", "Appliances", 18500, 16800, 10, financed: true, warranty: 24)
    try product(4, "APP-TV-055", "VisionPlus 55\" 4K UHD Google Smart TV", "Appliances", 27900, 24900, 5, financed: true, warranty: 24)
    try product(5, "TECH-LT-014", "WorkPro 14\" Ryzen 5 Laptop (16GB / 512GB)", "Tech & Work", 36900, 33500, 7, financed: true, warranty: 12)
    try product(6, "GRO-RICE-25", "Dinorado Premium Rice (25kg Sack)", "Groceries", 1650, 1480, 65)
    try product(7, "GRO-OIL-05", "Coop Harvest Cooking Oil (5L)", "Groceries", 540, 485, 42)
    try product(8, "HOM-FAN-016", "BreezeMax DC Inverter Stand Fan 16\"", "Home & Living", 2890, 2490, 18, warranty: 12)

    try Store.add(Order(id: 1, orderNumber: "ORD-2026-001", memberId: 3, memberName: "Carla Mendoza", items: [
        OrderLine(productId: 6, name: "Dinorado Premium Rice (25kg Sack)", qty: 2, unitPrice: 1480),
        OrderLine(productId: 7, name: "Coop Harvest Cooking Oil (5L)", qty: 1, unitPrice: 485)
    ], totalAmount: 3445, paymentMethod: "savings_deduct", deliveryMethod: "pickup", status: "completed", createdAt: "2026-11-15T09:40:00.000Z"))
    try Store.add(Order(id: 2, orderNumber: "ORD-2026-002", memberId: 5, memberName: "Sofia Cruz", items: [
        OrderLine(productId: 1, name: "FrostFree Inverter Refrigerator 8.2 cu.ft", qty: 1, unitPrice: 22490)
    ], totalAmount: 22490, paymentMethod: "appliance_loan", deliveryMethod: "delivery", status: "awaiting_loan_approval", loanId: 2, createdAt: "2026-11-28T11:30:00.000Z"))
}

private func seedGovernance() throws {
    try Store.set(Treasury(cashOnHand: 420000, interestEarned: 18450, feesEarned: 3250, storeRevenue: 48920, dividendsPaid: 12400))
    try Store.set(PettyCash(fundLimit: 25000, balance: 18450, lowThreshold: 5000, custodianName: "Sofia Cruz"))
    try Store.add(Voucher(id: 1, voucherNumber: "PCV-2026-011", requestedById: 2, requestedByName: "Marco Reyes", payee: "Metro Office Depot", category: "Office Supplies", purpose: "Thermal receipt rolls and folders", amount: 3200, actualSpent: 3150, receiptRef: "OR-88412", status: "liquidated", approvedBy: "David Lim", createdAt: "2026-11-10T10:00:00.000Z"))
    try Store.add(Voucher(id: 2, voucherNumber: "PCV-2026-012", requestedById: 5, requestedByName: "Sofia Cruz", payee: "QuickFix Logistics", category: "Delivery Fuel", purpose: "Appliance delivery van diesel", amount: 3400, receiptRef: "TMP-9920", status: "disbursed", approvedBy: "David Lim", createdAt: "2026-11-25T14:20:00.000Z"))
    try Store.add(Voucher(id: 3, voucherNumber: "PCV-2026-013", requestedById: 5, requestedByName: "Sofia Cruz", payee: "Bayanihan Catering", category: "Board Meeting", purpose: "Q4 Board assembly refreshments", amount: 2400, receiptRef: "EST-104", status: "requested", createdAt: "2026-11-29T08:15:00.000Z"))
    try Store.add(Replenishment(id: 1, amount: 12000, byName: "David Lim", note: "November mid-month replenishment", createdAt: "2026-11-05T16:00:00.000Z"))

    try Store.add(Resolution(id: 1, code: "RES-2026-01", title: "Adopt 4.5% Annual Share Capital Dividend Target", category: "Dividends & Savings", summary: "Set target patronage and CBU dividend payout rate for fiscal year 2026.", proposedBy: "David Lim", status: "passed", votes: [
        Vote(directorId: 1, directorName: "Elena Santos", vote: "approve", note: "Agreed"),
        Vote(directorId: 4, directorName: "David Lim", vote: "approve", note: "Proponent"),
        Vote(directorId: 6, directorName: "Ramon Torres", vote: "approve", note: "Supported")
    ], createdAt: "2026-10-15T10:00:00.000Z"))
    try Store.add(Resolution(id: 2, code: "RES-2026-02", title: "Increase Petty Cash Fund Ceiling from ₱25,000 to ₱35,000", category: "Treasury & Petty Cash", summary: "Accommodate rising appliance delivery fuel and branch stationery outlays.", proposedBy: "Elena Santos", status: "open", votes: [
        Vote(directorId: 1, directorName: "Elena Santos", vote: "approve", note: "Proponent")
    ], createdAt: "2026-11-20T13:00:00.000Z"))
    try Store.add(Resolution(id: 3, code: "RES-2026-03", title: "Approve 2026 General Assembly Raffle Budget (₱60,000)", category: "Member Engagement", summary: "Allocate member loyalty raffle prizes from annual community surplus.", proposedBy: "Ramon Torres", status: "open", votes: [
        Vote(directorId: 6, directorName: "Ramon Torres", vote: "approve", note: "Proponent")
    ], createdAt: "2026-11-26T15:30:00.000Z"))

    try Store.add(Raffle(id: 1, title: "Annual General Assembly Grand Raffle 2026", description: "Year-end appreciation draw for active BayaniCoop savers.", drawDate: "2026-12-20", status: "open", prizes: [
        Prize(tier: "Grand Prize", name: "55\" 4K UHD Google Smart TV"),
        Prize(tier: "2nd Prize", name: "₱15,000 Savings Credit"),
        Prize(tier: "3rd Prize", name: "Coop Mart ₱5,000 Grocery Basket")
    ], tickets: [
        Ticket(id: 1, code: "GA26-0001", memberId: 1, memberName: "Elena Santos", reason: "Savings loyalty"),
        Ticket(id: 2, code: "GA26-0002", memberId: 1, memberName: "Elena Santos", reason: "Savings loyalty"),
        Ticket(id: 3, code: "GA26-0003", memberId: 2, memberName: "Marco Reyes", reason: "Savings loyalty"),
        Ticket(id: 4, code: "GA26-0004", memberId: 3, memberName: "Carla Mendoza", reason: "On-time repayment"),
        Ticket(id: 5, code: "GA26-0005", memberId: 3, memberName: "Carla Mendoza", reason: "Coop Mart order"),
        Ticket(id: 6, code: "GA26-0006", memberId: 4, memberName: "David Lim", reason: "Savings loyalty"),
        Ticket(id: 7, code: "GA26-0007", memberId: 5, memberName: "Sofia Cruz", reason: "Savings loyalty"),
        Ticket(id: 8, code: "GA26-0008", memberId: 6, memberName: "Ramon Torres", reason: "Savings loyalty")
    ]))
    try Store.add(Raffle(id: 2, title: "Mid-Year Savers Loyalty Draw", description: "Mid-year reward for consistent CBU contributors.", drawDate: "2026-07-15", status: "completed", prizes: [
        Prize(tier: "1st Prize", name: "₱10,000 Savings Bonus", winnerId: 3, winnerName: "Carla Mendoza", winningTicket: "MY26-0004"),
        Prize(tier: "2nd Prize", name: "BreezeMax DC Inverter Stand Fan", winnerId: 2, winnerName: "Marco Reyes", winningTicket: "MY26-0002")
    ], tickets: [
        Ticket(id: 9, code: "MY26-0001", memberId: 1, memberName: "Elena Santos", reason: "Mid-year saver"),
        Ticket(id: 10, code: "MY26-0002", memberId: 2, memberName: "Marco Reyes", reason: "Mid-year saver"),
        Ticket(id: 11, code: "MY26-0003", memberId: 4, memberName: "David Lim", reason: "Mid-year saver"),
        Ticket(id: 12, code: "MY26-0004", memberId: 3, memberName: "Carla Mendoza", reason: "Mid-year saver")
    ]))
}

private func seedLedgers() throws {
    try Store.add(Txn(id: 1, memberId: 3, accountType: "share_capital", txnType: "deposit", amount: 32000, balanceAfter: 32000, reference: "CBU-2026-003", note: "Initial Share Capital build-up", createdAt: "2026-02-01T09:00:00.000Z"))
    try Store.add(Txn(id: 2, memberId: 3, accountType: "regular_savings", txnType: "loan_disbursement", amount: 29400, balanceAfter: 33597.90, reference: "LN-2026-0001", note: "Net proceeds credited", createdAt: "2026-09-01T10:00:00.000Z"))
    try Store.add(Txn(id: 3, memberId: 3, accountType: "regular_savings", txnType: "loan_repayment", amount: -5176.45, balanceAfter: 28421.45, reference: "LN-2026-0001-1", note: "Installment #1 auto-deduct", createdAt: "2026-10-01T09:00:00.000Z"))
    try Store.add(Txn(id: 4, memberId: 3, accountType: "regular_savings", txnType: "loan_repayment", amount: -5176.45, balanceAfter: 23245.00, reference: "LN-2026-0001-2", note: "Installment #2 auto-deduct", createdAt: "2026-11-01T09:00:00.000Z"))
    try Store.add(Txn(id: 5, memberId: 3, accountType: "regular_savings", txnType: "store_purchase", amount: -3445, balanceAfter: 19800, reference: "ORD-2026-001", note: "Coop Mart grocery order", createdAt: "2026-11-15T09:40:00.000Z"))
    try Store.add(Txn(id: 6, memberId: 1, accountType: "share_capital", txnType: "deposit", amount: 85000, balanceAfter: 85000, reference: "CBU-2026-001", note: "Founding Share Capital", createdAt: "2025-01-10T09:00:00.000Z"))
    try Store.add(Txn(id: 7, memberId: 2, accountType: "regular_savings", txnType: "deposit", amount: 26500, balanceAfter: 26500, reference: "SAV-2026-002", note: "Monthly payroll savings", createdAt: "2026-11-01T09:00:00.000Z"))

    try Store.add(AuditEntry(id: 1, actorId: 1, actorName: "Elena Santos", action: "BOARD_RESOLUTION", target: "RES-2026-01", note: "Passed 4.5% dividend target", createdAt: "2026-10-15T10:30:00.000Z"))
    try Store.add(AuditEntry(id: 2, actorId: 3, actorName: "Carla Mendoza", action: "STORE_ORDER", target: "ORD-2026-001", note: "₱3,445.00 via savings_deduct", createdAt: "2026-11-15T09:40:00.000Z"))
    try Store.add(AuditEntry(id: 3, actorId: 3, actorName: "Carla Mendoza", action: "LOAN_APPLY", target: "LN-2026-0003", note: "Applied for ₱65,000.00", createdAt: "2026-11-27T15:10:00.000Z"))
    try Store.add(AuditEntry(id: 4, actorId: 2, actorName: "Marco Reyes", action: "LOAN_REVIEW", target: "LN-2026-0003", note: "Forwarded high-value loan to Board", createdAt: "2026-11-28T09:00:00.000Z"))
    try Store.add(AuditEntry(id: 5, actorId: 7, actorName: "Lia Navarro", action: "MEMBER_SIGNUP", target: "COOP-2026-007", note: "New member application submitted", createdAt: "2026-11-29T14:20:00.000Z"))
}
