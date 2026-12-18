# Monujo database

A guide for AI agents working with Monujo investment portfolios. The definitions for objects in the `public` schema come from [`db/schema.dump.sql`](../db/schema.dump.sql). The dump contains schema definitions only. The versions `9.4.1` and `9.5.1` in its header record the source database and dump tool versions. The [README](../README.md) lists PostgreSQL 19 as the version used by the project. Application queries are in [`repository.go`](../repository.go).

## Where to start

| What you need | Read from | Filter or key |
| --- | --- | --- |
| A portfolio and its base currency | `portfolios` | `portfolio_id` |
| Buy and sell history | `transactions` | Filter by `portfolio_id` and optionally `ticker`. Order by `date, transaction_id`. |
| Deposits, withdrawals, dividends, and interest | `operations` | Filter by `portfolio_id` and optionally `type`. Order by `date, operation_id`. |
| The lots closed by a sale or a purchase that covers a short position | `disposals` joined to `transactions` twice | `out_transaction_id` and `disposed = true` |
| Open positions and their valuation | `owned_stocks` | Filter by `portfolio_id`. A position is identified within a portfolio by `ticker` and `currency`. |
| A portfolio's cash balance, value, and gains | `portfolios_ext` | `portfolio_id` |
| An instrument and its quote provider symbol | `securities` | `ticker` |
| Historical quotes or the latest price used for valuation | `quotes` or `latest_quotes` | `(ticker, date)` for history, `ticker` for the latest quote |
| A ranking by realized gains across portfolios | `most_profitable` | `ticker` as grouped by the view |

## Tables and relationships

| Object | Primary key | Columns and purpose |
| --- | --- | --- |
| `portfolios` | `portfolio_id` | `name`, `currency` (base currency). Portfolio names can repeat. |
| `transactions` | `transaction_id` | `portfolio_id`, `date`, `ticker`, `price`, `currency`, `shares`, `commision`, `exchange_rate`, `tax` (defaults to `0`), and optional `price_alt`. |
| `operations` | `operation_id` | `portfolio_id`, `date`, `type`, optional `value` and `description`, and `commision` and `tax` (both default to `0`). The portfolio view treats `value` as an amount already in the portfolio's base currency. |
| `disposals` | `(in_transaction_id, out_transaction_id)` | Two references to `transactions`, the signed quantity `disposed_shares`, and the `disposed` flag. |
| `price_adjustments` | `price_adjustment_id` | `transaction_id`, `date`, `adjustment` (a per-unit price adjustment), and `exchange_rate` (defaults to `1` and allows `NULL`). A transaction can have multiple adjustments. |
| `securities` | `ticker` | `short_name`, `full_name`, `market`, `leverage` (defaults to `1`), `quotes_source`, and optional `provider_ticker` (the provider's symbol). |
| `quotes` | `(ticker, date)` | Daily quote history. `open`, `high`, `low`, `close`, `volume`, and `openint` can be `NULL`. |
| `latest_quotes` | `ticker` | Same columns as `quotes`, with one row per ticker. |
| `annual_range` | `year` | `range` has type `daterange` and defines the reporting period for `portfolios_ext.annual_balance`. |

Portfolio, transaction, operation, and adjustment IDs default to values from sequences. Dates use `date`, quantities and amounts use `numeric`, and `volume` and `openint` use `bigint`. Use the schema spelling `commision` in SQL. The calculations below use `transactions.price`.

| Foreign key | `ON UPDATE` | `ON DELETE` |
| --- | --- | --- |
| `transactions.portfolio_id` → `portfolios.portfolio_id` | `CASCADE` | `RESTRICT` |
| `operations.portfolio_id` → `portfolios.portfolio_id` | `NO ACTION` | `NO ACTION` |
| `disposals.in_transaction_id` and `disposals.out_transaction_id` → `transactions.transaction_id` | `CASCADE` | `CASCADE` |
| `price_adjustments.transaction_id` → `transactions.transaction_id` | `CASCADE` | `CASCADE` |

`ticker` is a shared `character(12)` identifier in `securities`, `transactions`, and both quote tables. These joins have no foreign key constraints. A ticker can appear in transactions or quotes without a matching row in `securities`, so valuation queries use `LEFT JOIN` and fall back to a leverage of `1`. Use `trim(ticker)` for display.

| Enum type | Values | Where to look it up |
| --- | --- | --- |
| `currency` | `PLN`, `USD`, `EUR` | `currencies.currency` |
| `financing_operation` | `deposit`, `withdraw`, `dividend`, `bond interest`, `compounding` | `financial_operation_types.type` |
| `quotes_source` | `alphavantage`, `bankier`, `generali`, `eodhd` | The source assigned in `securities.quotes_source` |

## Transactions and FIFO matching

- `shares > 0` means a buy, and `shares < 0` means a sell. Share quantities can be fractional. `price` and `exchange_rate` must be positive, `shares` must be nonzero, and `commision` must be nonnegative. Multiply the price by the transaction's exchange rate to convert from `transactions.currency` to the portfolio currency.
- `transactions_after_insert` runs for each inserted row. When a new transaction has the opposite sign to an open position for the same `(portfolio_id, ticker)`, the trigger matches it against the oldest remaining lots in `date, transaction_id` order. Matching spans all currencies for that portfolio and ticker. Once those lots are exhausted, any unmatched quantity opens a position in the opposite direction.
- Each match creates two `disposals` rows. The row with `disposed = true` points to the lot being closed through `in_transaction_id` and to the new transaction that closed it through `out_transaction_id`. The mirror row has `disposed = false`, the two IDs reversed, and the opposite sign for `disposed_shares`.
- To find what remains of a lot, subtract the sum of **all** `disposals.disposed_shares` for its `in_transaction_id` from `transactions.shares`. Use a sum of `0` when there are no matches. For realized gains, use only rows with `disposed = true`. `disposed_shares` can be negative when closing a short position.
- When importing from scratch, insert transactions chronologically and preserve a consistent order within each day. The `INSERT` trigger considers rows already in the table, including rows with later dates. FIFO matching runs only on `INSERT`. Deleting a transaction cascades to its disposal rows and price adjustments, so check the impact on later lots when editing, deleting, or backdating transactions.
- An ordinary `INSERT` into `transactions` generates `disposals` rows. When restoring a dump that contains data for both tables, check how the triggers are restored to avoid duplicating FIFO matches.

## Quotes, exchange rates, and open positions

- `quotes_before_insert_trigger` deletes the existing row for `(ticker, date)` before insertion. `latest_quotes_before_insert_trigger` deletes the existing row for `ticker` regardless of its date, so an older quote can replace a newer one. The two tables are populated independently. The application writes current quotes through `StoreLatestQuote` in [`repository.go`](../repository.go).
- The dump defines `owned_stocks` with `CREATE TABLE` followed by a `_RETURN` rule that gives it view semantics on reads. Use it to read current positions. The rule calculates the remaining quantity per lot, keeps nonzero lots, and groups them by `(portfolio_id, ticker, currency)`.
- `last_price` comes from `latest_quotes.close`. When `close` is missing, the gain and market value fields fall back to the transaction price of the most recent open lot, ordered by `date DESC, transaction_id DESC`. `last_price` and `last_price_base_currency` can still be `NULL`. The `first(anyelement, integer)` aggregate gathers the requested number of values into an array in the order specified by the call.
- `owned_stocks.exchange_rate` is `1` when the currencies match. Otherwise, it uses `latest_quotes.close` for a ticker formed by appending the portfolio currency to the transaction currency, such as `USDPLN`. When that rate is missing, current valuation fields that require a conversion return `NULL`. Historical cost fields such as `average_price_base_currency` and `investment_base_currency` use transaction exchange rates. When diagnosing missing rates, check `UpdateQuotes` in [`repository.go`](../repository.go). The refresh requests exchange rates into `PLN` and selects instruments registered in `securities`.
- Average prices are weighted by the remaining share quantities. Leverage affects position value and gains. Fields matching `*_adjusted*` incorporate `price_adjustments`. The current rule includes adjustments from all dates and uses `transactions.exchange_rate` for conversion. It joins the adjustment total before grouping disposal rows, so multiple `disposals` rows for one lot can cause the same adjustment total to be counted multiple times. Check the number of matching disposal rows when diagnosing adjusted valuations.

## Portfolio results

- `portfolios_ext.cache_value` is the cash balance. The view reverses the sign of `operations.value` for withdrawals, so a withdrawal recorded as `100` contributes `-100` to the operations total. From that total it subtracts `operations.commision`, the net transaction value, `transactions.commision`, and `transactions.tax`.
- `gain_of_sold_shares` is the realized gain on closed lots in the portfolio's base currency before costs. Each row with `disposed = true` contributes `disposed_shares × leverage × (closing price × closing exchange rate − opening price × opening exchange rate)`. `most_profitable` uses the same formula and aggregates by ticker across portfolios without converting their base currencies to a common currency. For a single portfolio, filter on the opening transaction's `portfolio_id`. Before joining the ranking to instrument metadata, check the regular expressions that transform tickers with the `F` and `INT` prefixes.
- `gain_of_owned_shares` sums `owned_stocks.gain_base_currency`. `estimated_gain` combines realized gains, gains on open positions, dividends, and bond interest. `estimated_gain_costs_inc` also deducts commissions and taxes on transactions, dividends, and bond interest. `estimated_value` adds the value of open positions to the cash component defined in that expression. Fields have their own rules for handling missing data. For example, `cache_value` can be `NULL` when there are no operations, and `estimated_value` applies `COALESCE` separately to the full cash component and the sum of position values.
- `annual_balance` and `month_balance` cover the current year and month, respectively. They select disposals by the date of the transaction referenced by `out_transaction_id`. The annual calculation uses the `annual_range.range` for the current `year`. Proceeds and lot costs use only rows with `disposed = true`. For each period, the view counts the full commission and tax once per distinct transaction ID appearing on either side of the selected disposal rows. A period with no applicable disposals returns `0`. When the annual result is zero, also check whether the year has a row in `annual_range`.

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

## Older schemas

[`db/migrations/`](../db/migrations/) contains changes for older installations. 
