# monujo
The investment portfolio

Monujo currently uses PostgreSQL 17.

##Install

 1. Run **./install.sh**

##HowTo Import Quotes?

 1. Go to http://stooq.com/db/h/
 2. Download daily quotes in ASCII format
 3. Unzip downloaded file
 4. Run **./scripts/import_quotes.sh** and pass comma separated list of tickers

##HowTo Update Quotes?

 1. Please make sure tickers.conf file is populated
 2. Go to http://stooq.com/db/
 3. Download latest daily quotes
 4. Run **./scripts/update_quotes [path_to_downloaded_file]**

##HowTo Update Latest Quotes Only?

 1. Please make sure tickers.conf file is populated
 2. Go to http://stooq.com/db/
 3. Download latest daily quotes
 4. Run **./scripts/update_latest_quotes [path_to_downloaded_file]**

## Quote provider symbols

Apply `psql -v ON_ERROR_STOP=1 -d YOUR_DATABASE -f db/migrations/002_rename_provider_ticker.sql` to an existing database. The migration renames `ticker_bankier` to `provider_ticker` and preserves existing symbols. For a new instrument, enter the symbol at the **Ticker at quote provider** prompt.

Apply `psql -v ON_ERROR_STOP=1 -d YOUR_DATABASE -f db/migrations/003_remove_retired_quote_sources.sql` to remove ING Turbo, StockWatch (`sw`), and Google from `quotes_source`. Any instrument still assigned to one of these sources must be reassigned before applying the migration.

After migration 003, apply `psql -v ON_ERROR_STOP=1 -d YOUR_DATABASE -f db/migrations/004_remove_stooq_quote_source.sql` to remove Stooq from `quotes_source`. Reassign any instrument still using Stooq before running the migration.

## Daily international quotes from EODHD

1. If your database predates EODHD, also apply `psql -v ON_ERROR_STOP=1 -d YOUR_DATABASE -f db/migrations/001_add_eodhd.sql`.
2. Add `"EODHDAPIKey": "YOUR_TOKEN"` to the existing `monujo/app.json` configuration, or `app.json.<env>` when using `-env`.
3. Assign the `eodhd` quote source to each instrument. Use `provider_ticker` to set its EODHD symbol explicitly. If you have no override for an instrument, Monujo uses its portfolio ticker.

   ```sql
   UPDATE securities
   SET quotes_source = 'eodhd', provider_ticker = NULL
   WHERE ticker = 'AAPL.US';

   UPDATE securities
   SET quotes_source = 'eodhd', provider_ticker = trim(ticker) || '.FOREX'
   WHERE ticker IN ('USDPLN', 'EURPLN');
   ```

   Existing `EODHDInstruments` `Symbol` entries in `app.json` still apply when `provider_ticker` is empty. For unit conversion, set `PriceDivisor` in `EODHDInstruments` by portfolio ticker. Use 100 when EODHD reports the price in pence and your portfolio records it in pounds.

4. Choose **Update Quotes** and select `eodhd`. The importer saves the latest daily OHLC and volume under the existing portfolio ticker. Each instrument uses one API call per update. The free plan allows 20 calls per day.
