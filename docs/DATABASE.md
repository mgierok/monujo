# Monujo database

A guide for AI agents working with Monujo investment portfolios. The database uses PostgreSQL 19.0 and includes the `btree_gin`, `btree_gist`, `citext`, and `cube` extensions. [`db/schema.dump.sql`](../db/schema.dump.sql) contains the last exported schema definitions. Application queries are in [`repository.go`](../repository.go).

## Where to start

| What you need | Read from | Filter or key |
| --- | --- | --- |
| A portfolio, its base currency, and funding mode | `portfolios` | `portfolio_id` |
| Buy and sell history | `transactions` | Filter by `portfolio_id` and optionally `ticker`. Order by `date, transaction_id`. |
| Deposits, withdrawals, dividends, and interest | `operations` | Filter by `portfolio_id` and optionally `type`. Order by `date, operation_id`. |
| The lots closed by a sale or a purchase that covers a short position | `disposals` joined to `transactions` twice | `out_transaction_id` and `disposed = true` |
| Open positions and their valuation | `owned_stocks` | Filter by `portfolio_id`. A position is identified within a portfolio by `ticker` and `currency`. |
| A portfolio's cash balance, value, and gains | `portfolios_ext` | `portfolio_id` |
| An instrument and its quote provider symbol | `securities` | `ticker` |
| Historical quotes or the latest price used for valuation | `quotes` or `latest_quotes` | `(ticker, date)` for history, `ticker` for the latest quote |

## Tables and relationships

| Object | Primary key | Columns and purpose |
| --- | --- | --- |
| `portfolios` | `portfolio_id` | `name`, `currency` (base currency), `automatic_funding` (boolean, defaults to `false`). Portfolio names can repeat. |
| `transactions` | `transaction_id` | `portfolio_id`, `date`, `ticker`, `price`, `currency`, `shares`, `commision`, `exchange_rate`, `leverage` (copied from the instrument), and optional `price_alt`. |
| `operations` | `operation_id` | `portfolio_id`, `date`, `type`, `value` (required, nonnegative and finite), optional `description`, `commision` (defaults to `0`), and optional unique `transaction_id` linking an automatic cash movement to its trade. The portfolio view treats `value` as an amount already in the portfolio's base currency. |
| `price_adjustments` | `price_adjustment_id` | `transaction_id`, `transaction_date` (copied from the transaction), `date`, `adjustment` (a per-unit price adjustment), and `exchange_rate` (positive and finite when specified, defaults to `1` and allows `NULL`). A transaction can have multiple adjustments. |
| `securities` | `ticker` | `short_name`, `full_name`, `market`, `leverage` (defaults to `1`), optional `quotes_source`, and optional `provider_ticker` (the provider's symbol). |
| `quotes` | `(ticker, date)` | Daily quote history. `open`, `high`, `low`, `close`, `volume`, and `openint` can be `NULL`. |
| `latest_quotes` | `ticker` | Same columns as `quotes`, with one row per ticker. |
| `annual_range` | `year` | `range` has type `daterange` and defines the reporting period for `portfolios_ext.annual_balance`. |

Portfolio, transaction, operation, and adjustment IDs default to values from sequences. Dates use `date`, quantities and amounts use `numeric`, and `volume` and `openint` use `bigint`. Use the schema spelling `commision` in SQL. The calculations below use `transactions.price`.

| Foreign key | `ON UPDATE` | `ON DELETE` |
| --- | --- | --- |
| `transactions.portfolio_id` → `portfolios.portfolio_id` | `CASCADE` | `RESTRICT` |
| `operations.portfolio_id` → `portfolios.portfolio_id` | `NO ACTION` | `NO ACTION` |
| `operations.transaction_id` → `transactions.transaction_id` | `CASCADE` | `CASCADE` |
| `price_adjustments.(transaction_id, transaction_date)` → `transactions.(transaction_id, date)` | `CASCADE` | `CASCADE` |
| `transactions.(ticker, leverage)` → `securities.(ticker, leverage)` | `RESTRICT` | `RESTRICT` |
| `quotes.ticker` → `securities.ticker` | `RESTRICT` | `RESTRICT` |
| `latest_quotes.ticker` → `securities.ticker` | `RESTRICT` | `RESTRICT` |

`ticker` is a shared `character(12)` identifier in `securities`, `transactions`, and both quote tables. Every transaction and quote references a registered instrument, and ticker identifiers must be nonempty after trimming spaces. Register instruments before importing transactions or quotes, and retain their metadata while any associated history exists. When details are unavailable, use the trimmed ticker for the names, `UNKNOWN` for the market, leverage `1`, and `NULL` for `quotes_source` and `provider_ticker`. The application registers a new ticker before storing its first transaction and offers these defaults. Use `trim(ticker)` for display.

Indexes on `transactions(portfolio_id, date, transaction_id)`, `transactions(ticker, portfolio_id, date, transaction_id)`, `operations(portfolio_id, date, operation_id)`, and `price_adjustments(transaction_id, date)` support history queries and foreign key lookups.

| Enum type | Values | Where to look it up |
| --- | --- | --- |
| `currency` | `PLN`, `USD`, `EUR` | `currencies.currency` |
| `financing_operation` | `deposit`, `withdraw`, `dividend`, `bond interest`, `compounding` | `financial_operation_types.type` |
| `quotes_source` | `alphavantage`, `bankier`, `generali`, `eodhd` | The source assigned in `securities.quotes_source` |

## Transactions and FIFO matching

- `shares > 0` means a buy, and `shares < 0` means a sell. Share quantities can be fractional. `price` and `exchange_rate` must be positive, `shares` must be nonzero, and `commision` must be nonnegative. Multiply the price by the transaction's exchange rate to convert from `transactions.currency` to the portfolio currency.
- `securities.leverage` is a positive, finite multiplier and must remain fixed while the instrument has transactions, including closed positions. The `transactions_set_leverage` trigger calls `set_transaction_leverage()` to copy the registered instrument's multiplier into `transactions.leverage` on insert or ticker update. The composite foreign key enforces equality of both values and prevents changes to a referenced security's leverage. Omit the copied leverage when inserting trades.
- `disposals` is a read-only view over `transactions`. It computes FIFO separately for each `(portfolio_id, ticker)`, across all currencies, in `date, transaction_id` order. It builds cumulative quantity ranges for buys and sells and matches their overlapping quantities. The earlier transaction opens the lot and the later one closes it. Any unmatched quantity remains open, including when a transaction reverses the direction of a position.
- Each match produces two `disposals` rows, identified by `(in_transaction_id, out_transaction_id)`. The row with `disposed = true` points to the lot being closed through `in_transaction_id` and to the transaction that closed it through `out_transaction_id`. The mirror row has `disposed = false`, the two IDs reversed, and the opposite sign for `disposed_shares`.
- To find what remains of a lot, subtract the sum of **all** `disposals.disposed_shares` for its `in_transaction_id` from `transactions.shares`. Use a sum of `0` when there are no matches. For realized gains, use only rows with `disposed = true`. `disposed_shares` can be negative when closing a short position.
- Inserts, updates, deletes, backdated trades, and multi-row imports are reflected automatically in the view using the transaction snapshot of the query. Preserve transaction IDs and dates when restoring history, because the ID determines the order within each day. Deleting a transaction cascades to its price adjustments. Historical results depend on the recorded transaction dates, so verify date corrections against source documents.

## Portfolio funding

- `portfolios.automatic_funding` is `false` for manually funded portfolios and `true` for automatically funded portfolios. The application displays the funding mode in portfolio selection and portfolio results. Users can record independent financial operations in either mode.
- The `transactions_sync_funding` trigger calls `sync_transaction_funding()` after a transaction is inserted or updated. For a new trade in an automatically funded portfolio, it creates one linked financial operation on the transaction date. Its signed amount in the portfolio currency is `shares × price × exchange_rate × leverage + commision`, using the registered instrument's leverage. A positive amount is a deposit funding the trade, and a negative amount is a withdrawal of the net proceeds. A sale whose costs exceed its proceeds requires a deposit for the shortfall.
- The linked operation's `value` is the absolute amount, with full numeric precision, and its own `commision` is zero because the transaction's commission is already included. The unique `operations.transaction_id` allows one funding operation per transaction. The cash balance uses the stored operation amounts. A historical linked movement can differ from the funding formula until the corresponding transaction is updated.
- All financial operation amounts must be nonnegative and finite. Zero is allowed, and the operation type determines how the amount contributes to the cash balance.
- Updates to a linked transaction synchronize its funding operation, and deleting the transaction cascades to the linked operation. The application displays the associated transaction ID and permits removal of linked operations through their transaction. Independent manual operations have a null `transaction_id`.
- Changing the funding flag controls new trades. Existing linked operations follow their transactions, while existing manual trade history retains its recorded cash movements. When moving a trade to another portfolio, the destination's funding mode determines whether to create, move, or remove its linked operation.
- For a data-only restore into an existing schema, restore securities before their transactions and quotes. Disable `transactions_sync_funding` while restoring transactions and their stored funding operations, then re-enable it so the restored operation IDs and links are preserved.

## Quotes, exchange rates, and open positions

- A null `securities.quotes_source` means the instrument has no configured automatic quote importer. `Sources` and `UpdateQuotes` in [`repository.go`](../repository.go) exclude null sources from quote refreshes. Instruments with no source can retain historical quotes and accept manual quote upserts.
- The quote tables are populated independently and use their primary keys for atomic upserts. Write historical quotes with `INSERT ... ON CONFLICT (ticker, date) DO UPDATE` and latest quotes with `INSERT ... ON CONFLICT (ticker) DO UPDATE ... WHERE EXCLUDED.date >= latest_quotes.date`. The latter accepts corrections for the same date and skips older quotes, including during concurrent refreshes. Both upserts replace all quote data when a record is accepted. Plain inserts and direct CSV copies into either table require unique keys.
- The application writes current quotes through `StoreLatestQuote` in [`repository.go`](../repository.go). It returns an empty ticker without an error when the incoming quote is older than the stored quote, and the refresh reports that it was skipped.
- The `owned_stocks` view calculates the remaining quantity per lot, keeps nonzero lots, and groups them by `(portfolio_id, ticker, currency)`. Use it to read current positions.
- `last_price` comes from `latest_quotes.close`. When `close` is missing, the gain and market value fields fall back to the transaction price of the most recent open lot, ordered by `date DESC, transaction_id DESC`. `last_price` and `last_price_base_currency` can still be `NULL`. The `first(anyelement, integer)` aggregate gathers the requested number of values into an array in the order specified by the call.
- `owned_stocks.exchange_rate` is `1` when the currencies match. Otherwise, it uses `latest_quotes.close` for a ticker formed by appending the portfolio currency to the transaction currency, such as `USDPLN`. When that rate is missing, current valuation fields that require a conversion return `NULL`. Historical cost fields such as `average_price_base_currency` and `investment_base_currency` use transaction exchange rates. When diagnosing missing rates, check `UpdateQuotes` in [`repository.go`](../repository.go). The refresh requests exchange rates into `PLN` and selects instruments registered in `securities`.
- Average prices are weighted by the remaining share quantities. Leverage affects position value and gains. Fields matching `*_adjusted*` incorporate `price_adjustments`. The view aggregates disposal quantities and adjustments separately by transaction, then joins the totals to calculate each remaining lot's adjusted cost. It includes adjustments dated on or before `CURRENT_DATE`.
- `price_adjustments.date` must be on or after the date of the associated transaction. The `price_adjustments_set_transaction_date` trigger calls `set_price_adjustment_transaction_date()` to populate `transaction_date` when an adjustment is inserted or its transaction ID changes. Omit the copied date when inserting adjustments. A transaction date change cascades to `transaction_date`, and the date check rejects the change if it would make any existing adjustment earlier than the transaction. Adjustments after a position is closed are allowed.
- The adjusted unit price is the original transaction price minus the sum of its adjustments. In the portfolio currency, the adjusted unit price is the original price multiplied by the transaction exchange rate minus the sum of each adjustment multiplied by its own exchange rate. An adjustment with a null exchange rate uses the original transaction's exchange rate. Use the actual conversion multiplier for foreign-currency adjustments, which may be derived from the recorded cash receipt. A stored rate of `1` applies without conversion. The adjusted gain percentage returns `NULL` when the corresponding adjusted expenditure is zero.

## Portfolio results

- `portfolios_ext.cache_value` is the cash balance. The view reverses the sign of `operations.value` for withdrawals, so a withdrawal recorded as `100` contributes `-100` to the operations total. From that total it subtracts `operations.commision`, the net transaction value, and `transactions.commision`. The view calculates that balance once for both cash and portfolio value and rounds the completed balance to two decimal places. Missing transaction or operation totals contribute zero. A portfolio with no transactions and no operations has a zero balance. The balance assumes that all relevant cash movements are recorded in `operations`.
- `gain_of_sold_shares` is the realized gain on closed lots in the portfolio's base currency before costs. Each row with `disposed = true` contributes `disposed_shares × leverage × (closing price × closing exchange rate − opening price × opening exchange rate)`. For a single portfolio, filter on the opening transaction's `portfolio_id`.
- `gain_of_owned_shares` sums `owned_stocks.gain_base_currency`. `estimated_gain` combines realized gains, gains on open positions, and income from operations of type `dividend`, `bond interest`, and `compounding` (capitalized interest). Deposits and withdrawals are external cash movements. `estimated_gain_costs_inc` also deducts all transaction and financial operation commissions, including those on deposits and withdrawals. Missing totals contribute zero, so a portfolio without transactions can still report income or costs. Use `operations.value` for the recorded amount before any separately recorded commission. `estimated_value` adds the sum of open position market values to `cache_value`. A portfolio with cash and no open positions has an estimated value equal to its cash balance. Individual position values remain available in `owned_stocks.market_value_base_currency`. Missing exchange rates can still cause incomplete position valuations.
- `annual_balance` and `month_balance` cover the current year and calendar month, respectively. The annual calculation uses the `annual_range.range` for the current `year`. Both results use only FIFO matches with `disposed = true` and select them by the closing transaction's date (`out_transaction_id`). Each match deducts `abs(disposed_shares) × commision / abs(shares)` for each of the opening and closing transactions, using their respective commission and original quantity. This applies to partial closures, short positions, and trades that reverse a position. The result is rounded to two decimal places after summing the net gains of the selected matches. A period with no applicable disposals returns `0`. When the annual result is zero, also check whether the year has a row in `annual_range`.
- Annual reporting periods follow the scheduled settlement dates of GPW equities. Store each period as a half-open date range `[start, end)`, with the upper bound set to the calendar day after the last trade date whose scheduled settlement falls in the reporting year. Its lower bound equals the previous year's upper bound, so consecutive periods cover all dates without overlapping. Establish the next year's period before the end of the current year using the GPW trading calendar and the KDPW settlement schedule. The settlement cycle is T+2 through 2026, with a transition to T+1 scheduled for 11 October 2027. Under the published schedules, the last qualifying GPW trade dates for 2026 and 2027 are 28 December and 29 December, respectively. The 2027 range is `[2026-12-29,2027-12-30)`. Recheck future cutoffs if the settlement schedule changes.
- The same `annual_range` applies to every portfolio, including instruments traded on other markets or using different settlement cycles. This makes the annual balance a GPW-based estimate for those instruments. The annual view selects the reporting period by the current calendar year, so late-December trades assigned to the next period contribute to the displayed annual balance starting on 1 January.

## Diagnostic queries

`$1` is a `portfolio_id` parameter bound by the SQL client. For a manual query, substitute a known ID from `public.portfolios`.

### Transaction history and remaining quantity per lot

```sql
SELECT t.transaction_id, t.date, trim(t.ticker) AS ticker,
       t.currency, t.shares, t.price, t.exchange_rate,
       t.shares - COALESCE(d.shares, 0) AS remaining_shares
FROM public.transactions AS t
LEFT JOIN (
    SELECT in_transaction_id, sum(disposed_shares) AS shares
    FROM public.disposals
    GROUP BY in_transaction_id
) AS d ON d.in_transaction_id = t.transaction_id
WHERE t.portfolio_id = $1
ORDER BY t.date, t.transaction_id;
```

### FIFO matches contributing to realized gains

```sql
SELECT tin.transaction_id AS opening_id, tout.transaction_id AS closing_id,
       tin.date AS opening_date, tout.date AS closing_date,
       trim(tin.ticker) AS ticker, d.disposed_shares,
       d.disposed_shares * COALESCE(s.leverage, 1)
           * (tout.price * tout.exchange_rate - tin.price * tin.exchange_rate)
           AS realized_gain_before_costs
FROM public.disposals AS d
JOIN public.transactions AS tin ON tin.transaction_id = d.in_transaction_id
JOIN public.transactions AS tout ON tout.transaction_id = d.out_transaction_id
LEFT JOIN public.securities AS s ON s.ticker = tin.ticker
WHERE tin.portfolio_id = $1 AND d.disposed
ORDER BY tout.date, tout.transaction_id, tin.date, tin.transaction_id;
```

### Open positions and missing quotes or exchange rates

```sql
SELECT trim(o.ticker) AS ticker, o.shares, o.currency,
       p.currency AS base_currency, q.date AS quote_date,
       o.last_price, o.exchange_rate, o.market_value_base_currency
FROM public.owned_stocks AS o
JOIN public.portfolios AS p ON p.portfolio_id = o.portfolio_id
LEFT JOIN public.latest_quotes AS q ON q.ticker = o.ticker
WHERE o.portfolio_id = $1
ORDER BY o.ticker, o.currency;
```
