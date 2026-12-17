CREATE TABLE coop_state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE members (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    member_no TEXT GENERATED ALWAYS AS (json_extract(payload, '$.memberCode')) VIRTUAL,
    full_name TEXT GENERATED ALWAYS AS (json_extract(payload, '$.name')) VIRTUAL,
    email TEXT GENERATED ALWAYS AS (lower(json_extract(payload, '$.email'))) VIRTUAL,
    status TEXT GENERATED ALWAYS AS (json_extract(payload, '$.status')) VIRTUAL
);
CREATE UNIQUE INDEX idx_members_email ON members (email);
CREATE TABLE savings_txns (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    member_id INTEGER GENERATED ALWAYS AS (json_extract(payload, '$.memberId')) VIRTUAL,
    type TEXT GENERATED ALWAYS AS (json_extract(payload, '$.txnType')) VIRTUAL,
    amount REAL GENERATED ALWAYS AS (json_extract(payload, '$.amount')) VIRTUAL
);
CREATE INDEX idx_txns_member ON savings_txns (member_id);
CREATE TABLE loan_configs (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    code TEXT GENERATED ALWAYS AS (json_extract(payload, '$.code')) VIRTUAL,
    name TEXT GENERATED ALWAYS AS (json_extract(payload, '$.name')) VIRTUAL
);
CREATE TABLE loans (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    loan_no TEXT GENERATED ALWAYS AS (json_extract(payload, '$.loanNumber')) VIRTUAL,
    member_id INTEGER GENERATED ALWAYS AS (json_extract(payload, '$.memberId')) VIRTUAL,
    balance REAL GENERATED ALWAYS AS (json_extract(payload, '$.remainingBalance')) VIRTUAL,
    status TEXT GENERATED ALWAYS AS (json_extract(payload, '$.status')) VIRTUAL
);
CREATE TABLE co_maker_requests (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    loan_id INTEGER GENERATED ALWAYS AS (json_extract(payload, '$.loanId')) VIRTUAL,
    co_maker_id INTEGER GENERATED ALWAYS AS (json_extract(payload, '$.coMakerId')) VIRTUAL,
    status TEXT GENERATED ALWAYS AS (json_extract(payload, '$.status')) VIRTUAL
);
CREATE TABLE store_products (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    sku TEXT GENERATED ALWAYS AS (json_extract(payload, '$.sku')) VIRTUAL,
    name TEXT GENERATED ALWAYS AS (json_extract(payload, '$.name')) VIRTUAL,
    stock INTEGER GENERATED ALWAYS AS (json_extract(payload, '$.stock')) VIRTUAL
);
CREATE TABLE store_orders (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    order_no TEXT GENERATED ALWAYS AS (json_extract(payload, '$.orderNumber')) VIRTUAL,
    member_id INTEGER GENERATED ALWAYS AS (json_extract(payload, '$.memberId')) VIRTUAL,
    status TEXT GENERATED ALWAYS AS (json_extract(payload, '$.status')) VIRTUAL
);
CREATE TABLE petty_cash_vouchers (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    voucher_no TEXT GENERATED ALWAYS AS (json_extract(payload, '$.voucherNumber')) VIRTUAL,
    status TEXT GENERATED ALWAYS AS (json_extract(payload, '$.status')) VIRTUAL
);
CREATE TABLE petty_cash_replenishments (id INTEGER PRIMARY KEY, payload TEXT NOT NULL);
CREATE TABLE board_resolutions (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    resolution_no TEXT GENERATED ALWAYS AS (json_extract(payload, '$.code')) VIRTUAL,
    status TEXT GENERATED ALWAYS AS (json_extract(payload, '$.status')) VIRTUAL
);
CREATE TABLE raffles (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    title TEXT GENERATED ALWAYS AS (json_extract(payload, '$.title')) VIRTUAL,
    status TEXT GENERATED ALWAYS AS (json_extract(payload, '$.status')) VIRTUAL
);
CREATE TABLE audit_logs (
    id INTEGER PRIMARY KEY,
    payload TEXT NOT NULL,
    action TEXT GENERATED ALWAYS AS (json_extract(payload, '$.action')) VIRTUAL,
    target TEXT GENERATED ALWAYS AS (json_extract(payload, '$.target')) VIRTUAL
);
-- down
DROP TABLE audit_logs;
DROP TABLE raffles;
DROP TABLE board_resolutions;
DROP TABLE petty_cash_replenishments;
DROP TABLE petty_cash_vouchers;
DROP TABLE store_orders;
DROP TABLE store_products;
DROP TABLE co_maker_requests;
DROP TABLE loans;
DROP TABLE loan_configs;
DROP TABLE savings_txns;
DROP TABLE members;
DROP TABLE coop_state;
