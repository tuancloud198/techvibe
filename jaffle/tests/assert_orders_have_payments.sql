{{ config(store_failures=true, severity='warn') }}

-- Every live order should have at least one payment. Orders without one point to
-- payment CDC events that never reached the warehouse (e.g. a connector outage):
-- on 13 Apr 2018 no payment events exist between 10:00 and 14:00 UTC.

select
    orders.order_id,
    orders.customer_id,
    orders.status,
    orders.created_at
from {{ ref('orders') }} as orders
where not orders.is_deleted
  and orders.order_id not in (select order_id from {{ ref('payments') }})
