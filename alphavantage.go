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
	"strconv"
	"strings"
	"time"
)

type Alphavantage Source

var (
	errAlphaVantageAuth  = errors.New("invalid API key")
	errAlphaVantageLimit = errors.New("API request limit reached")
)

type alphaVantageDailyPrice struct {
	Open   string `json:"1. open"`
	High   string `json:"2. high"`
	Low    string `json:"3. low"`
	Close  string `json:"4. close"`
	Volume string `json:"5. volume"`
}

func (s Alphavantage) alphavantage(securities Securities, quotes chan Quote, key string) {
	key = strings.TrimSpace(key)
	if key == "" {
		fmt.Println("Alpha Vantage: set Alphavantagekey in app.json")
		return
	}

	client := &http.Client{
		Timeout: 15 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	for _, security := range securities {
		quote, err := fetchAlphaVantageQuote(client, security, key)
		if err != nil {
			fmt.Printf("Alpha Vantage %s: %v\n", strings.TrimSpace(security.Ticker), err)
			if errors.Is(err, errAlphaVantageAuth) || errors.Is(err, errAlphaVantageLimit) {
				return
			}
			continue
		}
		quotes <- quote
	}
}

func fetchAlphaVantageQuote(client *http.Client, security Security, key string) (Quote, error) {
	symbol := strings.TrimSuffix(strings.TrimSpace(security.Ticker), ".US")
	if providerSymbol := strings.TrimSpace(security.ProviderTicker.String); security.ProviderTicker.Valid && providerSymbol != "" {
		symbol = providerSymbol
	}
	if symbol == "" {
		return Quote{}, errors.New("missing symbol")
	}

	query := url.Values{
		"function": {"TIME_SERIES_DAILY"},
		"symbol":   {symbol},
		"apikey":   {key},
	}
	response, err := client.Get("https://www.alphavantage.co/query?" + query.Encode())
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
		return Quote{}, fmt.Errorf("%w (HTTP %d)", errAlphaVantageAuth, response.StatusCode)
	case http.StatusTooManyRequests:
		return Quote{}, fmt.Errorf("%w (HTTP %d)", errAlphaVantageLimit, response.StatusCode)
	default:
		return Quote{}, fmt.Errorf("HTTP %d", response.StatusCode)
	}

	const maxResponseSize = 128 * 1024
	body, err := io.ReadAll(io.LimitReader(response.Body, maxResponseSize+1))
	if err != nil {
		return Quote{}, errors.New("could not read response")
	}
	if len(body) > maxResponseSize {
		return Quote{}, errors.New("response exceeded size limit")
	}

	var data struct {
		Prices      map[string]alphaVantageDailyPrice `json:"Time Series (Daily)"`
		Error       string                            `json:"Error Message"`
		Information string                            `json:"Information"`
		Note        string                            `json:"Note"`
	}
	if err := json.Unmarshal(body, &data); err != nil {
		return Quote{}, errors.New("invalid daily price response")
	}
	for _, message := range []string{data.Error, data.Information, data.Note} {
		if message == "" {
			continue
		}
		detail := strings.ToLower(message)
		message = strings.NewReplacer(key, "[redacted]", url.QueryEscape(key), "[redacted]").Replace(message)
		if strings.Contains(detail, "rate limit") || strings.Contains(detail, "api call frequency") {
			return Quote{}, fmt.Errorf("%w: %s", errAlphaVantageLimit, message)
		}
		return Quote{}, errors.New(message)
	}

	var latest alphaVantageDailyPrice
	quote := Quote{Ticker: security.Ticker}
	for rawDate, price := range data.Prices {
		date, err := time.Parse(time.DateOnly, rawDate)
		if err != nil {
			return Quote{}, errors.New("invalid trading date")
		}
		if date.After(quote.Date) {
			quote.Date, latest = date, price
		}
	}
	if quote.Date.IsZero() {
		return Quote{}, errors.New("no daily prices")
	}

	for _, price := range []struct {
		name   string
		raw    string
		target *float64
	}{
		{"open", latest.Open, &quote.Open},
		{"high", latest.High, &quote.High},
		{"low", latest.Low, &quote.Low},
		{"close", latest.Close, &quote.Close},
	} {
		value, err := strconv.ParseFloat(price.raw, 64)
		if err != nil || !(value > 0 && value < math.Inf(1)) {
			return Quote{}, fmt.Errorf("invalid %s price on the latest trading date", price.name)
		}
		*price.target = value
	}
	volume, err := strconv.ParseInt(latest.Volume, 10, 64)
	if err != nil || volume < 0 || volume > 1<<53 {
		return Quote{}, errors.New("invalid trading volume on the latest trading date")
	}
	quote.Volume = float64(volume)
	return quote, nil
}
