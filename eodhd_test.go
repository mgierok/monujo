package monujo

import (
	"database/sql"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

type eodhdTestTransport func(*http.Request) (*http.Response, error)

func (transport eodhdTestTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return transport(request)
}

func TestFetchEODHDQuoteUsesListingAndLatestTradingDate(t *testing.T) {
	now := time.Date(2026, 12, 17, 9, 0, 0, 0, time.UTC)
	security := Security{
		Ticker:         "VOD.UK      ",
		ProviderTicker: sql.NullString{String: " VOD.LSE ", Valid: true},
	}
	divisor := 100.0
	config := appConf{
		EODHDAPIKey: "demo+&token",
		EODHDInstruments: map[string]eodhdInstrumentConf{
			"VOD.UK": {Symbol: "VOD.US", PriceDivisor: &divisor},
		},
	}
	client := &http.Client{Transport: eodhdTestTransport(func(request *http.Request) (*http.Response, error) {
		if request.URL.Host != "eodhd.com" || request.URL.Path != "/api/eod/VOD.LSE" {
			t.Fatalf("unexpected EODHD route: %s %s", request.URL.Host, request.URL.Path)
		}
		query := request.URL.Query()
		wantQuery := map[string]string{
			"api_token": "demo+&token",
			"fmt":       "json",
			"period":    "d",
			"from":      "2026-12-03",
			"to":        "2026-12-17",
		}
		for key, want := range wantQuery {
			if got := query.Get(key); got != want {
				t.Errorf("query %s = %q, want %q", key, got, want)
			}
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`[
			{"date":"2026-12-16","open":110,"high":125,"low":100,"close":120,"adjusted_close":99,"volume":13},
			{"date":"2026-12-15","open":100,"high":115,"low":95,"close":110,"volume":14}
		]`))}, nil
	})}
	quote, err := fetchEODHDQuote(client, security, config, now)
	if err != nil {
		t.Fatal(err)
	}
	want := Quote{
		Ticker: security.Ticker,
		Date:   time.Date(2026, 12, 16, 0, 0, 0, 0, time.UTC),
		Open:   1.10,
		High:   1.25,
		Low:    1,
		Close:  1.20,
		Volume: 13,
	}
	if quote != want {
		t.Fatalf("got %+v, want %+v", quote, want)
	}

	security.ProviderTicker = sql.NullString{}
	config.EODHDInstruments["VOD.UK"] = eodhdInstrumentConf{Symbol: "VOD.LSE", PriceDivisor: &divisor}
	quote, err = fetchEODHDQuote(client, security, config, now)
	if quote != want || err != nil {
		t.Fatalf("legacy config returned %+v and %v, want %+v", quote, err, want)
	}
}

func TestFetchEODHDQuoteRejectsUnusableResponses(t *testing.T) {
	now := time.Date(2026, 12, 17, 9, 0, 0, 0, time.UTC)
	tests := []struct {
		name   string
		status int
		body   string
		want   error
	}{
		{name: "unauthorized", status: http.StatusUnauthorized, want: errEODHDAuth},
		{name: "daily limit", status: http.StatusPaymentRequired, want: errEODHDLimit},
		{name: "minute limit", status: http.StatusTooManyRequests, want: errEODHDLimit},
		{name: "missing data", status: http.StatusOK, body: `[]`},
		{name: "HTML error", status: http.StatusOK, body: `<html>Access denied</html>`},
		{name: "invalid date", status: http.StatusOK, body: `[{"date":"2026-13-16"}]`},
		{name: "older date only", status: http.StatusOK, body: `[{"date":"2026-12-01","open":10,"high":12,"low":8,"close":11}]`},
		{name: "missing close on newest day", status: http.StatusOK, body: `[
			{"date":"2026-12-15","open":10,"high":12,"low":8,"close":11},
			{"date":"2026-12-16","open":11,"high":13,"low":9}
		]`},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			client := &http.Client{Transport: eodhdTestTransport(func(request *http.Request) (*http.Response, error) {
				if request.URL.Path != "/api/eod/AAPL.US" {
					t.Fatalf("expected the portfolio ticker as fallback, got %s", request.URL.Path)
				}
				return &http.Response{StatusCode: test.status, Body: io.NopCloser(strings.NewReader(test.body))}, nil
			})}
			quote, err := fetchEODHDQuote(client, Security{Ticker: "AAPL.US     "}, appConf{EODHDAPIKey: "demo"}, now)
			if err == nil || quote != (Quote{}) {
				t.Fatalf("expected an error and no quote, got %+v and %v", quote, err)
			}
			if test.want != nil && !errors.Is(err, test.want) {
				t.Fatalf("got %v, want %v", err, test.want)
			}
		})
	}
}
