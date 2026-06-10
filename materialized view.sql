CREATE MATERIALIZED VIEW mv_daily_fraud_summary AS
SELECT
    DATE(t.transaction_at) AS report_date,
    COUNT(t.transaction_id) AS total_transactions,

    SUM(convert_to_base_usd(t.amount, t.currency, DATE(t.transaction_at))) AS total_amount_usd,

    COUNT(t.transaction_id) FILTER (WHERE t.status IN ('FLAGGED', 'DECLINED')) AS flagged_transactions_count,
    COALESCE(SUM(convert_to_base_usd(t.amount, t.currency, DATE(t.transaction_at))) FILTER (WHERE t.status IN ('FLAGGED', 'DECLINED')), 0) AS suspicious_amount_usd,

    ROUND(AVG(t.risk_score), 2) AS average_risk_score,
    COUNT(fa.alert_id) AS total_fraud_alerts,

    ARRAY_AGG(DISTINCT a.customer_id) FILTER (WHERE t.status IN ('FLAGGED', 'DECLINED')) AS risky_customer_ids

FROM transactions t
JOIN accounts a ON t.account_id = a.account_id
LEFT JOIN fraud_alerts fa ON t.transaction_id = fa.transaction_id
GROUP BY DATE(t.transaction_at)
WITH DATA; -- force database to collect data RIGHT NOW!!!!!

REFRESH MATERIALIZED VIEW mv_daily_fraud_summary;

CREATE UNIQUE INDEX idx_mv_daily_summary_date ON mv_daily_fraud_summary(report_date);


SELECT tablename FROM pg_tables WHERE tablename = 'exchange_rates';