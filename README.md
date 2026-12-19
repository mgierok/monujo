# Monujo

Monujo is an interactive command-line app for tracking investment portfolios. It records trades and cash movements, updates market quotes, and shows portfolio value and performance.

## Requirements

- Go 1.26.0 or later to run from source.
- A running PostgreSQL 19 database with the Monujo schema and a user that can read and write portfolio data. [Schema dump](db/schema.dump.sql) · [Database guide](docs/DATABASE.md)

## Run locally

Create three JSON files in `$XDG_CONFIG_HOME/monujo`, or in `~/.config/monujo` if `XDG_CONFIG_HOME` is unset.

In `db.json`, set your PostgreSQL connection details.

```json
{
  "Host": "127.0.0.1",
  "Port": "5432",
  "User": "monujo",
  "Password": "your-password",
  "Dbname": "monujo"
}
```

Create `sys.json` with `{}`. Set up `app.json` as described below, or use `{}` for a basic setup.

Start the app from the repository root.

```sh
go run ./cmd/monujo
```

For a new database, add at least one row to `public.portfolios` before recording trades or cash movements.

## Database dumps

Set `Pgdump` in `sys.json` to the path to the `pg_dump` executable, or to `pg_dump` if it is available on your `PATH`.

Export the database data and schema to separate SQL files named with the current date.

```sh
go run ./cmd/monujo -dump data -file "monujo-data-$(date +%Y-%m-%d).sql"
go run ./cmd/monujo -dump schema -file "monujo-schema-$(date +%Y-%m-%d).sql"
```

After database schema changes have been applied and approved, refresh the tracked schema dump.

```sh
(
  dump_file=$(mktemp db/schema.dump.sql.XXXXXX) || exit 1
  trap 'rm -f "$dump_file"' EXIT
  go run ./cmd/monujo -dump schema -file "$dump_file" &&
    grep -Fxq -- '-- PostgreSQL database dump complete' "$dump_file" &&
    mv "$dump_file" db/schema.dump.sql
)
```

## Quote provider keys

In `app.json`, set `Alphavantagekey` for Alpha Vantage or `EODHDAPIKey` for EODHD. Include the key for each API provider you use. Bankier and Generali use public quote pages and work with an empty `app.json` object (`{}`).

```json
{
  "Alphavantagekey": "your-alpha-vantage-key",
  "EODHDAPIKey": "your-eodhd-key"
}
```

Set the provider in `securities.quotes_source` for instruments with automatic quote imports, then choose **Update Quotes** in the app. Leave the source `NULL` for instruments without an importer.
