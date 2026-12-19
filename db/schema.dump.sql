--
-- PostgreSQL database dump
--

\restrict gdR3YGlUwqATwXr7IkElNInat0ncBSYjpfM8kEfGL9b57iPrT2x9L0d7jPDOhb8

-- Dumped from database version 19.0 (Postgres.app)
-- Dumped by pg_dump version 19.0 (Postgres.app)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: btree_gin; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS btree_gin WITH SCHEMA public;


--
-- Name: EXTENSION btree_gin; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION btree_gin IS 'support for indexing common datatypes in GIN';


--
-- Name: btree_gist; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;


--
-- Name: EXTENSION btree_gist; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION btree_gist IS 'support for indexing common datatypes in GiST';


--
-- Name: citext; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS citext WITH SCHEMA public;


--
-- Name: EXTENSION citext; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION citext IS 'data type for case-insensitive character strings';


--
-- Name: cube; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS cube WITH SCHEMA public;


--
-- Name: EXTENSION cube; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION cube IS 'data type for multidimensional cubes';


--
-- Name: currency; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.currency AS ENUM (
    'PLN',
    'USD',
    'EUR'
);


--
-- Name: financing_operation; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.financing_operation AS ENUM (
    'deposit',
    'withdraw',
    'dividend',
    'bond interest',
    'compounding'
);


--
-- Name: quotes_source; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.quotes_source AS ENUM (
    'alphavantage',
    'bankier',
    'generali',
    'eodhd'
);


--
-- Name: agg_first(anyarray, anyelement, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.agg_first(p_state anyarray, p_new_element anyelement, p_limit integer) RETURNS anyarray
    LANGUAGE sql
    AS $$
select case
    when coalesce( array_length( p_state, 1 ), 0 ) < p_limit
         then p_state || p_new_element
    else p_state
     end;
$$;


--
-- Name: latest_quotes_before_insert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.latest_quotes_before_insert() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
                    BEGIN
                        DELETE FROM latest_quotes where "ticker" = NEW."ticker";
                        RETURN NEW;
                    END;
                    $$;


--
-- Name: quotes_before_insert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.quotes_before_insert() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
                    BEGIN
                        DELETE FROM quotes where "ticker" = NEW."ticker" AND "date" = NEW."date";
                        RETURN NEW;
                    END;
                    $$;


--
-- Name: sync_transaction_funding(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_transaction_funding() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    fund_transaction boolean;
    amount numeric;
BEGIN
    SELECT p.automatic_funding INTO fund_transaction
    FROM public.portfolios p
    WHERE p.portfolio_id = NEW.portfolio_id;

    IF TG_OP = 'UPDATE' THEN
        IF NEW.portfolio_id = OLD.portfolio_id THEN
            -- A mode change applies to new trades. Keep existing linked
            -- movements synchronized without funding historical manual trades.
            SELECT EXISTS (
                SELECT 1 FROM public.operations o
                WHERE o.transaction_id = NEW.transaction_id
            ) INTO fund_transaction;
        ELSIF NOT fund_transaction THEN
            DELETE FROM public.operations WHERE transaction_id = NEW.transaction_id;
        END IF;
    END IF;

    IF NOT fund_transaction THEN
        RETURN NEW;
    END IF;

    SELECT NEW.shares * NEW.price * NEW.exchange_rate
           * COALESCE((SELECT s.leverage FROM public.securities s WHERE s.ticker = NEW.ticker), 1)
           + NEW.commision
    INTO amount;

    INSERT INTO public.operations (
        portfolio_id, date, type, value, description, commision, transaction_id
    )
    VALUES (
        NEW.portfolio_id,
        NEW.date,
        CASE WHEN amount > 0 OR (amount = 0 AND NEW.shares > 0)
             THEN 'deposit'::public.financing_operation
             ELSE 'withdraw'::public.financing_operation END,
        abs(amount),
        format('Automatic cash flow for transaction %s', NEW.transaction_id),
        0,
        NEW.transaction_id
    )
    ON CONFLICT (transaction_id) DO UPDATE
    SET portfolio_id = EXCLUDED.portfolio_id,
        date = EXCLUDED.date,
        type = EXCLUDED.type,
        value = EXCLUDED.value,
        description = EXCLUDED.description,
        commision = EXCLUDED.commision;

    RETURN NEW;
END;
$$;


--
-- Name: first(anyelement, integer); Type: AGGREGATE; Schema: public; Owner: -
--

CREATE AGGREGATE public.first(anyelement, integer) (
    SFUNC = public.agg_first,
    STYPE = anyarray,
    INITCOND = '{}'
);


SET default_table_access_method = heap;

--
-- Name: annual_range; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.annual_range (
    year smallint NOT NULL,
    range daterange NOT NULL
);


--
-- Name: currencies; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.currencies AS
 SELECT e.enumlabel AS currency
   FROM (pg_type t
     JOIN pg_enum e ON ((t.oid = e.enumtypid)))
  WHERE (t.typname = 'currency'::name);


--
-- Name: transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transactions (
    transaction_id integer NOT NULL,
    portfolio_id integer NOT NULL,
    date date NOT NULL,
    ticker character(12) NOT NULL,
    price numeric NOT NULL,
    currency public.currency NOT NULL,
    shares numeric NOT NULL,
    commision numeric NOT NULL,
    exchange_rate numeric NOT NULL,
    price_alt numeric,
    CONSTRAINT transactions_commision_check CHECK ((commision >= (0)::numeric)),
    CONSTRAINT transactions_exchange_rate_check CHECK ((exchange_rate > (0)::numeric)),
    CONSTRAINT transactions_price_check CHECK ((price > (0)::numeric)),
    CONSTRAINT transactions_shares_check CHECK ((shares <> (0)::numeric))
);


--
-- Name: disposals; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.disposals AS
 WITH cumulative_quantities AS (
         SELECT transactions.transaction_id,
            transactions.portfolio_id,
            transactions.ticker,
            transactions.date,
            transactions.shares,
            sum(abs(transactions.shares)) OVER (PARTITION BY transactions.portfolio_id, transactions.ticker, (sign(transactions.shares)) ORDER BY transactions.date, transactions.transaction_id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS end_quantity
           FROM public.transactions
        ), quantity_ranges AS (
         SELECT cumulative_quantities.transaction_id,
            cumulative_quantities.portfolio_id,
            cumulative_quantities.ticker,
            cumulative_quantities.date,
            cumulative_quantities.shares,
            (cumulative_quantities.end_quantity - abs(cumulative_quantities.shares)) AS start_quantity,
            cumulative_quantities.end_quantity
           FROM cumulative_quantities
        ), matches AS (
         SELECT
                CASE
                    WHEN (ROW(b.date, b.transaction_id) < ROW(s.date, s.transaction_id)) THEN b.transaction_id
                    ELSE s.transaction_id
                END AS in_transaction_id,
                CASE
                    WHEN (ROW(b.date, b.transaction_id) < ROW(s.date, s.transaction_id)) THEN s.transaction_id
                    ELSE b.transaction_id
                END AS out_transaction_id,
            ((
                CASE
                    WHEN (ROW(b.date, b.transaction_id) < ROW(s.date, s.transaction_id)) THEN 1
                    ELSE '-1'::integer
                END)::numeric * (LEAST(b.end_quantity, s.end_quantity) - GREATEST(b.start_quantity, s.start_quantity))) AS disposed_shares
           FROM (quantity_ranges b
             JOIN quantity_ranges s ON (((b.portfolio_id = s.portfolio_id) AND (b.ticker = s.ticker) AND (b.shares > (0)::numeric) AND (s.shares < (0)::numeric) AND (b.end_quantity > s.start_quantity) AND (s.end_quantity > b.start_quantity))))
        )
 SELECT matches.in_transaction_id,
    matches.out_transaction_id,
    matches.disposed_shares,
    true AS disposed
   FROM matches
UNION ALL
 SELECT matches.out_transaction_id AS in_transaction_id,
    matches.in_transaction_id AS out_transaction_id,
    (- matches.disposed_shares) AS disposed_shares,
    false AS disposed
   FROM matches;


--
-- Name: financial_operation_types; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.financial_operation_types AS
 SELECT e.enumlabel AS type
   FROM (pg_type t
     JOIN pg_enum e ON ((t.oid = e.enumtypid)))
  WHERE (t.typname = 'financing_operation'::name);


--
-- Name: latest_quotes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.latest_quotes (
    ticker character(12) NOT NULL,
    date date NOT NULL,
    open numeric,
    high numeric,
    low numeric,
    close numeric,
    volume bigint,
    openint bigint
);


--
-- Name: operations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.operations (
    operation_id integer NOT NULL,
    portfolio_id integer NOT NULL,
    date date NOT NULL,
    type public.financing_operation NOT NULL,
    value numeric,
    description character varying(128),
    commision numeric DEFAULT 0 NOT NULL,
    transaction_id integer
);


--
-- Name: operations_operation_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.operations_operation_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: operations_operation_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.operations_operation_id_seq OWNED BY public.operations.operation_id;


--
-- Name: owned_stocks; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.owned_stocks AS
SELECT
    NULL::integer AS portfolio_id,
    NULL::character varying(128) AS portfolio_name,
    NULL::character(12) AS ticker,
    NULL::character varying(128) AS short_name,
    NULL::character varying(8) AS market,
    NULL::numeric AS shares,
    NULL::numeric AS last_price,
    NULL::public.currency AS currency,
    NULL::numeric AS exchange_rate,
    NULL::numeric AS last_price_base_currency,
    NULL::numeric AS average_price,
    NULL::numeric AS average_price_base_currency,
    NULL::numeric AS leverage,
    NULL::numeric AS gain,
    NULL::numeric AS percentage_gain,
    NULL::numeric AS gain_base_currency,
    NULL::numeric AS percentage_gain_base_currency,
    NULL::numeric AS market_value,
    NULL::numeric AS market_value_base_currency,
    NULL::numeric AS investment_base_currency,
    NULL::numeric AS average_price_adjusted,
    NULL::numeric AS gain_adjusted,
    NULL::numeric AS percentage_gain_adjusted,
    NULL::numeric AS gain_adjusted_base_currency,
    NULL::numeric AS percentage_gain_adjusted_base_currency;


--
-- Name: portfolios; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.portfolios (
    portfolio_id integer NOT NULL,
    name character varying(128) NOT NULL,
    currency public.currency NOT NULL,
    automatic_funding boolean DEFAULT false NOT NULL
);


--
-- Name: securities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.securities (
    ticker character(12) NOT NULL,
    short_name character varying(128) NOT NULL,
    full_name character varying(128) NOT NULL,
    market character varying(8) NOT NULL,
    leverage numeric DEFAULT 1 NOT NULL,
    quotes_source public.quotes_source NOT NULL,
    provider_ticker text
);


--
-- Name: portfolios_ext; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.portfolios_ext AS
 WITH cache AS (
         SELECT o.portfolio_id,
            sum(
                CASE
                    WHEN (o.type = 'withdraw'::public.financing_operation) THEN (- o.value)
                    ELSE o.value
                END) AS value,
            sum(o.commision) AS commision
           FROM public.operations o
          GROUP BY o.portfolio_id
        ), dividend AS (
         SELECT o.portfolio_id,
            sum(o.value) AS value,
            sum(o.commision) AS commision
           FROM public.operations o
          WHERE (o.type = 'dividend'::public.financing_operation)
          GROUP BY o.portfolio_id
        ), bondinterest AS (
         SELECT o.portfolio_id,
            sum(o.value) AS value,
            sum(o.commision) AS commision
           FROM public.operations o
          WHERE (o.type = 'bond interest'::public.financing_operation)
          GROUP BY o.portfolio_id
        ), expenditure AS (
         SELECT t.portfolio_id,
            sum((((t.shares * t.price) * t.exchange_rate) * COALESCE(s.leverage, (1)::numeric))) AS value,
            sum(t.commision) AS commision
           FROM (public.transactions t
             LEFT JOIN public.securities s ON ((s.ticker = t.ticker)))
          GROUP BY t.portfolio_id
        ), gain_of_sold_shares AS (
         SELECT tin.portfolio_id,
            sum(((((d_1.disposed_shares * tout.price) * tout.exchange_rate) * COALESCE(s.leverage, (1)::numeric)) - (((d_1.disposed_shares * tin.price) * tin.exchange_rate) * COALESCE(s.leverage, (1)::numeric)))) AS value
           FROM (((public.disposals d_1
             JOIN public.transactions tin ON ((tin.transaction_id = d_1.in_transaction_id)))
             JOIN public.transactions tout ON ((tout.transaction_id = d_1.out_transaction_id)))
             LEFT JOIN public.securities s ON ((s.ticker = tin.ticker)))
          WHERE d_1.disposed
          GROUP BY tin.portfolio_id
        ), owned_shares_summary AS (
         SELECT s.portfolio_id,
            sum(s.gain_base_currency) AS gain_of_owned_shares,
            sum(s.market_value_base_currency) AS market_value_base_currency
           FROM public.owned_stocks s
          GROUP BY s.portfolio_id
        ), annual_balance AS (
         WITH annual_disposals AS (
                 SELECT d_1.in_transaction_id,
                    d_1.out_transaction_id,
                    d_1.disposed_shares,
                    d_1.disposed
                   FROM ((public.disposals d_1
                     JOIN public.transactions tout ON ((d_1.out_transaction_id = tout.transaction_id)))
                     JOIN public.annual_range ar_1 ON (((ar_1.range @> tout.date) AND (ar_1.year = (EXTRACT(year FROM CURRENT_DATE))::smallint))))
                ), annual_transactions AS (
                 SELECT annual_disposals.in_transaction_id AS transaction_id
                   FROM annual_disposals
                UNION
                 SELECT annual_disposals.out_transaction_id AS transaction_id
                   FROM annual_disposals
                ), annual_costs AS (
                 SELECT t.portfolio_id,
                    sum(t.commision) AS commision
                   FROM (public.transactions t
                     JOIN annual_transactions at ON ((at.transaction_id = t.transaction_id)))
                  GROUP BY t.portfolio_id
                ), annual_revenue AS (
                 SELECT tin.portfolio_id,
                    sum((((d_1.disposed_shares * tin.price) * tin.exchange_rate) * COALESCE(s.leverage, (1)::numeric))) AS outcome,
                    sum((((d_1.disposed_shares * tout.price) * tout.exchange_rate) * COALESCE(s.leverage, (1)::numeric))) AS income
                   FROM (((annual_disposals d_1
                     JOIN public.transactions tout ON ((tout.transaction_id = d_1.out_transaction_id)))
                     JOIN public.transactions tin ON ((tin.transaction_id = d_1.in_transaction_id)))
                     LEFT JOIN public.securities s ON ((s.ticker = tin.ticker)))
                  WHERE d_1.disposed
                  GROUP BY tin.portfolio_id
                )
         SELECT ar.portfolio_id,
            (ar.outcome + ac.commision) AS outcome,
            ar.income
           FROM (annual_revenue ar
             JOIN annual_costs ac ON ((ac.portfolio_id = ar.portfolio_id)))
        ), month_balance AS (
         WITH month_disposals AS (
                 SELECT d_1.in_transaction_id,
                    d_1.out_transaction_id,
                    d_1.disposed_shares,
                    d_1.disposed
                   FROM (public.disposals d_1
                     JOIN public.transactions tout ON (((d_1.out_transaction_id = tout.transaction_id) AND (EXTRACT(year FROM tout.date) = EXTRACT(year FROM CURRENT_DATE)) AND (EXTRACT(month FROM tout.date) = EXTRACT(month FROM CURRENT_DATE)))))
                ), month_transactions AS (
                 SELECT month_disposals.in_transaction_id AS transaction_id
                   FROM month_disposals
                UNION
                 SELECT month_disposals.out_transaction_id AS transaction_id
                   FROM month_disposals
                ), month_costs AS (
                 SELECT t.portfolio_id,
                    sum(t.commision) AS commision
                   FROM (public.transactions t
                     JOIN month_transactions mt ON ((mt.transaction_id = t.transaction_id)))
                  GROUP BY t.portfolio_id
                ), month_revenue AS (
                 SELECT tin.portfolio_id,
                    sum((((d_1.disposed_shares * tin.price) * tin.exchange_rate) * COALESCE(s.leverage, (1)::numeric))) AS outcome,
                    sum((((d_1.disposed_shares * tout.price) * tout.exchange_rate) * COALESCE(s.leverage, (1)::numeric))) AS income
                   FROM (((month_disposals d_1
                     JOIN public.transactions tout ON ((tout.transaction_id = d_1.out_transaction_id)))
                     JOIN public.transactions tin ON ((tin.transaction_id = d_1.in_transaction_id)))
                     LEFT JOIN public.securities s ON ((s.ticker = tin.ticker)))
                  WHERE d_1.disposed
                  GROUP BY tin.portfolio_id
                )
         SELECT mr.portfolio_id,
            (mr.outcome + mc.commision) AS outcome,
            mr.income
           FROM (month_revenue mr
             JOIN month_costs mc ON ((mc.portfolio_id = mr.portfolio_id)))
        )
 SELECT p.portfolio_id,
    p.name,
    p.currency,
    cb.value AS cache_value,
    round(gss.value, 2) AS gain_of_sold_shares,
    e.commision,
    round(oss.gain_of_owned_shares, 2) AS gain_of_owned_shares,
    round((((COALESCE(gss.value, (0)::numeric) + COALESCE(oss.gain_of_owned_shares, (0)::numeric)) + COALESCE(d.value, (0)::numeric)) + COALESCE(bi.value, (0)::numeric)), 2) AS estimated_gain,
    round(((((((COALESCE(gss.value, (0)::numeric) + COALESCE(oss.gain_of_owned_shares, (0)::numeric)) + COALESCE(d.value, (0)::numeric)) + COALESCE(bi.value, (0)::numeric)) - e.commision) - COALESCE(d.commision, (0)::numeric)) - COALESCE(bi.commision, (0)::numeric)), 2) AS estimated_gain_costs_inc,
    (cb.value + COALESCE(oss.market_value_base_currency, (0)::numeric)) AS estimated_value,
    COALESCE(round((ab.income - ab.outcome), 2), (0)::numeric) AS annual_balance,
    COALESCE(round((mb.income - mb.outcome), 2), (0)::numeric) AS month_balance
   FROM (((((((((public.portfolios p
     LEFT JOIN cache c ON ((c.portfolio_id = p.portfolio_id)))
     LEFT JOIN dividend d ON ((d.portfolio_id = p.portfolio_id)))
     LEFT JOIN bondinterest bi ON ((bi.portfolio_id = p.portfolio_id)))
     LEFT JOIN expenditure e ON ((e.portfolio_id = p.portfolio_id)))
     LEFT JOIN gain_of_sold_shares gss ON ((gss.portfolio_id = p.portfolio_id)))
     LEFT JOIN owned_shares_summary oss ON ((oss.portfolio_id = p.portfolio_id)))
     LEFT JOIN annual_balance ab ON ((ab.portfolio_id = p.portfolio_id)))
     LEFT JOIN month_balance mb ON ((mb.portfolio_id = p.portfolio_id)))
     CROSS JOIN LATERAL ( SELECT round((((COALESCE(c.value, (0)::numeric) - COALESCE(c.commision, (0)::numeric)) - COALESCE(e.value, (0)::numeric)) - COALESCE(e.commision, (0)::numeric)), 2) AS value) cb);


--
-- Name: portfolios_portfolio_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.portfolios_portfolio_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: portfolios_portfolio_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.portfolios_portfolio_id_seq OWNED BY public.portfolios.portfolio_id;


--
-- Name: price_adjustments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.price_adjustments (
    price_adjustment_id integer NOT NULL,
    transaction_id integer NOT NULL,
    date date NOT NULL,
    adjustment numeric NOT NULL,
    exchange_rate numeric DEFAULT 1
);


--
-- Name: price_adjustments_price_adjustment_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.price_adjustments_price_adjustment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: price_adjustments_price_adjustment_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.price_adjustments_price_adjustment_id_seq OWNED BY public.price_adjustments.price_adjustment_id;


--
-- Name: quotes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.quotes (
    ticker character(12) NOT NULL,
    date date NOT NULL,
    open numeric,
    high numeric,
    low numeric,
    close numeric,
    volume bigint,
    openint bigint
);


--
-- Name: transactions_transaction_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.transactions_transaction_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: transactions_transaction_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.transactions_transaction_id_seq OWNED BY public.transactions.transaction_id;


--
-- Name: operations operation_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.operations ALTER COLUMN operation_id SET DEFAULT nextval('public.operations_operation_id_seq'::regclass);


--
-- Name: portfolios portfolio_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.portfolios ALTER COLUMN portfolio_id SET DEFAULT nextval('public.portfolios_portfolio_id_seq'::regclass);


--
-- Name: price_adjustments price_adjustment_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_adjustments ALTER COLUMN price_adjustment_id SET DEFAULT nextval('public.price_adjustments_price_adjustment_id_seq'::regclass);


--
-- Name: transactions transaction_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions ALTER COLUMN transaction_id SET DEFAULT nextval('public.transactions_transaction_id_seq'::regclass);


--
-- Name: annual_range annual_range_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.annual_range
    ADD CONSTRAINT annual_range_pkey PRIMARY KEY (year);


--
-- Name: latest_quotes latest_quotes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.latest_quotes
    ADD CONSTRAINT latest_quotes_pkey PRIMARY KEY (ticker);


--
-- Name: operations operations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.operations
    ADD CONSTRAINT operations_pkey PRIMARY KEY (operation_id);


--
-- Name: operations operations_transaction_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.operations
    ADD CONSTRAINT operations_transaction_id_key UNIQUE (transaction_id);


--
-- Name: portfolios portfolios_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.portfolios
    ADD CONSTRAINT portfolios_pkey PRIMARY KEY (portfolio_id);


--
-- Name: price_adjustments price_adjustments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_adjustments
    ADD CONSTRAINT price_adjustments_pkey PRIMARY KEY (price_adjustment_id);


--
-- Name: quotes quotes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotes
    ADD CONSTRAINT quotes_pkey PRIMARY KEY (ticker, date);


--
-- Name: securities securities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.securities
    ADD CONSTRAINT securities_pkey PRIMARY KEY (ticker);


--
-- Name: transactions transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_pkey PRIMARY KEY (transaction_id);


--
-- Name: owned_stocks _RETURN; Type: RULE; Schema: public; Owner: -
--

CREATE OR REPLACE VIEW public.owned_stocks AS
 WITH remaining_shares AS (
         SELECT t.transaction_id,
            (t.shares - sum(COALESCE(d.disposed_shares, (0)::numeric))) AS shares,
            (t.price - sum(COALESCE(pa.adjustment, (0)::numeric))) AS price_adjusted,
            ((t.price * t.exchange_rate) - sum(COALESCE((pa.adjustment * t.exchange_rate), (0)::numeric))) AS price_adjusted_base_currency
           FROM ((public.transactions t
             LEFT JOIN public.disposals d ON ((t.transaction_id = d.in_transaction_id)))
             LEFT JOIN ( SELECT price_adjustments.transaction_id,
                    sum(price_adjustments.adjustment) AS adjustment
                   FROM public.price_adjustments
                  GROUP BY price_adjustments.transaction_id) pa ON ((pa.transaction_id = t.transaction_id)))
          GROUP BY t.transaction_id, t.shares
         HAVING ((t.shares - sum(COALESCE(d.disposed_shares, (0)::numeric))) <> (0)::numeric)
        ), owned_shares AS (
         SELECT t.portfolio_id,
            t.ticker,
            t.currency,
            sum(rs.shares) AS shares,
            sum(((rs.shares * t.price) * COALESCE(s_1.leverage, (1)::numeric))) AS expenditure,
            sum((((rs.shares * t.price) * t.exchange_rate) * COALESCE(s_1.leverage, (1)::numeric))) AS expenditure_base_currency,
            (sum((rs.shares * t.price)) / sum(rs.shares)) AS average_price,
            (sum(((rs.shares * t.price) * t.exchange_rate)) / sum(rs.shares)) AS average_price_base_currency,
            public.first(t.price, 1 ORDER BY t.date DESC, t.transaction_id DESC) AS last_purchase_price,
            (sum((rs.shares * rs.price_adjusted)) / sum(rs.shares)) AS average_price_adjusted,
            sum(((rs.shares * rs.price_adjusted) * COALESCE(s_1.leverage, (1)::numeric))) AS expenditure_adjusted,
            (sum((rs.shares * rs.price_adjusted_base_currency)) / sum(rs.shares)) AS average_price_adjusted_base_currency,
            sum(((rs.shares * rs.price_adjusted_base_currency) * COALESCE(s_1.leverage, (1)::numeric))) AS expenditure_adjusted_base_currency
           FROM ((public.transactions t
             JOIN remaining_shares rs ON ((rs.transaction_id = t.transaction_id)))
             LEFT JOIN public.securities s_1 ON ((s_1.ticker = t.ticker)))
          GROUP BY t.portfolio_id, t.ticker, t.currency
        )
 SELECT p.portfolio_id,
    p.name AS portfolio_name,
    os.ticker,
    s.short_name,
    s.market,
    os.shares,
    q.close AS last_price,
    os.currency,
        CASE
            WHEN (os.currency = p.currency) THEN (1)::numeric
            ELSE e.close
        END AS exchange_rate,
    (q.close *
        CASE
            WHEN (os.currency = p.currency) THEN (1)::numeric
            ELSE e.close
        END) AS last_price_base_currency,
    round(os.average_price, 2) AS average_price,
    round(os.average_price_base_currency, 2) AS average_price_base_currency,
    COALESCE(s.leverage, (1)::numeric) AS leverage,
    round((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) - os.expenditure), 2) AS gain,
    round((((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) - os.expenditure) / abs(os.expenditure)) * (100)::numeric), 2) AS percentage_gain,
    round(((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) *
        CASE
            WHEN (os.currency = p.currency) THEN (1)::numeric
            ELSE e.close
        END) - os.expenditure_base_currency), 2) AS gain_base_currency,
    round(((((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) *
        CASE
            WHEN (os.currency = p.currency) THEN (1)::numeric
            ELSE e.close
        END) - os.expenditure_base_currency) / abs(os.expenditure_base_currency)) * (100)::numeric), 2) AS percentage_gain_base_currency,
    round(((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)), 2) AS market_value,
    round((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) *
        CASE
            WHEN (os.currency = p.currency) THEN (1)::numeric
            ELSE e.close
        END), 2) AS market_value_base_currency,
    round(os.expenditure_base_currency, 2) AS investment_base_currency,
    round(os.average_price_adjusted, 2) AS average_price_adjusted,
    round((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) - os.expenditure_adjusted), 2) AS gain_adjusted,
    round((((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) - os.expenditure_adjusted) / abs(os.expenditure_adjusted)) * (100)::numeric), 2) AS percentage_gain_adjusted,
    round(((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) *
        CASE
            WHEN (os.currency = p.currency) THEN (1)::numeric
            ELSE e.close
        END) - os.expenditure_adjusted_base_currency), 2) AS gain_adjusted_base_currency,
    round(((((((os.shares * COALESCE(q.close, os.last_purchase_price[1])) * COALESCE(s.leverage, (1)::numeric)) *
        CASE
            WHEN (os.currency = p.currency) THEN (1)::numeric
            ELSE e.close
        END) - os.expenditure_adjusted_base_currency) / abs(os.expenditure_adjusted_base_currency)) * (100)::numeric), 2) AS percentage_gain_adjusted_base_currency
   FROM ((((owned_shares os
     JOIN public.portfolios p ON ((os.portfolio_id = p.portfolio_id)))
     LEFT JOIN public.securities s ON ((os.ticker = s.ticker)))
     LEFT JOIN public.latest_quotes q ON ((os.ticker = q.ticker)))
     LEFT JOIN public.latest_quotes e ON ((((e.ticker)::text = ((os.currency)::text || (p.currency)::text)) AND (os.currency <> p.currency))))
  ORDER BY p.portfolio_id;


--
-- Name: latest_quotes latest_quotes_before_insert_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER latest_quotes_before_insert_trigger BEFORE INSERT ON public.latest_quotes FOR EACH ROW EXECUTE FUNCTION public.latest_quotes_before_insert();


--
-- Name: quotes quotes_before_insert_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER quotes_before_insert_trigger BEFORE INSERT ON public.quotes FOR EACH ROW EXECUTE FUNCTION public.quotes_before_insert();


--
-- Name: transactions transactions_sync_funding; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER transactions_sync_funding AFTER INSERT OR UPDATE ON public.transactions FOR EACH ROW EXECUTE FUNCTION public.sync_transaction_funding();


--
-- Name: operations operations_portfolio_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.operations
    ADD CONSTRAINT operations_portfolio_id_fkey FOREIGN KEY (portfolio_id) REFERENCES public.portfolios(portfolio_id);


--
-- Name: operations operations_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.operations
    ADD CONSTRAINT operations_transaction_id_fkey FOREIGN KEY (transaction_id) REFERENCES public.transactions(transaction_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: price_adjustments price_adjustments_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_adjustments
    ADD CONSTRAINT price_adjustments_transaction_id_fkey FOREIGN KEY (transaction_id) REFERENCES public.transactions(transaction_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: transactions transactions_portfolio_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_portfolio_id_fkey FOREIGN KEY (portfolio_id) REFERENCES public.portfolios(portfolio_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- PostgreSQL database dump complete
--

\unrestrict gdR3YGlUwqATwXr7IkElNInat0ncBSYjpfM8kEfGL9b57iPrT2x9L0d7jPDOhb8

