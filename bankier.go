package monujo

import (
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

const (
	bankierBondsPath = "/gielda/notowania/obligacje"
	bankierFundsPath = "/fundusze/notowania/wszystkie"
)

func (s Bankier) update(securities Securities, quotes chan Quote) {
	location, err := time.LoadLocation("Europe/Warsaw")
	if err != nil {
		fmt.Printf("Bankier: %v\n", err)
		return
	}

	client := &http.Client{Timeout: 15 * time.Second}
	latest := make(map[string]Quote)
	for _, path := range []string{
		"/gielda/notowania/akcje",
		"/gielda/notowania/new-connect",
		"/gielda/notowania/futures",
		"/gielda/notowania/indeksy-gpw",
		"/etf/notowania",
		bankierBondsPath,
		bankierFundsPath,
	} {
		pageQuotes, err := fetchBankierQuotes(client, "https://www.bankier.pl"+path, location)
		if err != nil {
			fmt.Printf("Bankier %s: %v\n", path, err)
		}
		for _, quote := range pageQuotes {
			if previous, ok := latest[quote.Ticker]; !ok || !quote.Date.Before(previous.Date) {
				latest[quote.Ticker] = quote
			}
		}
	}

	for _, security := range securities {
		symbol := strings.ToUpper(strings.TrimSpace(security.ProviderTicker.String))
		quote, ok := latest[symbol]
		if !security.ProviderTicker.Valid || !ok {
			fmt.Printf("Bankier: no quote for %s (provider_ticker: %q)\n", security.Ticker, symbol)
			continue
		}
		quote.Ticker = security.Ticker
		quotes <- quote
	}
}

func fetchBankierQuotes(client *http.Client, address string, location *time.Location) ([]Quote, error) {
	resp, err := client.Get(address)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %s", resp.Status)
	}
	return parseBankierQuotes(resp.Body, resp.Request.URL.Path, location)
}

func parseBankierQuotes(body io.Reader, path string, location *time.Location) ([]Quote, error) {
	document, err := html.Parse(body)
	if err != nil {
		return nil, err
	}

	var quotes []Quote
	var firstRowError error
	rejected := 0
	for table := range document.Descendants() {
		if table.DataAtom != atom.Table || !hasBankierTableClass(table) {
			continue
		}

		var columns map[string]int
		symbolColumn := -1
		for row := range table.Descendants() {
			if row.DataAtom != atom.Tr {
				continue
			}
			var cells []*html.Node
			for cell := range row.ChildNodes() {
				if cell.DataAtom == atom.Th || cell.DataAtom == atom.Td {
					cells = append(cells, cell)
				}
			}
			if len(cells) == 0 {
				continue
			}
			if cells[0].DataAtom == atom.Th {
				columns = make(map[string]int, len(cells))
				symbolColumn = -1
				for index, cell := range cells {
					label := strings.Join(strings.Fields(bankierText(cell)), " ")
					columns[label] = index
					switch label {
					case "Spółka", "Walor", "Fundusz":
						symbolColumn = index
					}
				}
				continue
			}
			if len(cells) != len(columns) || symbolColumn < 0 {
				continue
			}
			symbol := bankierSymbol(cells[symbolColumn], path)
			if symbol == "" {
				continue
			}

			quote, err := parseBankierRow(symbol, cells, columns, path, location)
			if err != nil {
				rejected++
				if firstRowError == nil {
					firstRowError = fmt.Errorf("%s: %w", symbol, err)
				}
				continue
			}
			quotes = append(quotes, quote)
		}
	}

	if firstRowError != nil {
		return quotes, fmt.Errorf("skipped %d invalid rows, first error: %w", rejected, firstRowError)
	}
	if len(quotes) == 0 {
		return nil, fmt.Errorf("no quotes found in the HTML tables")
	}
	return quotes, nil
}

func hasBankierTableClass(table *html.Node) bool {
	for _, class := range strings.Fields(bankierAttribute(table, "class")) {
		if class == "m-quotes-data-table" {
			return true
		}
	}
	return false
}

func bankierAttribute(node *html.Node, key string) string {
	for _, attr := range node.Attr {
		if attr.Key == key {
			return attr.Val
		}
	}
	return ""
}

func bankierText(node *html.Node) string {
	var value strings.Builder
	for child := range node.Descendants() {
		if child.Type == html.TextNode {
			value.WriteString(child.Data)
		}
	}
	return strings.TrimSpace(value.String())
}

func bankierSymbol(cell *html.Node, path string) string {
	for link := range cell.Descendants() {
		if link.DataAtom != atom.A {
			continue
		}
		href, err := url.Parse(bankierAttribute(link, "href"))
		if err != nil {
			continue
		}
		const fundPrefix = "/fundusze/notowania/"
		if path == bankierFundsPath && strings.HasPrefix(href.Path, fundPrefix) {
			return strings.ToUpper(strings.TrimPrefix(href.Path, fundPrefix))
		}
		if href.Path == "/inwestowanie/profile/quote.html" {
			return strings.ToUpper(strings.TrimSpace(href.Query().Get("symbol")))
		}
	}
	if path == bankierBondsPath {
		return strings.ToUpper(bankierText(cell))
	}
	return ""
}

func parseBankierRow(symbol string, cells []*html.Node, columns map[string]int, path string, location *time.Location) (Quote, error) {
	quote := Quote{Ticker: symbol}
	dateColumn := "Czas"
	prices := []struct {
		column string
		target *float64
	}{
		{"Kurs", &quote.Close},
		{"Otwarcie", &quote.Open},
		{"Max", &quote.High},
		{"Min", &quote.Low},
	}
	if path == bankierFundsPath {
		dateColumn = "Data"
		prices = prices[:1]
	}

	value := func(column string) string {
		if index, ok := columns[column]; ok && index < len(cells) {
			return bankierText(cells[index])
		}
		return ""
	}
	number := func(column string) (float64, error) {
		raw := value(column)
		normalized := strings.ReplaceAll(strings.Join(strings.Fields(raw), ""), ",", ".")
		n, err := strconv.ParseFloat(normalized, 64)
		if err != nil || math.IsNaN(n) || math.IsInf(n, 0) {
			return 0, fmt.Errorf("invalid %s %q", column, raw)
		}
		return n, nil
	}

	for _, price := range prices {
		n, err := number(price.column)
		if err != nil {
			return Quote{}, err
		}
		*price.target = n
	}
	if path == bankierFundsPath {
		quote.Open, quote.High, quote.Low = quote.Close, quote.Close, quote.Close
	} else if path != bankierBondsPath {
		turnoverColumn := "Obrót (zł)"
		if _, ok := columns[turnoverColumn]; !ok {
			turnoverColumn = "Obrót"
		}
		turnover, err := number(turnoverColumn)
		if err != nil {
			return Quote{}, err
		}
		// Bankier reports turnover with decimals, while latest_quotes.volume is bigint.
		quote.Volume = math.Round(turnover)
	}

	rawDate := value(dateColumn)
	date, err := time.ParseInLocation("2006-01-02 15:04", rawDate, location)
	if err != nil {
		date, err = time.ParseInLocation("2006-01-02", rawDate, location)
		if err != nil {
			return Quote{}, fmt.Errorf("invalid %s %q", dateColumn, rawDate)
		}
	}
	quote.Date = date
	return quote, nil
}
