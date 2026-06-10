CREATE OR REPLACE VIEW vw_customer_accounts AS
SELECT
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_full_name,
    c.email,
    c.country_code AS customer_country,
    a.account_id,
    a.account_number,
    a.currency,
    a.balance,
    a.status AS account_status,
    COUNT(cd.card_id) AS total_associated_cards
FROM customers c
JOIN accounts a ON c.customer_id = a.customer_id
LEFT JOIN cards cd ON a.account_id = cd.account_id
GROUP BY c.customer_id, c.first_name, c.last_name, c.email, c.country_code, a.account_id, a.account_number, a.currency, a.balance, a.status;

CREATE OR REPLACE VIEW vw_recent_transactions AS
SELECT
    t.transaction_id,
    vca.customer_full_name,
    vca.account_number,
    mask_card_number(c.card_number_hash) AS masked_card_number,
    t.amount,
    t.currency,
    -- Конвертируем в базовую валюту для быстрой оценки аналитиками
    convert_to_base_usd(t.amount, t.currency, DATE(t.transaction_at)) AS amount_in_usd,
    t.merchant_category,
    t.merchant_country,
    t.status AS transaction_status,
    t.risk_score,
    t.transaction_at
FROM transactions t
JOIN vw_customer_accounts vca ON t.account_id = vca.account_id
LEFT JOIN cards c ON t.card_id = c.card_id;

CREATE OR REPLACE VIEW vw_flagged_transactions AS
SELECT
    vrt.transaction_id,
    vrt.customer_full_name,
    vrt.amount,
    vrt.currency,
    vrt.amount_in_usd,
    vrt.risk_score,
    vrt.transaction_status,
    fa.reason AS fraud_alert_reason,
    fa.alert_status,
    vrt.transaction_at
FROM vw_recent_transactions vrt
JOIN fraud_alerts fa ON vrt.transaction_id = fa.transaction_id
WHERE vrt.transaction_status IN ('FLAGGED', 'DECLINED');


CREATE OR REPLACE VIEW vw_customer_risk_profile AS
WITH customer_tx_stats AS (
    SELECT
        a.customer_id,
        t.transaction_id,
        t.risk_score,
        -- Оконная функция: считаем среднее для конкретного клиента по его последним 3 транзакциям
        AVG(t.risk_score) OVER (
            PARTITION BY a.customer_id
            ORDER BY t.transaction_at
            ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
        ) AS rolling_avg_risk_3_tx,
        -- Считаем общее количество алертов на клиента через подзапрос или джойн
        COUNT(fa.alert_id) OVER (PARTITION BY a.customer_id) AS total_fraud_alerts
    FROM transactions t
    JOIN accounts a ON t.account_id = a.account_id
    LEFT JOIN fraud_alerts fa ON t.transaction_id = fa.transaction_id
)
SELECT
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_full_name,
    COUNT(t.transaction_id) AS total_transactions_count,
    ROUND(AVG(t.risk_score), 2) AS lifetime_avg_risk_score,
    MAX(t.risk_score) AS lifetime_max_risk_score,
    ROUND(AVG(ctx.rolling_avg_risk_3_tx), 2) AS current_moving_risk_trend,
    MAX(ctx.total_fraud_alerts) AS total_triggered_alerts,
    -- Классифицируем клиента для маркетинга и риск-менеджмента
    CASE
        WHEN MAX(t.risk_score) >= 80 OR AVG(t.risk_score) > 50 THEN 'HIGH RISK'
        WHEN AVG(t.risk_score) BETWEEN 21 AND 50 THEN 'MEDIUM RISK'
        ELSE 'LOW RISK'
    END AS customer_risk_tier
FROM customers c
LEFT JOIN accounts a ON c.customer_id = a.customer_id
LEFT JOIN transactions t ON a.account_id = t.account_id
LEFT JOIN customer_tx_stats ctx ON t.transaction_id = ctx.transaction_id
GROUP BY c.customer_id, c.first_name, c.last_name;