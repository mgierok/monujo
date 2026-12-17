package quoteproviders

import (
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestFetchGeneraliQuotes(t *testing.T) {
	const page = `<table><tr><td>Other table</td></tr></table>
	<table id="myTable">
		<thead><tr><th></th><th>Fundusz</th><th><a>Data wyceny</a></th><th><a>Wartość jednostki</a></th></tr></thead>
		<tbody>
			<tr><td><input class="fund_id_checkbox" value="F67"></td>
				<td>Generali Korona Akcje kat. C</td><td>2026-12-15</td><td>557,92 PLN</td></tr>
			<tr><td><input class="fund_id_checkbox" value="F40"></td>
				<td>SGB Dłużny</td><td>2026-12-15</td><td>1&nbsp;245,78 PLN</td></tr>
			<tr><td><input class="fund_id_checkbox" value="F62"></td>
				<td>Generali Akcje Value kat. C</td><td>2026-12-15</td><td>244,60 PLN</td></tr>
			<tr><td><input class="fund_id_checkbox" value="F24"></td>
				<td>Generali Euro</td><td>2026-12-15</td><td><span>1&#8239;312,56</span> EUR</td></tr>
			<tr><td><input class="fund_id_checkbox" value="F10"></td>
				<td>Generali Dolar</td><td>2026-12-15</td><td>47,30 USD</td></tr>
			<tr><td><input class="fund_id_checkbox" value="F67"></td>
				<td>Generali Korona Akcje kat. C</td><td>2026-12-14</td><td>561,12 PLN</td></tr>
		</tbody>
	</table>`
	client := &http.Client{Transport: quoteTestTransport(func(request *http.Request) (*http.Response, error) {
		if request.Method != http.MethodGet || request.URL.String() != generaliQuotesURL {
			t.Fatalf("unexpected request: %s %s", request.Method, request.URL)
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(page))}, nil
	})}
	got, err := fetchGeneraliQuotes(client)
	if err != nil {
		t.Fatal(err)
	}
	values := map[string]float64{"F67": 557.92, "F40": 1245.78, "F62": 244.60, "F24": 1312.56, "F10": 47.30}
	if len(got) != len(values) {
		t.Fatalf("got %d quotes, want %d", len(got), len(values))
	}
	date := time.Date(2026, 12, 15, 0, 0, 0, 0, time.UTC)
	for ticker, value := range values {
		want := Quote{Ticker: ticker, Date: date, Open: value, High: value, Low: value, Close: value}
		if got[ticker] != want {
			t.Errorf("%s: got %+v, want %+v", ticker, got[ticker], want)
		}
	}
}

func TestParseGeneraliQuotesSkipsInvalidRows(t *testing.T) {
	const page = `<table id="myTable">
		<tr><th></th><th>Wartość jednostki</th><th>Fundusz</th><th>Data wyceny</th></tr>
		<tr><td><input class="fund_id_checkbox" value="F40"></td>
			<td>-</td><td>SGB Dłużny</td><td>2026-12-15</td></tr>
		<tr><td><input class="fund_id_checkbox" value="F62"></td>
			<td>244,60 PLN</td><td>Generali Akcje Value kat. C</td><td>2026-02-31</td></tr>
		<tr><td><input class="fund_id_checkbox" value="F67"></td>
			<td>557,92 PLN</td><td>Generali Korona Akcje kat. C</td><td>2026-12-15</td></tr>
	</table>`
	got, err := parseGeneraliQuotes(strings.NewReader(page))
	if err == nil || !strings.Contains(err.Error(), "skipped 2 invalid rows") {
		t.Fatalf("expected error reporting two invalid rows, got %v", err)
	}
	if len(got) != 1 || got["F67"].Close != 557.92 {
		t.Fatalf("got %+v, want only a valid quote for F67", got)
	}
}

func TestFetchGeneraliQuotesRejectsUnavailableTable(t *testing.T) {
	for _, test := range []struct {
		name   string
		status int
		want   string
	}{
		{name: "HTTP failure", status: http.StatusServiceUnavailable, want: "HTTP 503"},
		{name: "missing table", status: http.StatusOK, want: "valuations table not found"},
	} {
		t.Run(test.name, func(t *testing.T) {
			client := &http.Client{Transport: quoteTestTransport(func(_ *http.Request) (*http.Response, error) {
				body := io.NopCloser(strings.NewReader("<html>Service unavailable</html>"))
				return &http.Response{StatusCode: test.status, Body: body}, nil
			})}
			got, err := fetchGeneraliQuotes(client)
			if len(got) != 0 || err == nil || !strings.Contains(err.Error(), test.want) {
				t.Fatalf("got %v and error %v, want no quotes and error containing %q", got, err, test.want)
			}
		})
	}
}
