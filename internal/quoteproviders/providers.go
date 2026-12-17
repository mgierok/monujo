// Package quoteproviders fetches the latest quotes for portfolio instruments.
package quoteproviders

import (
	"database/sql"
	"time"
)

type Instrument struct {
	Ticker         string
	ProviderTicker sql.NullString
}

type Quote struct {
	Ticker  string    `db:"ticker"`
	Date    time.Time `db:"date"`
	Open    float64   `db:"open"`
	High    float64   `db:"high"`
	Low     float64   `db:"low"`
	Close   float64   `db:"close"`
	Volume  float64   `db:"volume"`
	OpenInt float64   `db:"openint"`
}

type Config struct {
	Alphavantagekey  string
	EODHDAPIKey      string
	EODHDInstruments map[string]EODHDInstrument
}

type EODHDInstrument struct {
	Symbol       string
	PriceDivisor *float64
}

// Update fetches quotes from source and calls publish for each available quote.
func Update(source string, instruments []Instrument, config Config, publish func(Quote)) {
	switch source {
	case "alphavantage":
		updateAlphaVantageQuotes(instruments, config.Alphavantagekey, publish)
	case "eodhd":
		updateEODHDQuotes(instruments, config, publish)
	case "bankier":
		updateBankierQuotes(instruments, publish)
	case "generali":
		updateGeneraliQuotes(instruments, publish)
	}
}
