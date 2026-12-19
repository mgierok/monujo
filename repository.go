package monujo

import (
	"database/sql"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/jmoiron/sqlx"
	"github.com/mgierok/monujo/internal/quoteproviders"
)

type Repository struct {
	db     *sqlx.DB
	config Config
}

func NewRepository(db *sqlx.DB, c Config) (*Repository, error) {
	return &Repository{
		db:     db,
		config: c,
	}, nil
}

type Currency struct {
	Symbol string `db:"currency"`
}

type Currencies []Currency

func (currencies *Currencies) CurrencyPairs(base string) []string {
	pairs := make([]string, 0, len(*currencies))
	for _, c := range *currencies {
		if c.Symbol == base {
			continue
		}
		pairs = append(pairs, fmt.Sprintf("%-12s", c.Symbol+base))
	}

	return pairs
}

func (r *Repository) Currencies() (Currencies, error) {
	currencies := Currencies{}
	err := r.db.Select(&currencies, "SELECT currency FROM currencies ORDER BY currency ASC")
	return currencies, err
}

type Operation struct {
	OperationId   int64         `db:"operation_id"`
	PortfolioId   int64         `db:"portfolio_id"`
	TransactionId sql.NullInt64 `db:"transaction_id"`
	Date          time.Time     `db:"date"`
	Type          string        `db:"type"`
	Value         float64       `db:"value"`
	Description   string        `db:"description"`
	Commision     float64       `db:"commision"`
}

type Operations []Operation

func (r *Repository) StoreOperation(operation Operation) (int64, error) {
	stmt, err := r.db.PrepareNamed(`
		INSERT INTO operations (portfolio_id, date, type, value, description, commision)
		VALUES (:portfolio_id, :date, :type, :value, :description, :commision)
		RETURNING operation_id
	`)

	var operationId int64
	if nil == err {
		err = stmt.Get(&operationId, operation)
	}

	return operationId, err
}

func (r *Repository) PortfolioOperations(portfolio Portfolio) (Operations, error) {
	operations := Operations{}
	err := r.db.Select(&operations,
		`SELECT
		operation_id,
		portfolio_id,
		transaction_id,
		date,
		type,
		value,
		COALESCE(description, '') AS description,
		commision
	FROM operations
	WHERE portfolio_id = $1
	ORDER BY
		date ASC,
		operation_id ASC
	`,
		portfolio.PortfolioId)
	return operations, err
}

func (r *Repository) DeleteOperation(operation Operation) error {
	result, err := r.db.Exec("DELETE FROM operations WHERE portfolio_id = $1 AND operation_id = $2 AND transaction_id IS NULL", operation.PortfolioId, operation.OperationId)
	if err != nil {
		return err
	}
	deleted, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if deleted == 0 {
		return fmt.Errorf("operation %d is linked to a transaction or no longer exists", operation.OperationId)
	}
	return nil
}

type OperationType struct {
	Type string `db:"type"`
}

type OperationTypes []OperationType

type FinancialOperationType struct {
	OperationType
}

type FinancialOperationTypes []FinancialOperationType

func (r *Repository) FinancialOperationTypes() (FinancialOperationTypes, error) {
	types := FinancialOperationTypes{}
	err := r.db.Select(&types, "SELECT type FROM financial_operation_types ORDER BY type ASC")
	return types, err
}

type Portfolio struct {
	PortfolioId      int64  `db:"portfolio_id"`
	Name             string `db:"name"`
	Currency         string `db:"currency"`
	AutomaticFunding bool   `db:"automatic_funding"`
}

type Portfolios []Portfolio

func (p Portfolio) FundingType() string {
	if p.AutomaticFunding {
		return "Automatic"
	}
	return "Manual"
}

type PortfolioExt struct {
	Portfolio
	CacheValue            sql.NullFloat64 `db:"cache_value"`
	GainOfSoldShares      sql.NullFloat64 `db:"gain_of_sold_shares"`
	Commision             sql.NullFloat64 `db:"commision"`
	GainOfOwnedShares     sql.NullFloat64 `db:"gain_of_owned_shares"`
	EstimatedGain         sql.NullFloat64 `db:"estimated_gain"`
	EstimatedGainCostsInc sql.NullFloat64 `db:"estimated_gain_costs_inc"`
	EstimatedValue        sql.NullFloat64 `db:"estimated_value"`
	AnnualBalance         float64         `db:"annual_balance"`
	MonthBalance          float64         `db:"month_balance"`
}

type PortfoliosExt []PortfolioExt

func (r *Repository) PortfoliosExt() (PortfoliosExt, error) {
	portfolios := PortfoliosExt{}
	err := r.db.Select(&portfolios, `SELECT e.portfolio_id, e.name, e.currency, p.automatic_funding,
		e.cache_value, e.gain_of_sold_shares, e.commision, e.gain_of_owned_shares,
		e.estimated_gain, e.estimated_gain_costs_inc, e.estimated_value, e.annual_balance, e.month_balance
		FROM portfolios_ext e JOIN portfolios p ON p.portfolio_id = e.portfolio_id
		ORDER BY e.portfolio_id`)
	return portfolios, err
}

func (r *Repository) Portfolios() (Portfolios, error) {
	portfolios := Portfolios{}
	err := r.db.Select(&portfolios, "SELECT portfolio_id, name, currency, automatic_funding FROM portfolios ORDER BY portfolio_id ASC")
	return portfolios, err
}

type Quote quoteproviders.Quote

type Quotes []Quote

// StoreLatestQuote returns an empty ticker without an error if the quote is older than the stored one.
func (r *Repository) StoreLatestQuote(quote Quote) (string, error) {
	stmt, err := r.db.PrepareNamed(`
		INSERT INTO public.latest_quotes (ticker, date, open, high, low, close, volume, openint)
		VALUES (:ticker, :date, :open, :high, :low, :close, :volume, :openint)
		ON CONFLICT (ticker) DO UPDATE SET
			date = EXCLUDED.date,
			open = EXCLUDED.open,
			high = EXCLUDED.high,
			low = EXCLUDED.low,
			close = EXCLUDED.close,
			volume = EXCLUDED.volume,
			openint = EXCLUDED.openint
		WHERE EXCLUDED.date >= latest_quotes.date
		RETURNING ticker
	`)
	if err != nil {
		return "", err
	}
	defer stmt.Close()

	var t string
	err = stmt.Get(&t, quote)
	if err == sql.ErrNoRows {
		// A newer quote is already stored.
		return "", nil
	}

	return t, err
}

type Security struct {
	Ticker         string         `db:"ticker"`
	ShortName      string         `db:"short_name"`
	FullName       string         `db:"full_name"`
	Market         string         `db:"market"`
	Leverage       float64        `db:"leverage"`
	QuotesSource   sql.NullString `db:"quotes_source"`
	ProviderTicker sql.NullString `db:"provider_ticker"`
}

type Securities []Security

func (r *Repository) SecurityExists(ticker string) (bool, error) {
	var exists bool
	err := r.db.Get(
		&exists,
		`SELECT
			COUNT(1)
		FROM securities
		WHERE ticker = $1
		`,
		ticker,
	)
	return exists, err
}

func (r *Repository) Securities(tickers []string) (Securities, error) {
	s := Securities{}
	var query string
	var err error

	if len(tickers) > 0 {
		var args []interface{}
		query, args, err = sqlx.In(
			`SELECT
				ticker,
				short_name,
				full_name,
				market,
				leverage,
				quotes_source,
				provider_ticker
			FROM securities
			WHERE ticker IN (?)
			`,
			tickers,
		)
		query = r.db.Rebind(query)
		err = r.db.Select(&s, query, args...)
	} else {
		query =
			`SELECT
				ticker,
				short_name,
				full_name,
				market,
				leverage,
				quotes_source,
				provider_ticker
			FROM securities`
		err = r.db.Select(&s, query)
	}

	return s, err
}

func (r *Repository) StoreSecurity(s Security) (string, error) {
	stmt, err := r.db.PrepareNamed(`
		INSERT INTO securities (ticker, short_name, full_name, market, leverage, quotes_source, provider_ticker)
		VALUES (:ticker, :short_name, :full_name, :market, :leverage, :quotes_source, :provider_ticker)
		RETURNING ticker
	`)

	var t string
	if nil == err {
		err = stmt.Get(&t, s)
	}

	return t, err
}

type Source struct {
	Name string `db:"name"`
}

type (
	Alphavantage Source
	Bankier      Source
	Generali     Source
)

type Sources []Source

func (s Source) Update(securities Securities, quotes chan Quote, wg *sync.WaitGroup, config appConf) {
	defer wg.Done()
	instruments := make([]quoteproviders.Instrument, len(securities))
	for i, security := range securities {
		instruments[i] = quoteproviders.Instrument{
			Ticker:         security.Ticker,
			ProviderTicker: security.ProviderTicker,
		}
	}
	quoteproviders.Update(s.Name, instruments, quoteproviders.Config(config), func(quote quoteproviders.Quote) {
		quotes <- Quote(quote)
	})
}

func (r *Repository) Sources() (Sources, error) {
	s := Sources{}
	err := r.db.Select(&s,
		`SELECT
			DISTINCT quotes_source AS name
			FROM securities
			WHERE quotes_source IS NOT NULL
			ORDER BY quotes_source
			`)
	return s, err
}

func (r *Repository) UpdateQuotes(sources Sources) (chan Quote, error) {
	quotes := make(chan Quote)

	ownedStocks, err := r.OwnedStocks()
	if err != nil {
		return quotes, err
	}
	currencies, err := r.Currencies()
	if err != nil {
		return quotes, err
	}

	var importMap = make(map[string]Securities)
	tickers := ownedStocks.DistinctTickers()
	tickers = append(tickers, currencies.CurrencyPairs("PLN")...)

	securities, err := r.Securities(tickers)
	if err != nil {
		return quotes, err
	}

	for _, t := range tickers {
		for _, s := range securities {
			if s.Ticker == t && s.QuotesSource.Valid {
				importMap[s.QuotesSource.String] = append(importMap[s.QuotesSource.String], s)
			}
		}
	}

	var wg sync.WaitGroup
	for _, source := range sources {
		securities := importMap[source.Name]
		if len(securities) > 0 {
			wg.Add(1)
			go source.Update(securities, quotes, &wg, r.config.App())
		}
	}

	go func() {
		wg.Wait()
		close(quotes)
	}()

	return quotes, nil
}

type Stock struct {
	Ticker    string          `db:"ticker"`
	ShortName sql.NullString  `db:"short_name"`
	LastPrice sql.NullFloat64 `db:"last_price"`
	Currency  string          `db:"currency"`
}

type OwnedStock struct {
	Stock
	PortfolioId                        int64           `db:"portfolio_id"`
	PortfolioName                      string          `db:"portfolio_name"`
	Shares                             float64         `db:"shares"`
	ExchangeRate                       sql.NullFloat64 `db:"exchange_rate"`
	LastPriceBaseCurrency              sql.NullFloat64 `db:"last_price_base_currency"`
	AveragePrice                       float64         `db:"average_price"`
	AveragePriceBaseCurrency           float64         `db:"average_price_base_currency"`
	InvestmentBaseCurrency             sql.NullFloat64 `db:"investment_base_currency"`
	MarketValueBaseCurrency            sql.NullFloat64 `db:"market_value_base_currency"`
	Gain                               sql.NullFloat64 `db:"gain"`
	PercentageGain                     sql.NullFloat64 `db:"percentage_gain"`
	GainBaseCurrency                   sql.NullFloat64 `db:"gain_base_currency"`
	PercentageGainBaseCurrency         sql.NullFloat64 `db:"percentage_gain_base_currency"`
	AveragePriceAdjusted               float64         `db:"average_price_adjusted"`
	GainAdjusted                       sql.NullFloat64 `db:"gain_adjusted"`
	PercentageGainAdjusted             sql.NullFloat64 `db:"percentage_gain_adjusted"`
	GainAdjustedBaseCurrency           sql.NullFloat64 `db:"gain_adjusted_base_currency"`
	PercentageGainAdjustedBaseCurrency sql.NullFloat64 `db:"percentage_gain_adjusted_base_currency"`
}

type OwnedStocks []OwnedStock

func (stock *Stock) DisplayName() string {
	if stock.ShortName.Valid {
		return fmt.Sprintf("%s (%s)", stock.ShortName.String, strings.Trim(stock.Ticker, " "))
	} else {
		return strings.Trim(stock.Ticker, " ")
	}
}

func (stocks *OwnedStocks) DistinctTickers() []string {
	t := make(map[string]struct{})
	for _, stock := range *stocks {
		t[stock.Ticker] = struct{}{}
	}

	keys := make([]string, 0, len(t))
	for k := range t {
		keys = append(keys, k)
	}

	return keys
}

func (r *Repository) OwnedStocks() (OwnedStocks, error) {
	stocks := OwnedStocks{}
	err := r.db.Select(&stocks,
		`SELECT
			portfolio_id,
			portfolio_name,
			ticker,
			short_name,
			shares,
			last_price,
			currency,
			exchange_rate,
			last_price_base_currency,
			average_price,
			average_price_base_currency,
			average_price_base_currency,
			investment_base_currency,
			market_value_base_currency,
			gain,
			percentage_gain,
			gain_base_currency,
			percentage_gain_base_currency,
			average_price_adjusted,
			gain_adjusted,
			percentage_gain_adjusted,
			gain_adjusted_base_currency,
			percentage_gain_adjusted_base_currency
			FROM owned_stocks
			ORDER BY portfolio_id
			`)
	return stocks, err
}

type Transaction struct {
	TransactionId int64     `db:"transaction_id"`
	PortfolioId   int64     `db:"portfolio_id"`
	Date          time.Time `db:"date"`
	Ticker        string    `db:"ticker"`
	Price         float64   `db:"price"`
	Currency      string    `db:"currency"`
	Shares        float64   `db:"shares"`
	Commision     float64   `db:"commision"`
	ExchangeRate  float64   `db:"exchange_rate"`
}

type Transactions []Transaction

func (r *Repository) StoreTransaction(transaction Transaction) (int64, error) {
	stmt, err := r.db.PrepareNamed(`
		INSERT INTO transactions (portfolio_id, date, ticker, price, currency, shares, commision, exchange_rate)
		VALUES (:portfolio_id, :date, :ticker, :price, :currency, :shares, :commision, :exchange_rate)
		RETURNING transaction_id
	`)

	var transactionId int64
	if nil == err {
		err = stmt.Get(&transactionId, transaction)
	}

	return transactionId, err
}

func (r *Repository) PortfolioTransactions(portfolio Portfolio) (Transactions, error) {
	transactions := Transactions{}
	err := r.db.Select(&transactions,
		`SELECT
		transaction_id,
		portfolio_id,
		date,
		ticker,
		price,
		currency,
		shares,
		commision,
		exchange_rate
	FROM transactions
	WHERE portfolio_id = $1
	ORDER BY
		date ASC,
		transaction_id ASC
	`,
		portfolio.PortfolioId)
	return transactions, err
}

func (r *Repository) DeleteTransaction(transaction Transaction) error {
	_, err := r.db.Exec("DELETE FROM transactions WHERE portfolio_id = $1 AND transaction_id = $2", transaction.PortfolioId, transaction.TransactionId)
	return err
}
