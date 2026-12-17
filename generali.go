package monujo

import (
	"fmt"
	"io"
	"math"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

const generaliQuotesURL = "https://www.transakcje.generali-investments.pl/transakcje.generali-investments/portfel/notowaniaFunduszy.do"

type Generali Source

func (s Generali) update(securities Securities, quotes chan Quote) {
	client := &http.Client{Timeout: 15 * time.Second}
	latest, err := fetchGeneraliQuotes(client)
	if err != nil {
		fmt.Printf("Generali: %v\n", err)
	}
	if len(latest) == 0 {
		return
	}

	for _, security := range securities {
		symbol := strings.TrimSpace(security.Ticker)
		if providerSymbol := strings.TrimSpace(security.ProviderTicker.String); security.ProviderTicker.Valid && providerSymbol != "" {
			symbol = providerSymbol
		}
		quote, ok := latest[strings.ToUpper(symbol)]
		if !ok {
			fmt.Printf("Generali: no quote for %s (fund code: %q)\n", strings.TrimSpace(security.Ticker), symbol)
			continue
		}
		quote.Ticker = security.Ticker
		quotes <- quote
	}
}

func fetchGeneraliQuotes(client *http.Client) (map[string]Quote, error) {
	resp, err := client.Get(generaliQuotesURL)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return parseGeneraliQuotes(resp.Body)
}

func parseGeneraliQuotes(body io.Reader) (map[string]Quote, error) {
	document, err := html.Parse(body)
	if err != nil {
		return nil, err
	}
	for table := range document.Descendants() {
		if table.DataAtom == atom.Table && quoteHTMLAttribute(table, "id") == "myTable" {
			return parseGeneraliTable(table)
		}
	}
	return nil, fmt.Errorf("valuations table not found")
}

func parseGeneraliTable(table *html.Node) (map[string]Quote, error) {
	latest := make(map[string]Quote)
	dateColumn, valueColumn := -1, -1
	var firstRowError error
	rejected := 0

	for row := range table.Descendants() {
		if row.DataAtom != atom.Tr {
			continue
		}
		cells := quoteHTMLRowCells(row)
		if len(cells) == 0 {
			continue
		}
		if cells[0].DataAtom == atom.Th {
			for index, cell := range cells {
				switch strings.Join(strings.Fields(quoteHTMLText(cell)), " ") {
				case "Data wyceny":
					dateColumn = index
				case "Wartość jednostki":
					valueColumn = index
				}
			}
			continue
		}

		symbol := generaliFundCode(row)
		if symbol == "" {
			continue
		}
		if dateColumn < 0 || valueColumn < 0 {
			return nil, fmt.Errorf("valuation date or unit value column not found")
		}

		var quote Quote
		var err error
		if dateColumn >= len(cells) || valueColumn >= len(cells) {
			err = fmt.Errorf("missing valuation date or unit value")
		} else {
			quote, err = parseGeneraliValuation(symbol, quoteHTMLText(cells[dateColumn]), quoteHTMLText(cells[valueColumn]))
		}
		if err != nil {
			rejected++
			if firstRowError == nil {
				firstRowError = fmt.Errorf("%s: %w", symbol, err)
			}
			continue
		}
		if previous, ok := latest[symbol]; !ok || quote.Date.After(previous.Date) {
			latest[symbol] = quote
		}
	}

	if firstRowError != nil {
		return latest, fmt.Errorf("skipped %d invalid rows, first error: %w", rejected, firstRowError)
	}
	if len(latest) == 0 {
		return nil, fmt.Errorf("no valuations found in the table")
	}
	return latest, nil
}

func generaliFundCode(row *html.Node) string {
	for input := range row.Descendants() {
		if input.DataAtom == atom.Input && slices.Contains(strings.Fields(quoteHTMLAttribute(input, "class")), "fund_id_checkbox") {
			return strings.ToUpper(strings.TrimSpace(quoteHTMLAttribute(input, "value")))
		}
	}
	return ""
}

func parseGeneraliValuation(symbol, rawDate, rawValue string) (Quote, error) {
	date, err := time.Parse(time.DateOnly, rawDate)
	if err != nil || date.IsZero() {
		return Quote{}, fmt.Errorf("invalid valuation date %q", rawDate)
	}

	fields := strings.Fields(rawValue)
	if len(fields) < 2 {
		return Quote{}, fmt.Errorf("invalid unit value %q", rawValue)
	}
	switch fields[len(fields)-1] {
	case "PLN", "EUR", "USD":
	default:
		return Quote{}, fmt.Errorf("unknown currency in unit value %q", rawValue)
	}
	number := strings.ReplaceAll(strings.Join(fields[:len(fields)-1], ""), ",", ".")
	value, err := strconv.ParseFloat(number, 64)
	if err != nil || !(value > 0 && value < math.Inf(1)) {
		return Quote{}, fmt.Errorf("invalid unit value %q", rawValue)
	}

	return Quote{Ticker: symbol, Date: date, Open: value, High: value, Low: value, Close: value}, nil
}
