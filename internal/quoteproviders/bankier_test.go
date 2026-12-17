package quoteproviders

import (
	"strings"
	"testing"
	"time"
)

func TestParseBankierQuotes(t *testing.T) {
	location, err := time.LoadLocation("Europe/Warsaw")
	if err != nil {
		t.Fatal(err)
	}

	tests := []struct {
		name       string
		path       string
		table      string
		want       Quote
		wantDate   string
		invalidRow string
	}{
		{
			name: "shares with a reordered table and an invalid quote",
			path: "/gielda/notowania/akcje",
			table: `<tr><th>Czas</th><th>Spółka</th><th>Otwarcie</th><th>Obrót (zł)</th><th>Max</th><th>Kurs</th><th>Min</th></tr>
				<tr><td>2026-12-16 16:59</td><td><a href="/inwestowanie/profile/quote.html?symbol=06magna">06MAGNA</a><a href="/oki">OKI</a></td>
				<td>1,87</td><td>1&nbsp;141,79</td><td>1,87</td><td>1,85</td><td>1,835</td></tr>
				<tr><td colspan="7">Advertising</td></tr>
				<tr><td>2026-13-16 16:59</td><td><a href="/inwestowanie/profile/quote.html?symbol=BAD">BAD</a></td>
				<td>1</td><td>1</td><td>1</td><td>1</td><td>1</td></tr>`,
			want:       Quote{Ticker: "06MAGNA", Open: 1.87, High: 1.87, Low: 1.835, Close: 1.85, Volume: 1142},
			wantDate:   "2026-12-16 16:59",
			invalidRow: "BAD",
		},
		{
			name: "bond with a plain symbol and an older date",
			path: bankierBondsPath,
			table: `<tr><th>Walor</th><th>Kurs</th><th>Otwarcie</th><th>Max</th><th>Min</th><th>Czas</th><th>Wykup</th></tr>
				<tr><td>BAR1130</td><td>100,00</td><td>98,00</td><td>100,00</td><td>97,00</td><td>2021-05-07</td><td>2030-11-13</td></tr>`,
			want:     Quote{Ticker: "BAR1130", Open: 98, High: 100, Low: 97, Close: 100},
			wantDate: "2021-05-07 00:00",
		},
		{
			name: "fund with its code in the URL",
			path: bankierFundsPath,
			table: `<tr><th>Fundusz</th><th>Kurs</th><th>Waluta</th><th>Data</th></tr>
				<tr><td>Akcyjne<a href="/fundusze/notowania/AGF93">Nazwa funduszu</a></td>
				<td>2&#8239;615,25</td><td>PLN</td><td>2026-12-15</td></tr>`,
			want:     Quote{Ticker: "AGF93", Open: 2615.25, High: 2615.25, Low: 2615.25, Close: 2615.25},
			wantDate: "2026-12-15 00:00",
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			body := strings.NewReader(`<table class="m-quotes-data-table js-data-table-sticky-header">` + test.table + "</table>")
			quotes, err := parseBankierQuotes(body, test.path, location)
			if test.invalidRow == "" && err != nil {
				t.Fatal(err)
			}
			if test.invalidRow != "" && (err == nil || !strings.Contains(err.Error(), test.invalidRow)) {
				t.Fatalf("expected an error for %s, got %v", test.invalidRow, err)
			}
			if len(quotes) != 1 {
				t.Fatalf("got %d quotes, want 1", len(quotes))
			}
			want := test.want
			want.Date, err = time.ParseInLocation("2006-01-02 15:04", test.wantDate, location)
			if err != nil {
				t.Fatal(err)
			}
			if quotes[0] != want {
				t.Fatalf("got %+v, want %+v", quotes[0], want)
			}
		})
	}
}
