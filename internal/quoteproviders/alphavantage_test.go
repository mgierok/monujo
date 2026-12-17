package quoteproviders

import (
	"database/sql"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestFetchAlphaVantageQuote(t *testing.T) {
	const key = "test+&key"
	const body = `{"Time Series (Daily)": {
		"2026-12-15": {"1. open": "260", "2. high": "266", "3. low": "259", "4. close": "265", "5. volume": "1000"},
		"2026-12-16": {"1. open": "266.13", "2. high": "270.11", "3. low": "263.57", "4. close": "267.77", "5. volume": "9184783"}
	}}`
	for _, test := range []struct {
		name     string
		override sql.NullString
		symbol   string
	}{
		{name: "provider ticker", override: sql.NullString{String: " IBM&X ", Valid: true}, symbol: "IBM&X"},
		{name: "portfolio ticker", symbol: "IBM"},
	} {
		t.Run(test.name, func(t *testing.T) {
			security := Instrument{Ticker: "IBM.US      ", ProviderTicker: test.override}
			client := &http.Client{Transport: quoteTestTransport(func(request *http.Request) (*http.Response, error) {
				if request.URL.Scheme != "https" || request.URL.Host != "www.alphavantage.co" || request.URL.Path != "/query" {
					t.Fatal("unexpected Alpha Vantage endpoint")
				}
				query := request.URL.Query()
				if len(query) != 3 || query.Get("function") != "TIME_SERIES_DAILY" || query.Get("symbol") != test.symbol || query.Get("apikey") != key {
					t.Fatalf("unexpected query parameters: %v", query)
				}
				return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body))}, nil
			})}
			quote, err := fetchAlphaVantageQuote(client, security, key)
			if err != nil {
				t.Fatal(err)
			}
			want := Quote{
				Ticker: security.Ticker,
				Date:   time.Date(2026, 12, 16, 0, 0, 0, 0, time.UTC),
				Open:   266.13,
				High:   270.11,
				Low:    263.57,
				Close:  267.77,
				Volume: 9184783,
			}
			if quote != want {
				t.Fatalf("got %+v, want %+v", quote, want)
			}
		})
	}
}

func TestFetchAlphaVantageQuoteRejectsUnusableResponses(t *testing.T) {
	const key = "test+&key"
	const daily = `{"Time Series (Daily)": {
		"2026-12-16": {"1. open": "266.13", "2. high": "270.11", "3. low": "263.57", "4. close": "267.77", "5. volume": "9184783"}
	}}`
	tests := []struct {
		name    string
		status  int
		body    string
		want    error
		message string
	}{
		{name: "HTTP failure", status: http.StatusServiceUnavailable, body: daily, message: "HTTP 503"},
		{name: "unauthorized", status: http.StatusUnauthorized, want: errAlphaVantageAuth},
		{name: "HTTP throttling", status: http.StatusTooManyRequests, want: errAlphaVantageLimit},
		{name: "daily limit", body: `{"Information":"Our standard API rate limit is 25 requests per day."}`, want: errAlphaVantageLimit},
		{name: "minute limit", body: `{"Note":"Our standard API call frequency is 5 calls per minute."}`, want: errAlphaVantageLimit},
		{name: "API error", body: `{"Error Message":"Invalid API call using apikey=` + url.QueryEscape(key) + `"}`, message: "Invalid API call using apikey=[redacted]"},
		{name: "empty body"},
		{name: "missing data", body: `{}`},
		{name: "invalid date", body: strings.Replace(daily, "2026-12-16", "2026-13-16", 1)},
		{name: "invalid price", body: strings.Replace(daily, "267.77", "NaN", 1)},
		{name: "missing price", body: strings.Replace(daily, `"4. close": "267.77", `, "", 1)},
		{name: "invalid volume", body: strings.Replace(daily, "9184783", "-1", 1)},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			status := test.status
			if status == 0 {
				status = http.StatusOK
			}
			client := &http.Client{Transport: quoteTestTransport(func(_ *http.Request) (*http.Response, error) {
				return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(test.body))}, nil
			})}
			quote, err := fetchAlphaVantageQuote(client, Instrument{Ticker: "IBM.US"}, key)
			if err == nil || quote != (Quote{}) {
				t.Fatalf("expected an error and no quote, got %+v and %v", quote, err)
			}
			if test.want != nil && !errors.Is(err, test.want) {
				t.Fatalf("got %v, want %v", err, test.want)
			}
			if test.message != "" && !strings.Contains(err.Error(), test.message) {
				t.Fatalf("got %v, want error containing %q", err, test.message)
			}
		})
	}
}
