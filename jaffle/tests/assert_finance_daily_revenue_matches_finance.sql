{{ config(store_failures=true, severity='warn') }}

-- Warn, not error: known differences come from source data we never received
-- (see assert_orders_have_payments), which no model change can fix. The failing
-- rows are stored in <target>_dbt_test__audit for review.

-- Compare gold.finance_daily_revenue with Finance's own numbers, for the dates Finance covers.
-- Returns one row per (order_date, payment_method) where the order count or amount differs,
-- or where a row exists on only one side. Zero rows = we match Finance.

with finance as (
    select order_date, payment_method, order_count, amount
    from {{ ref('finance_daily_revenue_reference') }}
),

ours as (
    select order_date, payment_method, order_count, amount
    from {{ ref('finance_daily_revenue') }}
    where order_date between (select min(order_date) from finance)
                         and (select max(order_date) from finance)
)

select
    coalesce(finance.order_date, ours.order_date)           as order_date,
    coalesce(finance.payment_method, ours.payment_method)   as payment_method,
    finance.order_count                                     as finance_order_count,
    ours.order_count                                        as our_order_count,
    finance.amount                                          as finance_amount,
    ours.amount                                             as our_amount,
    ours.amount - finance.amount                            as amount_diff
from finance
full outer join ours
    on finance.order_date = ours.order_date
   and finance.payment_method = ours.payment_method
where finance.order_date is null
   or ours.order_date is null
   or finance.order_count != ours.order_count
   or finance.amount != ours.amount
settings join_use_nulls = 1
