import LynSwift

/// Runs once, before the first request.
func bootstrap(_ app: LynApp) throws {
    try Migrator.migrate(directory: "database/migrations")
    try seedIfEmpty()
    configureAuth()

    // live() pages follow the tables they read; this says who may listen
    for table in [
        "coop_state", "members", "savings_txns", "loan_configs", "loans", "co_maker_requests", "store_products", "store_orders",
        "petty_cash_vouchers", "petty_cash_replenishments", "board_resolutions", "raffles", "audit_logs"
    ] {
        Live.channel(table) { user, _ in user?["status"]?.stringValue == "active" }
    }

    // Three of the public endpoints in ui/api/v1.lyns are panels in the admin console too
    Admin.group("Cooperative", icon: "dashboard", order: 1, description: "BayaniCoop treasury summary, loan products, and store inventory.")
    func panel(_ path: String, _ fn: String, _ type: AdminRendererType, _ title: String, _ order: Int, _ columns: [String] = []) {
        Admin.registerEndpoint(id: "endpoint:GET:\(path)", method: "GET", path: path, fn: fn, spec: AdminSpec(group: "Cooperative", type: type, title: title, order: order, columns: columns), isPublic: true)
    }
    panel("/api/v1/summary", "coop_summary", .stats, "BayaniCoop Summary", 1)
    panel("/api/v1/loan-configs", "coop_loan_configs", .table, "Loan Products", 2, ["code", "name", "annualRate", "interestMethod", "maxAmount"])
    panel("/api/v1/store/products", "coop_store_products", .table, "Coop Mart Inventory", 3, ["sku", "name", "category", "memberPrice", "stock"])
}
