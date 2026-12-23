# BayaniCoop: a cooperative's savings, loans, store and board

A full app in Swift: `.lyns` pages and functions, ordinary Swift files, CSS, SQLite. No JavaScript of its own.

```bash
./bin/lyns serve examples/coop --admin --port 8083   # the first start compiles the app and Lyn-Swift
```

- `/`, `/balances`, `/savings`: balances, a ledger to search and download, deposits, withdrawals, transfers, dividends.
- `/loans`, `/appliances`: a calculator that follows what you type, applications, co-makers, repayments, deliveries.
- `/store`, `/raffles`: a cart paid from savings or in cash, orders to fulfill, tickets and draws.
- `/approvals`, `/board`, `/employees`, `/petty-cash`: who may join, who gets a loan, votes with a quorum, roles and loan products, vouchers.
- `/api/v1/...`: public JSON; in `summary`, the balance sheet is for staff and directors. `/_lyn/studio` and, with `--admin`, `/_lyn/admin`: Lyn Studio and the admin console.

You start signed in as the chair of the board. The dashboard switches to a member, the loan officer, the store clerk, the
treasurer or a director, and each sees and may do other things: the approvals, the board, the petty cash and the audit
trail are for staff and directors only, and so are the names of those who applied and the votes on a loan. Everybody's
password is `coop1234`.

With `LYN_ENV=production` it is no demo: nobody is signed in at first, the switch is gone and `coop1234` opens nothing. `FIRST_PASSWORD` is the password of the
members that a new database starts with: without it the app doesn't start.
`DEMO_LOGIN=on` lets visitors use the demo's accounts all the same: for a public demo with nothing real in it.

## Where things are

| | |
| --- | --- |
| `ui/pages` | Sign-in, application, and `portal/`: the members' pages with a layout of their own |
| `ui/actions` | What the pages load, and what they can change: each function checks who asks, then changes all of it or nothing |
| `ui/api/v1.lyns` | The public endpoints, and the ledger as CSV |
| `ui/components` | Notices, badges, the repayment schedule |
| `app/models.swift`, `store.swift` | The rows of the tables (typed, kept as JSON), and how they are read and saved |
| `app/views.swift` | What each page gets to see: never a whole member |
| `app/loans.swift`, `accounts.swift` | Quotes, schedules and a loan's way to its money; sessions and roles |
| `app/bootstrap.swift`, `seed.swift` | What runs before the first request: migrations, the demo's data, accounts |
| `database/migrations` | The tables. The database is `database/app.sqlite`, or what `DB_DSN` in `.env` says |
