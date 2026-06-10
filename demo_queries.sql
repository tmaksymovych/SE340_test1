-- Query 1: Verify automated trigger-based risk evaluation and alert matching
SELECT
    t.transaction_id,
    a.account_number,
    t.amount,
    t.currency,
    t.merchant_country,
    t.status AS tx_status,
    t.risk_score,
    fa.alert_id,
    fa.reason AS alert_reason,
    fa.alert_status
FROM transactions t
JOIN accounts a ON t.account_id = a.account_id
JOIN fraud_alerts fa ON t.transaction_id = fa.transaction_id
WHERE t.status IN ('FLAGGED', 'DECLINED')
ORDER BY t.risk_score DESC, t.transaction_at DESC
LIMIT 10;


-- Query 2: Extract specific lifecycle events from JSONB audit logs
SELECT
    audit_id,
    table_name,
    operation,
    -- Using ->> operator to extract text values from JSONB payload
    old_value->>'account_number' AS account_number,
    old_value->>'status' AS old_status,
    new_value->>'status' AS current_status,
    changed_at
FROM audit_log
WHERE table_name = 'accounts'
  AND new_value->>'status' = 'FROZEN'
ORDER BY changed_at DESC;

-- Query 3: Analyze customer behavioral risk tiers and current trends
SELECT
    customer_id,
    customer_full_name,
    total_transactions_count,
    lifetime_avg_risk_score,
    current_moving_risk_trend,
    total_triggered_alerts,
    customer_risk_tier
FROM vw_customer_risk_profile
WHERE customer_risk_tier = 'HIGH RISK'
ORDER BY current_moving_risk_trend DESC, total_triggered_alerts DESC;

-- Query 4: Aggregate financial and security metrics from the Materialized View
SELECT
    report_date,
    total_transactions,
    ROUND(total_amount_usd, 2) AS total_volume_usd,
    flagged_transactions_count AS suspicious_tx_count,
    ROUND(suspicious_amount_usd, 2) AS structural_fraud_volume_usd,
    average_risk_score AS daily_avg_risk,
    total_fraud_alerts,
    -- Displaying the array of intercepted customers for that day
    risky_customer_ids
FROM mv_daily_fraud_summary
ORDER BY report_date DESC;


SELECT * FROM mv_daily_fraud_summary;
























CREATE TABLE IF NOT EXISTS exchange_rates (
    rate_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    currency CHAR(3) NOT NULL,
    rate_to_usd DECIMAL(15, 6) NOT NULL,
    effective_date DATE NOT NULL
);

-- Закидываем дефолтный курс, если таблица пустая
INSERT INTO exchange_rates (currency, rate_to_usd, effective_date)
VALUES ('USD', 1.0, CURRENT_DATE)
ON CONFLICT DO NOTHING;