import LynSwift

// What the tables hold: each row is one of these, as JSON. Only the server has them whole; what the pages get is in views.swift.

struct Member: Record {
    static let table = "members", what = "Member", newestFirst = false
    var id: Int; var memberCode: String; var name: String; var email: String; var passwordHash: String; var status: String
    var isEmployee = false; var staffRole = "none"; var monthlySalary = 0.0; var isDirector = false; var boardRole = "none"
    var shareCapital = 0.0; var regularSavings = 0.0; var timeDeposit = 0.0; var rewardPoints = 0; var pledgedShareCapital = 0.0
    var department: String; var phone: String; var address: String; var createdAt: String; var approvedBy: String? = nil; var approvedAt: String? = nil

    var isActive: Bool { status == "active" }
    var isStaff: Bool { isEmployee || isDirector }
    var role: String {
        if !isActive { return "Pending Member" }
        let parts = (isDirector ? ["Board: \(boardRole)"] : []) + (isEmployee ? ["Staff: \(staffRole)"] : [])
        return parts.isEmpty ? "Member" : parts.joined(separator: " · ")
    }

    subscript(account: Account) -> Double {
        get { switch account { case .shareCapital: shareCapital; case .regularSavings: regularSavings; case .timeDeposit: timeDeposit } }
        set { switch account { case .shareCapital: shareCapital = newValue; case .regularSavings: regularSavings = newValue; case .timeDeposit: timeDeposit = newValue } }
    }
}

enum Account: String {
    case shareCapital = "share_capital", regularSavings = "regular_savings", timeDeposit = "time_deposit"

    init(named name: String) throws {
        guard let account = Account(rawValue: name) else { throw RpcError("There is no account '\(name)'.", status: 422) }
        self = account
    }
}

struct Txn: Record {
    static let table = "savings_txns", what = "Transaction"
    var id: Int; var memberId: Int; var accountType: String; var txnType: String; var amount: Double; var balanceAfter: Double
    var reference: String; var note: String; var createdAt: String
}

struct LoanConfig: Record {
    static let table = "loan_configs", what = "Loan product", newestFirst = false
    var id: Int; var code: String; var name: String; var annualRate: Double; var interestMethod: String
    var minAmount: Double; var maxAmount: Double; var minTerm: Int; var maxTerm: Int; var processingFeePct: Double
    var requiredCoMakers: Int; var minShareCapitalRatio: Double; var boardApprovalAbove: Double; var isAppliance: Bool; var active: Bool = true
}

struct Quote: Codable {
    var principal: Double; var termMonths: Int; var processingFee: Double; var netProceeds: Double
    var monthlyPayment: Double; var totalInterest: Double; var totalPayable: Double
}
struct Installment: Codable {
    var installment: Int; var dueDate: String; var principal: Double; var interest: Double; var total: Double; var endingBalance: Double
    var paid: Bool = false; var paidAt: String? = nil
}
struct QuoteWithSchedule: Codable { let quote: Quote; let schedule: [Installment] }
struct Vote: Codable { var directorId: Int; var directorName: String; var vote: String; var note: String }

struct Loan: Record {
    static let table = "loans", what = "Loan"
    var id: Int; var loanNumber: String; var memberId: Int; var memberName: String; var configId: Int; var configName: String; var isAppliance: Bool = false
    var productId: Int? = nil; var productName: String? = nil; var orderId: Int? = nil; var cashPrice: Double? = nil; var downPayment: Double? = nil
    var principal: Double; var termMonths: Int; var annualRate: Double; var interestMethod: String
    var processingFee: Double; var netProceeds: Double; var monthlyPayment: Double; var totalInterest: Double; var totalPayable: Double; var remainingBalance: Double
    var purpose: String; var status: String; var deliveryStatus: String? = nil; var staffReviewedBy: String? = nil
    var boardVotes: [Vote] = []; var disbursedAt: String? = nil; var schedule: [Installment] = []; var createdAt: String
}

struct CoMakerRequest: Record {
    static let table = "co_maker_requests", what = "Co-maker request"
    var id: Int; var loanId: Int; var loanNumber: String; var borrowerId: Int; var borrowerName: String; var coMakerId: Int; var coMakerName: String
    var guaranteedAmount: Double; var status: String; var note: String; var createdAt: String
}

struct Product: Record {
    static let table = "store_products", what = "Product", newestFirst = false
    var id: Int; var sku: String; var name: String; var category: String; var retailPrice: Double; var memberPrice: Double
    var stock: Int; var applianceEligible: Bool; var warrantyMonths: Int
}

struct OrderLine: Codable { var productId: Int; var name: String; var qty: Int; var unitPrice: Double }
struct Order: Record {
    static let table = "store_orders", what = "Order"
    var id: Int; var orderNumber: String; var memberId: Int; var memberName: String; var items: [OrderLine]; var totalAmount: Double
    var paymentMethod: String; var deliveryMethod: String; var status: String; var loanId: Int? = nil; var createdAt: String
}

struct Voucher: Record {
    static let table = "petty_cash_vouchers", what = "Voucher"
    var id: Int; var voucherNumber: String; var requestedById: Int; var requestedByName: String; var payee: String; var category: String; var purpose: String
    var amount: Double; var actualSpent: Double? = nil; var receiptRef: String; var status: String; var approvedBy: String? = nil; var createdAt: String
}
struct Replenishment: Record {
    static let table = "petty_cash_replenishments", what = "Replenishment"
    var id: Int; var amount: Double; var byName: String; var note: String; var createdAt: String
}

struct Resolution: Record {
    static let table = "board_resolutions", what = "Resolution"
    var id: Int; var code: String; var title: String; var category: String; var summary: String; var proposedBy: String; var status: String
    var votes: [Vote]; var createdAt: String
}

struct Prize: Codable { var tier: String; var name: String; var winnerId: Int? = nil; var winnerName: String? = nil; var winningTicket: String? = nil }
struct Ticket: Codable { var id: Int; var code: String; var memberId: Int; var memberName: String; var reason: String }
struct Raffle: Record {
    static let table = "raffles", what = "Raffle"
    var id: Int; var title: String; var description: String; var drawDate: String; var status: String; var prizes: [Prize]; var tickets: [Ticket]
}

struct AuditEntry: Record {
    static let table = "audit_logs", what = "Audit entry"
    var id: Int; var actorId: Int; var actorName: String; var action: String; var target: String; var note: String; var createdAt: String
}

/// The cooperative's own money, and the petty cash box: one of each, in coop_state.
struct Treasury: Single {
    static let key = "treasury"
    var cashOnHand = 0.0; var interestEarned = 0.0; var feesEarned = 0.0; var storeRevenue = 0.0; var dividendsPaid = 0.0
}
struct PettyCash: Single {
    static let key = "pettyCash"
    var fundLimit: Double = 25000.0; var balance: Double = 0.0; var lowThreshold: Double = 5000.0; var custodianName: String = ""
}
