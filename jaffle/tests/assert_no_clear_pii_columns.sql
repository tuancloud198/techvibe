-- PII columns must not exist in clear outside bronze. Fails on any column in the silver or
-- gold databases named like a PII field that is not one of the hashed versions.
-- It reads system.columns, so list the models it checks to make dbt run it after them:
-- depends_on: {{ ref('customers_history') }}
-- depends_on: {{ ref('orders') }}
-- depends_on: {{ ref('payments') }}
-- depends_on: {{ ref('finance_daily_revenue') }}

select database, table, name
from system.columns
where database in ('{{ target.schema }}_silver', '{{ target.schema }}_gold')
  and match(name, '(?i)(first_name|last_name|email|phone)')
  and not endsWith(name, '_hash')
