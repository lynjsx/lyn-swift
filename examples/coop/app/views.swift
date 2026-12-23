import LynSwift

// What each page reads. The browser gets the fields that the page's code uses, and never a whole Member.

struct Viewer: Codable { let id: Int; let name: String; let email: String; let isStaff: Bool; let isDirector: Bool }
struct Person: Codable { let id: Int; let name: String; let memberCode: String }
struct Balances: Codable { let shareCapital: Double; let regularSavings: Double; let timeDeposit: Double; let rewardPoints: Int }
struct Demo: Codable { let name: String; let role: String; let email: String }

struct Shell: Codable {
    let name: String; let memberCode: String; let role: String; let shareCapital: Double; let regularSavings: Double; let rewardPoints: Int
    let coMaker: Int; let approvals: Int; let board: Int; let orders: Int
}

/// `isStaff`, here and below: whom the answer is for. It comes with the data, so an open page follows it when somebody's role changes.
/// The functions read the same tables for everybody and decide afterwards what to tell, because a page follows what its function read.
struct DashboardData: Codable {
    let isStaff: Bool; let me: Balances; let loanBalance: Double; let activeLoans: Int; let requests: [CoMakerRequest]; let txns: [Txn]; let resolutions: [Resolution]; let activity: [AuditEntry]
}

struct BalanceSheet: Codable {
    let cashOnHand: Double; let pettyCashBalance: Double; let loansReceivable: Double; let totalAssets: Double
    let shareCapital: Double; let regularSavings: Double; let timeDeposits: Double; let totalMemberEquity: Double
    let interestEarned: Double; let feesEarned: Double; let storeRevenue: Double; let dividendsPaid: Double
}
struct BalancesData: Codable { let me: Balances; let txns: [Txn]; let loans: [Loan]; let sheet: BalanceSheet? }
struct SavingsData: Codable { let me: Balances; let members: [Person] }
struct LoansData: Codable { let configs: [LoanConfig]; let loans: [Loan]; let requests: [CoMakerRequest]; let peers: [Person] }
struct AppliancesData: Codable { let products: [Product]; let loans: [Loan]; let peers: [Person]; let rate: Double }
struct StoreData: Codable { let products: [Product]; let mine: [Order]; let all: [Order] }
struct RafflesData: Codable { let raffles: [Raffle]; let members: [Person] }

struct Applicant: Codable { let id: Int; let memberCode: String; let name: String; let department: String; let pledgedShareCapital: Double }
struct ApprovalsData: Codable { let isStaff: Bool; let applicants: [Applicant]; let staffLoans: [Loan]; let boardLoans: [Loan]; let vouchers: [Voucher]; let awaitingCoMakers: Int }

struct Employee: Codable { let id: Int; let memberCode: String; let name: String; let role: String; let status: String; let isEmployee: Bool; let isDirector: Bool; let boardRole: String; let salary: Double? }
struct EmployeesData: Codable { let isStaff: Bool; let configs: [LoanConfig]; let members: [Employee]; let products: [Product]; let audit: [AuditEntry] }
struct BoardPage: Codable { let isStaff: Bool; let directors: Int; let quorum: Int; let resolutions: [Resolution]; let loans: [Loan]; let cashOnHand: Double }
struct PettyCashData: Codable { let isStaff: Bool; let fund: PettyCash; let vouchers: [Voucher] }

struct Summary: Codable { let cooperative: String; let activeMembers: Int; let loanProducts: Int; let storeProducts: Int; let openRaffles: Int; let balanceSheet: BalanceSheet? }
struct RaffleSummary: Codable { let id: Int; let title: String; let drawDate: String; let status: String; let ticketCount: Int; let prizes: [Prize] }

extension Member {
    var person: Person { Person(id: id, name: name, memberCode: memberCode) }
    var balances: Balances { Balances(shareCapital: shareCapital, regularSavings: regularSavings, timeDeposit: timeDeposit, rewardPoints: rewardPoints) }
}

extension Loan {
    /// A loan as its borrower gets it: without who reviewed it, how the directors vote and what they note.
    func seen(by me: Member) -> Loan {
        if me.isStaff { return self }
        var loan = self
        (loan.staffReviewedBy, loan.boardVotes) = (nil, [])
        return loan
    }
}

func balanceSheet() throws -> BalanceSheet {
    let members: [Member] = try Store.all(), treasury: Treasury = try Store.get(), box: PettyCash = try Store.get()
    let loans = round2(try Store.all(Loan.self).filter { $0.status == "active" }.reduce(0) { $0 + $1.remainingBalance })
    func total(_ account: Account) -> Double { round2(members.reduce(0) { $0 + $1[account] }) }
    return BalanceSheet(
        cashOnHand: treasury.cashOnHand, pettyCashBalance: box.balance, loansReceivable: loans, totalAssets: round2(treasury.cashOnHand + box.balance + loans),
        shareCapital: total(.shareCapital), regularSavings: total(.regularSavings), timeDeposits: total(.timeDeposit),
        totalMemberEquity: round2(total(.shareCapital) + total(.regularSavings) + total(.timeDeposit)),
        interestEarned: treasury.interestEarned, feesEarned: treasury.feesEarned, storeRevenue: treasury.storeRevenue, dividendsPaid: treasury.dividendsPaid
    )
}
