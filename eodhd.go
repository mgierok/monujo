package monujo

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const eodhdSource = "eodhd"

var (
	errEODHDAuth  = errors.New("invalid API token")
	errEODHDLimit = errors.New("API request limit reached")
)

type eodhdDailyPrice struct {
	Date   string  `json:"date"`
	Open   float64 `json:"open"`
	High   float64 `json:"high"`
	Low    float64 `json:"low"`
	Close  float64 `json:"close"`
	Volume float64 `json:"volume"`
}

func updateEODHDQuotes(securities Securities, quotes chan Quote, config appConf) {
	config.EODHDAPIKey = strings.TrimSpace(config.EODHDAPIKey)
	if config.EODHDAPIKey == "" {
		fmt.Println("EODHD: set EODHDAPIKey in app.json")
		return
	}

	client := &http.Client{
		Timeout: 15 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	now := time.Now()
	for _, security := range securities {
		quote, err := fetchEODHDQuote(client, security, config, now)
		if err != nil {
			fmt.Printf("EODHD %s: %v\n", strings.TrimSpace(security.Ticker), err)
			if errors.Is(err, errEODHDAuth) || errors.Is(err, errEODHDLimit) {
				return
			}
			continue
		}
		quotes <- quote
	}
}

func fetchEODHDQuote(client *http.Client, security Security, config appConf, now time.Time) (Quote, error) {
	symbol := strings.TrimSpace(security.Ticker)
	instrument := config.EODHDInstruments[symbol]
	if legacySymbol := strings.TrimSpace(instrument.Symbol); legacySymbol != "" {
		symbol = legacySymbol
	}
	if providerSymbol := strings.TrimSpace(security.ProviderTicker.String); security.ProviderTicker.Valid && providerSymbol != "" {
		symbol = providerSymbol
	}
	separator := strings.LastIndexByte(symbol, '.')
	if separator <= 0 || separator == len(symbol)-1 {
		return Quote{}, errors.New("set provider_ticker to an EODHD symbol in SYMBOL.EXCHANGE format")
	}

	divisor := 1.0
	if instrument.PriceDivisor != nil {
		divisor = *instrument.PriceDivisor
	}
	if !(divisor > 0 && divisor < math.Inf(1)) {
		return Quote{}, errors.New("invalid EODHD price divisor")
	}

	latestDay := now.UTC().Truncate(24 * time.Hour)
	firstDay := latestDay.AddDate(0, 0, -14)
	endpoint := &url.URL{Scheme: "https", Host: "eodhd.com", Path: "/api/eod/"}
	endpoint = endpoint.JoinPath(url.PathEscape(symbol))
	endpoint.RawQuery = url.Values{
		"api_token": {config.EODHDAPIKey},
		"fmt":       {"json"},
		"period":    {"d"},
		"from":      {firstDay.Format(time.DateOnly)},
		"to":        {latestDay.Format(time.DateOnly)},
	}.Encode()

	response, err := client.Get(endpoint.String())
	if errors.Is(err, context.DeadlineExceeded) {
		return Quote{}, errors.New("HTTP request timed out")
	}
	if err != nil {
		return Quote{}, errors.New("HTTP request failed")
	}
	defer response.Body.Close()

	switch response.StatusCode {
	case http.StatusOK:
	case http.StatusUnauthorized:
		return Quote{}, fmt.Errorf("%w (HTTP %d)", errEODHDAuth, response.StatusCode)
	case http.StatusPaymentRequired, http.StatusTooManyRequests:
		return Quote{}, fmt.Errorf("%w (HTTP %d)", errEODHDLimit, response.StatusCode)
	case http.StatusForbidden:
		return Quote{}, errors.New("API token has no access to this symbol (HTTP 403)")
	case http.StatusNotFound:
		return Quote{}, fmt.Errorf("symbol %q not found (HTTP 404). Check provider_ticker", symbol)
	default:
		return Quote{}, fmt.Errorf("HTTP %d", response.StatusCode)
	}

	body, err := io.ReadAll(io.LimitReader(response.Body, 64*1024))
	if err != nil {
		return Quote{}, errors.New("could not read response")
	}
	var prices []eodhdDailyPrice
	if err := json.Unmarshal(body, &prices); err != nil {
		return Quote{}, fmt.Errorf("invalid price response: %w", err)
	}

	var latest eodhdDailyPrice
	var date time.Time
	for _, price := range prices {
		day, err := time.Parse(time.DateOnly, price.Date)
		if err != nil {
			return Quote{}, errors.New("invalid trading date")
		}
		if !day.Before(firstDay) && !day.After(latestDay) && day.After(date) {
			date, latest = day, price
		}
	}
	if date.IsZero() {
		return Quote{}, errors.New("no daily prices in the last 14 days")
	}

	quote := Quote{
		Ticker: security.Ticker,
		Date:   date,
		Open:   latest.Open / divisor,
		High:   latest.High / divisor,
		Low:    latest.Low / divisor,
		Close:  latest.Close / divisor,
		Volume: latest.Volume,
	}
	for _, price := range []float64{quote.Open, quote.High, quote.Low, quote.Close} {
		if !(price > 0 && price < math.Inf(1)) {
			return Quote{}, errors.New("missing or invalid price on the latest trading date")
		}
	}
	if quote.Volume < 0 {
		return Quote{}, errors.New("invalid trading volume")
	}
	return quote, nil
}
