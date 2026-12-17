import Foundation
import LynSwift

extension LoanConfig {
    /// What a loan costs: the same amount each month on what is left to pay ("diminishing"), or interest on all of it for the whole term ("flat").
    func quote(_ principal: Double, months: Int) -> Quote {
        let p = max(0, principal), n = Double(max(1, months)), rate = annualRate / 100
        let fee = round2(p * processingFeePct / 100)
        var monthly = round2(p / n), interest = 0.0
        if interestMethod == "flat" {
            interest = round2(p * rate * n / 12)
            monthly = round2((p + interest) / n)
        } else if rate > 0 {
            let r = rate / 12, factor = pow(1 + r, n)
            monthly = round2(p * r * factor / (factor - 1))
            interest = round2(max(0, monthly * n - p))
        }
        return Quote(
            principal: round2(p), termMonths: max(1, months), processingFee: fee, netProceeds: round2(max(0, p - fee)),
            monthlyPayment: monthly, totalInterest: interest, totalPayable: round2(p + interest)
        )
    }

    func schedule(_ principal: Double, months: Int, from day: String) -> [Installment] {
        let q = quote(principal, months: months), n = q.termMonths
        var left = q.principal
        return (1...n).map { m in
            let interest = interestMethod == "flat" ? round2(q.totalInterest / Double(n)) : round2(left * annualRate / 1200)
            let part = m == n ? left : interestMethod == "flat" ? round2(q.principal / Double(n)) : round2(max(0, q.monthlyPayment - interest))
            left = round2(max(0, left - part))
            return Installment(installment: m, dueDate: addMonths(day, m), principal: round2(part), interest: interest, total: round2(part + interest), endingBalance: left)
        }
    }
}

enum Loans {
    static func apply(_ borrower: Member, _ config: LoanConfig, _ principal: Double, months: Int, purpose: String, coMakers: [Int], product: Product? = nil, downPayment: Double = 0) throws {
        guard config.active else { throw RpcError("\(config.name) isn't offered now.", status: 422) }
        guard principal >= config.minAmount, principal <= config.maxAmount else {
            throw RpcError("Principal must be between \(peso(config.minAmount)) and \(peso(config.maxAmount)).", status: 422)
        }
        guard months >= config.minTerm, months <= config.maxTerm else { throw RpcError("Term must be between \(config.minTerm) and \(config.maxTerm) months.", status: 422) }
        let needed = round2(principal * config.minShareCapitalRatio)
        guard borrower.shareCapital >= needed else { throw RpcError("Requires at least \(peso(needed)) Share Capital (CBU).", status: 422) }
        let ids = Set(coMakers)
        let signers = try Store.all(Member.self).filter { $0.isActive && $0.id != borrower.id && ids.contains($0.id) }
        guard signers.count >= config.requiredCoMakers else { throw RpcError("Select at least \(config.requiredCoMakers) co-maker(s).", status: 422) }

        let q = config.quote(principal, months: months), id = try Store.nextId(Loan.self)
        var loan = Loan(
            id: id, loanNumber: String(format: "LN-2026-%04d", id), memberId: borrower.id, memberName: borrower.name, configId: config.id, configName: config.name,
            isAppliance: config.isAppliance, principal: q.principal, termMonths: months, annualRate: config.annualRate, interestMethod: config.interestMethod,
            processingFee: q.processingFee, netProceeds: q.netProceeds, monthlyPayment: q.monthlyPayment, totalInterest: q.totalInterest,
            totalPayable: q.totalPayable, remainingBalance: q.totalPayable, purpose: purpose.isEmpty ? "Personal financing" : purpose,
            status: signers.isEmpty ? "pending_staff" : "awaiting_comakers", createdAt: now()
        )
        if let product {
            (loan.productId, loan.productName, loan.cashPrice, loan.downPayment) = (product.id, product.name, product.memberPrice, downPayment)
            loan.deliveryStatus = "pending_approval"
        }
        try Store.add(loan)
        for m in signers {
            try Store.add(CoMakerRequest(
                id: Store.nextId(CoMakerRequest.self), loanId: id, loanNumber: loan.loanNumber, borrowerId: borrower.id, borrowerName: borrower.name,
                coMakerId: m.id, coMakerName: m.name, guaranteedAmount: round2(principal / Double(signers.count)), status: "pending", note: "", createdAt: now()
            ))
        }
        try Store.audit(borrower, "LOAN_APPLY", loan.loanNumber, "Applied for \(peso(principal))")
    }

    /// A loan that isn't granted takes the order it would have paid with it.
    static func reject(_ loan: inout Loan) throws {
        loan.status = "rejected"
        guard let id = loan.orderId else { return }
        var order: Order = try Store.find(id)
        order.status = "cancelled"
        try Store.save(order)
    }

    static func disburse(_ loan: inout Loan, by staff: Member) throws {
        guard loan.status == "approved" else { throw RpcError("Loan must be approved before disbursement.", status: 422) }
        let config: LoanConfig = try Store.find(loan.configId)
        var terms = config
        (terms.annualRate, terms.interestMethod) = (loan.annualRate, loan.interestMethod) // (what was agreed, also if the product changed since)
        loan.schedule = terms.schedule(loan.principal, months: loan.termMonths, from: today())
        (loan.status, loan.disbursedAt) = ("active", today())
        let l = loan
        if l.isAppliance {
            loan.deliveryStatus = "approved_for_release"
            try Store.treasury { t in
                t.feesEarned += l.processingFee
                t.storeRevenue += l.cashPrice ?? l.principal
                t.cashOnHand += l.downPayment ?? 0
            }
            if let id = l.orderId {
                var order: Order = try Store.find(id)
                order.status = "ready_for_release"
                try Store.save(order)
            }
        } else {
            var member: Member = try Store.find(l.memberId)
            try Store.post(&member, .regularSavings, l.netProceeds, "loan_disbursement", reference: l.loanNumber, note: "Loan net proceeds disbursed")
            try Store.treasury { t in
                t.feesEarned += l.processingFee
                t.cashOnHand -= l.netProceeds
            }
        }
        try Store.save(loan)
        try Store.audit(staff, "LOAN_DISBURSED", loan.loanNumber)
    }
}

/// How many directors must agree: half of them, and at least two.
func quorum() throws -> Int { max(2, (try Store.all(Member.self).filter { $0.isActive && $0.isDirector }.count + 1) / 2) }

/// A director's vote in a list of votes, in the place of one they cast before; and what that decides.
func cast(_ vote: String, _ note: String, by director: Member, in votes: inout [Vote]) throws -> String? {
    guard ["approve", "reject", "abstain"].contains(vote) else { throw RpcError("A vote is approve, reject or abstain.", status: 422) }
    votes.removeAll { $0.directorId == director.id }
    votes.append(Vote(directorId: director.id, directorName: director.name, vote: vote, note: note))
    let needed = try quorum()
    return ["approve", "reject"].first { v in votes.filter { $0.vote == v }.count >= needed }
}
