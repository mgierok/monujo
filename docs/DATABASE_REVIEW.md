# Przegląd bazy danych Monujo

**Data analizy:** 18 grudnia 2026 r.

Analiza obejmuje działającą bazę PostgreSQL 19, definicje obiektów w [zrzucie schematu](../db/schema.dump.sql), [dokumentację bazy](DATABASE.md) oraz sposób korzystania z bazy przez [aplikację](../repository.go). Zapytania do działającej bazy wykonano wyłącznie w trybie odczytu przez Monujo MCP.

Sprawdzono 2193 transakcje oraz 42 otwarte pozycje.

## Podsumowanie

| Priorytet | Obszar | Problem |
| --- | --- | --- |
| Wysoki | `portfolios_ext` | Pomijanie gotówki w wycenie portfela, również w aktualnych danych |
| Wysoki | `portfolios_ext` | Nieproporcjonalne przypisywanie kosztów do okresów |
| Wysoki | `annual_range` | Brak definicji okresu na rok 2027 |
| Wysoki | `owned_stocks` | Możliwość wielokrotnego naliczenia korekty ceny |
| Średni | `portfolios_ext` | Niespójne traktowanie kosztów i przychodów operacji finansowych |
| Średni | `latest_quotes`, `owned_stocks` | Brak kontroli aktualności i kompletności wyceny |
| Średni | Schemat | Brak części ograniczeń integralności |

## 1. Błędna wycena portfela

W `portfolios_ext.estimated_value` funkcja `COALESCE` obejmuje całe wyrażenie obliczające saldo gotówki. Brak danych z jednej tabeli powoduje wyzerowanie całego składnika wyceny. Samo pole `cache_value` może z kolei zwracać `NULL` w przypadku braku operacji finansowych.

| Portfel | Obserwacja |
| --- | --- |
| 15 | Saldo gotówki wynosi 8363 PLN, a `estimated_value` wynosi 0 PLN. Portfel nie ma transakcji. |
| 3 | Portfel ma transakcje i otwarte pozycje, ale nie ma operacji finansowych. Wycena pomija bilans przepływów wynikających z transakcji. |
| 7 i 8 | Portfele mają transakcje i nie mają operacji finansowych. `cache_value` zwraca `NULL`, a `estimated_value` wynosi zero. |

Należy ujednolicić definicję salda gotówki i wartości portfela oraz obsługiwać brak poszczególnych składników. W przypadku niekompletnej historii operacji finansowych rzeczywiste saldo rachunku wymaga potwierdzenia z dokumentami źródłowymi.

[Obliczenia salda i wyceny](../db/schema.dump.sql#L521)

## 2. Prowizje i podatki w wynikach okresowych

Obliczenia `annual_balance` i `month_balance` przypisują pełną prowizję i podatek transakcji do okresu, nawet jeśli w danym okresie zamknięto tylko część partii. Koszt jednej transakcji może być zatem uwzględniony w kilku okresach. Ponadto lista transakcji, których koszty są sumowane, uwzględnia lustrzane rekordy `disposals` z `disposed = false`, przez co może obejmować transakcje zamykające pozycje w innym okresie.

Dla zakupu 100 akcji z prowizją 20 PLN sprzedaż 10 akcji powoduje przypisanie pełnych 20 PLN do wyniku okresu. Przy proporcjonalnym przypisaniu kosztu zakupu przypadałyby na tę sprzedaż 2 PLN.

W aktualnych danych dla portfela 1 obliczony wynik roczny zmienia się z 4169,70 PLN na 4173,65 PLN przy proporcjonalnym przypisaniu prowizji i podatków do zamykanych ilości. Konwencję przypisywania poszczególnych rodzajów kosztów należy potwierdzić przed zmianą.

[Obliczanie wyników okresowych](../db/schema.dump.sql#L443)

## 3. Okresy raportowe

Tabela `annual_range` zawiera wpisy dla lat 2017–2026. Okres na 2026 rok ma postać `[2025-12-28,2026-12-28)`. Oznacza to, że transakcje od 28 grudnia nie mieszczą się już w aktualnie wybieranym zakresie. Od 1 stycznia 2027 `annual_balance` będzie zwracać zero, dopóki nie zostanie dodany wpis na 2027 rok.

Należy ustalić regułę tworzenia zakresów i zapewnić dostępność okresów na kolejne lata. Dotychczasowe zakresy odbiegają od lat kalendarzowych, więc wymagają zachowania przyjętej konwencji raportowania.

## 4. Korekty ceny w `owned_stocks`

Korekty ceny są sumowane przed połączeniem z widokiem `disposals`, jednak następnie widok ponownie sumuje tę samą wartość po połączeniu. Korekta wynosząca 2 PLN na akcję, powielona przez trzy rekordy rozliczeń danej transakcji, zostanie uwzględniona jako 6 PLN na akcję.

Na dzień analizy żadna otwarta transakcja z korektami nie była dotknięta tym konkretnym błędem. Istnieje 26 otwartych transakcji z korektami.

Widok wykorzystuje kurs walutowy pierwotnego zakupu do przeliczenia korekt i ignoruje `price_adjustments.exchange_rate`. Dla dwóch otwartych transakcji ASML.US (4160 i 4173) zapisane kursy dają inne wartości korekt w walucie bazowej. Znaczenie kursu korekty oraz istniejących wartości domyślnych `1` wymaga potwierdzenia.

Widok uwzględnia także korekty z przyszłą datą. Brak zabezpieczenia przed zerowym kosztem skorygowanym może spowodować błąd dzielenia przez zero w polach procentowych.

Rozwiązanie powinno niezależnie agregować rozliczenia ilościowe i korekty do jednego rekordu na transakcję. Następnie należy połączyć wyniki i bezpiecznie obliczyć wartości procentowe.

[Definicja skorygowanej ceny](../db/schema.dump.sql#L725)

## 5. Notowania i kursy walut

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

## 6. Operacje finansowe

Definicje salda gotówki i zysku w `portfolios_ext` stosują różne zasady rozliczania operacji finansowych.

- `cache_value` i `estimated_value` pomijają `operations.tax`, podczas gdy `estimated_gain_costs_inc` odlicza podatki od dywidend i odsetek obligacji.
- `estimated_gain_costs_inc` pomija prowizje od wpłat. W danych istnieje sześć takich prowizji o łącznej wartości 137 PLN.
- `compounding` zwiększa saldo gotówki, ale jego wartość i podatek są pomijane przy obliczaniu zysku. W bazie występuje 40 takich operacji.
- `estimated_gain_costs_inc` może zwrócić `NULL`, gdy portfel nie posiada transakcji.

Przed zmianą trzeba potwierdzić, czy `operations.value` oznacza kwotę brutto czy netto, oraz czy `compounding` reprezentuje przychód z odsetek. Następnie należy zastosować spójną konwencję dla salda i wyników finansowych.

[Definicja wyników portfela](../db/schema.dump.sql#L392)

## 7. Integralność i wydajność schematu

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

1. Ujednolicić saldo gotówki, wartość portfela i zysk, potwierdzając konwencję kwot brutto oraz netto.
2. Poprawić przypisanie kosztów do okresów i uzupełnić obsługę `annual_range`.
3. Poprawić naliczanie korekt i przeliczanie walut oraz obsługę brakujących i nieaktualnych notowań.
4. Uzupełnić ograniczenia integralności i potrzebne indeksy, zweryfikować daty transakcji BTCUSD, zaktualizować dokumentację oraz wygenerować zrzut schematu po zatwierdzeniu zmian.

Model danych wykorzystuje odpowiednie typy `numeric` do przechowywania wartości finansowych i ilości instrumentów. Największe problemy dotyczą formuł agregujących wyniki finansowe. Ich poprawienie jest możliwe w ramach istniejącego modelu danych.

Analiza nie obejmowała modyfikacji danych ani schematu.
