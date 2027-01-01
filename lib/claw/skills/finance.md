# Skill: GnuCash Read-Only Financial Reporting (`finance`)

Generate monthly cashflow, expense-by-category, and account balance summaries from a read-only SQLite3 GnuCash ledger copy (e.g. `/usr/inferno/finance/books.gnucash`).

> Always treat the GnuCash SQLite file as **READ-ONLY** (never run `INSERT`/`UPDATE`/`DELETE` on GnuCash tables).

## Schema Reference (GnuCash SQLite)
- `accounts(guid, name, account_type, parent_guid)` — types: `ASSET`, `BANK`, `CASH`, `CREDIT`, `LIABILITY`, `INCOME`, `EXPENSE`, `EQUITY`
- `transactions(guid, post_date, description)` — `post_date` is `YYYY-MM-DD HH:MM:SS` or `YYYYMMDD...`
- `splits(guid, tx_guid, account_guid, value_num, value_denom)` — monetary amount = `CAST(value_num AS REAL) / value_denom`

## Common Reports
- Account balances by type:
  ```sh
  sqlite3 -readonly "$GNUCASH_DB" "
  SELECT a.account_type, a.name, ROUND(SUM(CAST(s.value_num AS REAL)/s.value_denom), 2) AS balance
  FROM splits s JOIN accounts a ON a.guid = s.account_guid
  GROUP BY a.guid ORDER BY a.account_type, balance DESC;"
  ```
- Monthly expenses for a given prefix (e.g. `2026-12`):
  ```sh
  sqlite3 -readonly "$GNUCASH_DB" "
  SELECT a.name, ROUND(SUM(CAST(s.value_num AS REAL)/s.value_denom), 2) AS total
  FROM splits s
  JOIN transactions t ON t.guid = s.tx_guid
  JOIN accounts a ON a.guid = s.account_guid
  WHERE a.account_type = 'EXPENSE' AND t.post_date LIKE '2026-12%'
  GROUP BY a.name ORDER BY total DESC;"
  ```
- Search recent transactions:
  ```sh
  sqlite3 -readonly "$GNUCASH_DB" "
  SELECT substr(t.post_date,1,10), t.description, a.name, ROUND(CAST(s.value_num AS REAL)/s.value_denom, 2)
  FROM splits s JOIN transactions t ON t.guid=s.tx_guid JOIN accounts a ON a.guid=s.account_guid
  ORDER BY t.post_date DESC LIMIT 25;"
  ```
