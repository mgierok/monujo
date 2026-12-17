# monujo
The investment portfolio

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

## Daily international quotes from EODHD

1. Apply `psql -v ON_ERROR_STOP=1 -d YOUR_DATABASE -f db/migrations/001_add_eodhd.sql` to an existing database. This adds `eodhd` as a valid value for `quotes_source`.
2. Add `"EODHDAPIKey": "YOUR_TOKEN"` to the existing `monujo/app.json` configuration, or `app.json.<env>` when using `-env`.
3. Assign the `eodhd` quote source to each instrument. Monujo uses the existing `ticker` as the EODHD symbol by default.

   ```sql
   UPDATE securities
   SET quotes_source = 'eodhd'
   WHERE ticker = 'AAPL.US';
   ```

   Add optional per-ticker settings in `app.json` when the EODHD symbol differs or the price needs unit conversion. For example, use `PriceDivisor` of 100 when EODHD reports the price in pence and your portfolio records it in pounds.

   ```json
   {
     "EODHDAPIKey": "YOUR_TOKEN",
     "EODHDInstruments": {
       "SAP.DE": { "Symbol": "SAP.XETRA" },
       "VOD.UK": { "Symbol": "VOD.LSE", "PriceDivisor": 100 }
     }
   }
   ```

4. Choose **Update Quotes** and select `eodhd`. The importer saves the latest daily OHLC and volume under the existing portfolio ticker. Each instrument uses one API call per update. The free plan allows 20 calls per day.
