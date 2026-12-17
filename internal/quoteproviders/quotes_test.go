package quoteproviders

import "net/http"

type quoteTestTransport func(*http.Request) (*http.Response, error)

func (transport quoteTestTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return transport(request)
}
