{{
    config(
        materialized='table',
        engine='MergeTree()',
        order_by='(order_date, payment_method)',
    )
}}

-- Daily revenue by order date and payment method, using Finance's rules
-- (take-home-test/REQUIREMENTS.md, "How Finance builds finance_daily_revenue.csv"):
--   - grouped by the UTC date of the order's created_at, and by payment method
--   - only payments whose current status is success
--   - excludes orders whose current status is returned, deleted orders,
--     and orders from test customers
--   - order_count = distinct orders, amount = sum of payments in dollars
--
-- A table rebuilt on every run, not incremental: a payment or order changing status
-- changes revenue for its order date, which can be any day in the past.

with successful_payments as (
    select
        order_id,
        payment_method,
        amount
    from {{ ref('payments') }}
    where not is_deleted
      and status = 'success'
),

test_customers as (
    select customer_id
    from {{ ref('customers_history') }}
    where is_current
      and is_test
),

-- Only test customers are excluded. An order whose customer is missing from the
-- customers export (ids 900-902) is kept: Finance counts those orders.
revenue_orders as (
    select
        order_id,
        created_at
    from {{ ref('orders') }}
    where not is_deleted
      and status != 'returned'
      and customer_id not in (select customer_id from test_customers)
)

select
    -- Non-null for non-deleted rows (tested in silver); the sort key cannot be Nullable.
    toDate(assumeNotNull(revenue_orders.created_at), 'UTC')   as order_date,
    assumeNotNull(successful_payments.payment_method)         as payment_method,
    uniqExact(revenue_orders.order_id)                        as order_count,
    sum(successful_payments.amount)                           as amount
from successful_payments
inner join revenue_orders
    on revenue_orders.order_id = successful_payments.order_id
group by order_date, payment_method
