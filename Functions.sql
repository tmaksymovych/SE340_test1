
-- leave first 6 and last 4 credit card numbers
CREATE OR REPLACE FUNCTION mask_card_number(p_card_number VARCHAR)
RETURNS VARCHAR
LANGUAGE plpgsql IMMUTABLE STRICT -- using immutable, cause the result depends solely on the input parameters
AS $$
BEGIN
    IF length(p_card_number) < 10 THEN
        RETURN p_card_number;
    END IF;

    RETURN substring(p_card_number from 1 for 6) ||
           repeat('*', length(p_card_number) - 10) ||
           substring(p_card_number from length(p_card_number) - 3 for 4);
END;
$$;


CREATE OR REPLACE FUNCTION get_customer_age(p_customer_id BIGINT) -- bigint because there can be huge amount of customers
RETURNS INT
LANGUAGE plpgsql STABLE STRICT -- cannot modify + return same answer inside one query(cash it)
AS $$
DECLARE
    v_age INT;
BEGIN
    SELECT EXTRACT(YEAR FROM age(birth_date)) INTO v_age
    FROM customers
    WHERE customer_id = p_customer_id;

    RETURN COALESCE(v_age, 0);
END;
$$;


CREATE OR REPLACE FUNCTION is_high_risk_country(p_country_code CHAR(2))
RETURNS BOOLEAN
LANGUAGE plpgsql IMMUTABLE STRICT
AS $$
BEGIN
    RETURN p_country_code IN ('CY', 'PA', 'BS', 'KY', 'VG', 'SY', 'IR');
END;
$$;


-- only alife transacions during the day
CREATE OR REPLACE FUNCTION calculate_customer_daily_volume(p_customer_id BIGINT, p_target_date DATE)
RETURNS DECIMAL(15,2)
LANGUAGE plpgsql STABLE STRICT -- with null instead of "p_customer_id" returns Null immediately
AS $$
DECLARE
    v_total_volume DECIMAL(15,2);
BEGIN
    SELECT COALESCE(SUM(t.amount), 0.00) INTO v_total_volume -- первое null значение переводит в 0ю00
    FROM transactions t
    JOIN accounts a ON t.account_id = a.account_id
    WHERE a.customer_id = p_customer_id
      AND DATE(t.transaction_at) = p_target_date
      AND t.status IN ('APPROVED', 'PENDING', 'FLAGGED');

    RETURN v_total_volume;
END;
$$;

CREATE OR REPLACE FUNCTION convert_to_base_usd(p_amount DECIMAL, p_currency CHAR(3), p_target_date DATE)
RETURNS DECIMAL(15,2)
LANGUAGE plpgsql STABLE STRICT
AS $$
DECLARE
    v_rate DECIMAL(15, 6);
    v_result DECIMAL(15, 2);
BEGIN
    IF p_currency = 'USD' THEN
        RETURN p_amount;
    END IF;

    SELECT rate_to_usd INTO v_rate
    FROM public.exchange_rates
    WHERE currency = p_currency
      AND effective_date <= p_target_date
    ORDER BY effective_date DESC
    LIMIT 1;

    IF v_rate IS NULL THEN
        RAISE EXCEPTION 'Exchange rate not found for currency % on or before %', p_currency, p_target_date;
    END IF;
    v_result := ROUND(p_amount * v_rate, 2);

    RETURN v_result;
END;
$$;


-- risk score calculations
CREATE OR REPLACE FUNCTION calculate_transaction_risk_score(p_transaction_id BIGINT)
RETURNS INT
LANGUAGE plpgsql STABLE STRICT
AS $$
DECLARE
    v_trx RECORD;
    v_customer RECORD;
    v_score INT := 0;
    v_recent_tx_count INT;
BEGIN
    -- recieve transactions data and client id though account_id
    SELECT t.*, a.customer_id INTO v_trx
    FROM transactions t
    JOIN accounts a ON t.account_id = a.account_id
    WHERE t.transaction_id = p_transaction_id;

    IF NOT FOUND THEN
        RETURN 0;
    END IF;

    -- collect all customer info from table
    SELECT * INTO v_customer
    FROM customers
    WHERE customer_id = v_trx.customer_id;

    -- 1. if merchant country diff from your
    IF v_trx.merchant_country != v_customer.country_code THEN
        v_score := v_score + 15;
    END IF;

    -- 2. country with hugh risk
    IF is_high_risk_country(v_trx.merchant_country) THEN
        v_score := v_score + 30;
    END IF;

    -- 3. activity at night
    IF EXTRACT(HOUR FROM v_trx.transaction_at) BETWEEN 0 AND 5 THEN
        v_score := v_score + 20;
    END IF;

    -- 4. more th
    IF convert_to_base_usd(v_trx.amount, v_trx.currency, DATE(v_trx.transaction_at)) > 5000 THEN
        v_score := v_score + 25;
    END IF;

    -- 5. count transactions amount by transaction id over last 24 hours
    SELECT COUNT(*) INTO v_recent_tx_count
    FROM transactions
    WHERE account_id = v_trx.account_id
      AND transaction_at >= v_trx.transaction_at - INTERVAL '24 hours'
      AND transaction_id != p_transaction_id;

    IF v_recent_tx_count > 3 THEN
        -- for every transaction above 3rd add score
        v_score := v_score + ((v_recent_tx_count - 3) * 10);
    END IF;

    IF v_score > 100 THEN
        v_score := 100;
    END IF;

    RETURN v_score;
END;
$$;

CREATE OR REPLACE PROCEDURE freeze_account(p_account_id BIGINT)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE accounts
    SET status = 'FROZEN'
    WHERE account_id = p_account_id;

    -- no commits here, so i can safely use it inside other transactions
END;
$$;

CREATE OR REPLACE PROCEDURE create_fraud_alert(p_transaction_id BIGINT, p_reason TEXT, p_risk_score INT)
LANGUAGE plpgsql
AS $$
DECLARE
    v_account_id BIGINT; -- 1. declare var to save account id
BEGIN
    INSERT INTO fraud_alerts (transaction_id, reason, risk_score)
    VALUES (p_transaction_id, p_reason, p_risk_score);

    -- if score == 100: freeze acc immediately
    IF p_risk_score = 100 THEN

        SELECT account_id INTO v_account_id
        FROM transactions
        WHERE transaction_id = p_transaction_id;

        CALL freeze_account(v_account_id);
    END IF;
END;
$$;


-- approve all transactions with score < 30 thta appeared in one hour
CREATE OR REPLACE PROCEDURE approve_pending_transactions()
LANGUAGE plpgsql
AS $$
DECLARE
    v_trx RECORD;
    v_count INT := 0;
BEGIN
    -- search for PENDING transactions with score <= 30
    FOR v_trx IN
        SELECT transaction_id
        FROM transactions
        WHERE status = 'PENDING' AND risk_score <= 30
    LOOP
        -- update status
        UPDATE transactions
        SET status = 'APPROVED'
        WHERE transaction_id = v_trx.transaction_id;

        v_count := v_count + 1;

        --approving every 1000 transactions in PENDING list
        IF v_count % 1000 = 0 THEN
            COMMIT;
        END IF;
    END LOOP;

    -- Коммитим остатки
    COMMIT;
END;
$$;


CREATE OR REPLACE PROCEDURE process_transaction(p_transaction_id BIGINT)
LANGUAGE plpgsql
AS $$
DECLARE
    v_score INT;
    v_current_status VARCHAR;
BEGIN
    -- 1. sum risk using "calculate_transaction_risk_score()"
    v_score := calculate_transaction_risk_score(p_transaction_id);

    -- 2. collect status
    SELECT status INTO v_current_status
    FROM transactions WHERE transaction_id = p_transaction_id;

    IF v_current_status != 'PENDING' THEN
        RETURN;
    END IF;

    -- 3. main logic
    IF v_score <= 30 THEN
        UPDATE transactions SET status = 'APPROVED', risk_score = v_score WHERE transaction_id = p_transaction_id;
    ELSIF v_score <= 70 THEN
        UPDATE transactions SET status = 'FLAGGED', risk_score = v_score WHERE transaction_id = p_transaction_id;
    ELSE
        -- making alert via "create_fraud_alert()"when score > 70
        UPDATE transactions SET status = 'DECLINED', risk_score = v_score WHERE transaction_id = p_transaction_id;
        CALL create_fraud_alert(p_transaction_id, 'High risk score detected during processing', v_score);
    END IF;
END;
$$;