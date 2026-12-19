# Przegląd bazy danych Monujo

**Data analizy:** 18 grudnia 2026 r.

Analiza obejmuje działającą bazę PostgreSQL 19, definicje obiektów w [zrzucie schematu](../db/schema.dump.sql), [dokumentację bazy](DATABASE.md) oraz sposób korzystania z bazy przez [aplikację](../repository.go). Zapytania do działającej bazy wykonano wyłącznie w trybie odczytu przez Monujo MCP.

Sprawdzono 2193 transakcje oraz 42 otwarte pozycje.

## Podsumowanie

| Priorytet | Obszar | Problem |
| --- | --- | --- |
| Średni | Schemat | Brak części ograniczeń integralności |

## 4. Integralność i wydajność schematu

| Obszar | Problem i możliwa konsekwencja |
| --- | --- |
| Identyfikacja instrumentu | Brak kluczy obcych dla tickerów umożliwia powstawanie rekordów bez metadanych. W historii 1688 transakcji (288 tickerów) nie ma odpowiednika w `securities`. Wszystkie aktualnie otwarte pozycje mają metadane. |
| `securities.leverage` | Brak ograniczenia dodatniej wartości. Wartość zero może spowodować dzielenie przez zero, a zmiana dźwigni instrumentu wpływa na wszystkie historyczne wyniki. Aktualnie wszystkie zapisane dźwignie wynoszą 1. |
| `operations.value` | Dopuszczalny `NULL`, który przy agregacji może pomijać operację. Kod aplikacji oczekuje liczby. |
| Daty transakcji BTCUSD | Sprzedaż 4054 jest zapisana z datą 12.02.2021, a zakupy 4052 i 4053 z datą 12.02.2022. Daty wymagają potwierdzenia w dokumentach źródłowych. |
| `price_adjustments` | Brak ograniczenia poprawności kursu walutowego i chronologii korekty. |
| Indeksy | Brakuje m.in. indeksów `transactions(portfolio_id, ticker, date, transaction_id)`, `operations(portfolio_id, date)` oraz `price_adjustments(transaction_id)`. |

Przy obecnej wielkości bazy indeksy mają niższy priorytet niż poprawność obliczeń. Brak metadanych dla zamkniętych historycznych pozycji może być zamierzony, dlatego wprowadzenie kluczy obcych wymaga uwzględnienia istniejących danych i cyklu życia instrumentów.

## Zalecana kolejność prac

1. Uzupełnić ograniczenia integralności i potrzebne indeksy, zweryfikować daty transakcji BTCUSD, zaktualizować dokumentację oraz wygenerować zrzut schematu po zatwierdzeniu zmian.

Model danych wykorzystuje odpowiednie typy `numeric` do przechowywania wartości finansowych i ilości instrumentów.

Analiza nie obejmowała modyfikacji danych ani schematu.
