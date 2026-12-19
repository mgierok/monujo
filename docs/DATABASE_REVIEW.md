# Przegląd bazy danych Monujo

**Data analizy:** 18 grudnia 2026 r.

Analiza obejmuje działającą bazę PostgreSQL 19, definicje obiektów w [zrzucie schematu](../db/schema.dump.sql), [dokumentację bazy](DATABASE.md) oraz sposób korzystania z bazy przez [aplikację](../repository.go). Zapytania do działającej bazy wykonano wyłącznie w trybie odczytu przez Monujo MCP.

Sprawdzono 2193 transakcje oraz 42 otwarte pozycje.

## Podsumowanie

| Priorytet | Obszar | Problem |
| --- | --- | --- |
| Średni | `portfolios_ext` | Niespójne traktowanie kosztów i przychodów operacji finansowych |
| Średni | `latest_quotes`, `owned_stocks` | Brak kontroli aktualności i kompletności wyceny |
| Średni | Schemat | Brak części ograniczeń integralności |

## 2. Notowania i kursy walut

Spośród 42 otwartych pozycji cztery mają brakujące lub stare notowania.

| Instrument | Portfel | Problem |
| --- | ---: | --- |
| AMKR.US | 1 | Brak notowania |
| ENPH.US | 1 | Ostatnie notowanie z 19.12.2025 |
| BTCUSD | 16 | Ostatnie notowanie z 19.12.2025 |
| EFI | 6 | Notowanie z 03.03.2017, cena 0 |

Przy braku notowania `owned_stocks` wykorzystuje cenę ostatniej otwartej transakcji. Widok nie sygnalizuje daty wykorzystanej ceny ani tego, że wartość została obliczona w zastępstwie brakującego notowania. Zerowa cena EFI również wymaga weryfikacji znaczenia tego zapisu.

Dodatkowe problemy:

- Trigger `latest_quotes_before_insert` usuwa poprzednie notowanie niezależnie od daty nowego. Starsze notowanie może zastąpić nowsze.
- Triggery tabel `quotes` i `latest_quotes` realizują zastępowanie rekordów poprzez `DELETE` i `INSERT`, co może powodować konflikty unikalności przy współbieżnym zapisie.
- Brak wymaganego kursu walutowego powoduje `NULL` w wycenie pozycji w walucie portfela. Agregacja `SUM` w `portfolios_ext` może pominąć taką pozycję. Aktualnie wszystkie otwarte pozycje mają kurs potrzebny do wyceny.
- Aplikacja odświeża pary walutowe względem PLN. Portfele w USD lub EUR posiadające instrumenty notowane w innych walutach mogą wymagać dodatkowych par lub przeliczenia kursów pośrednich.
- Tabela historycznych notowań `quotes` jest pusta. `latest_quotes` zawiera 224 rekordy i jest zasilana niezależnie.

Zalecane jest zastępowanie notowań w sposób atomowy z kontrolą daty, udostępnienie informacji o świeżości wyceny oraz jednoznaczne oznaczanie niekompletnej wyceny.

[Triggery notowań](../db/schema.dump.sql#L133) · [Odświeżanie notowań](../repository.go#L296)

## 3. Operacje finansowe

Definicje salda gotówki i zysku w `portfolios_ext` stosują różne zasady rozliczania operacji finansowych.

- `cache_value` i `estimated_value` pomijają `operations.tax`, podczas gdy `estimated_gain_costs_inc` odlicza podatki od dywidend i odsetek obligacji.
- `estimated_gain_costs_inc` pomija prowizje od wpłat. W danych istnieje sześć takich prowizji o łącznej wartości 137 PLN.
- `compounding` zwiększa saldo gotówki, ale jego wartość i podatek są pomijane przy obliczaniu zysku. W bazie występuje 40 takich operacji.
- `estimated_gain_costs_inc` może zwrócić `NULL`, gdy portfel nie posiada transakcji.

Przed zmianą trzeba potwierdzić, czy `operations.value` oznacza kwotę brutto czy netto, oraz czy `compounding` reprezentuje przychód z odsetek. Następnie należy zastosować spójną konwencję dla salda i wyników finansowych.

[Definicja wyników portfela](../db/schema.dump.sql#L392)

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

1. Ujednolicić rozliczanie operacji finansowych w saldzie gotówki i zysku, potwierdzając konwencję kwot brutto oraz netto.
2. Poprawić obsługę brakujących i nieaktualnych notowań oraz brakujących kursów walut.
3. Uzupełnić ograniczenia integralności i potrzebne indeksy, zweryfikować daty transakcji BTCUSD, zaktualizować dokumentację oraz wygenerować zrzut schematu po zatwierdzeniu zmian.

Model danych wykorzystuje odpowiednie typy `numeric` do przechowywania wartości finansowych i ilości instrumentów. Największe problemy dotyczą formuł agregujących wyniki finansowe. Ich poprawienie jest możliwe w ramach istniejącego modelu danych.

Analiza nie obejmowała modyfikacji danych ani schematu.
