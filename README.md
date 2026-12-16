# Jaffle Shop: CDC events to trusted revenue

A dbt project on ClickHouse that turns the raw CDC events for `orders` and `payments` and the daily
`customers` exports into current-state tables, a customer history and Finance's daily revenue.
The assignment is in [take-home-test/REQUIREMENTS.md](take-home-test/REQUIREMENTS.md).

## How to run it

You need Docker with Docker Compose.

```bash
cp .env.example .env
sed -i "s/^PII_SALT=.*/PII_SALT=$(openssl rand -hex 32)/" .env   # key for hashing PII
docker compose build
docker compose up -d clickhouse
docker compose run --rm dbt bash ../scripts/run_batches.sh
```

The script runs inside the dbt container. It loads batch 1 into bronze and runs the models, does
the same for batch 2, then loads Finance's numbers. The output of each batch is saved in
`output/batch_1.log` and `output/batch_2.log`. To run the steps one by one, open a shell in the
container with `docker compose run --rm dbt bash`, then:

```bash
dbt deps
python3 ../ingestion/load_bronze.py --batch 1
dbt run --select customers_history orders payments finance_daily_revenue
python3 ../ingestion/load_bronze.py --batch 2
dbt run --select customers_history orders payments finance_daily_revenue
dbt seed --select finance_daily_revenue_reference
dbt test
```

To start again from an empty warehouse: `docker compose down -v`.

**Look at the data with a SQL IDE of your choice** (DBeaver, DataGrip, ...) or with
`docker compose exec clickhouse clickhouse-client --user dbt --password dbt`.
Connection: host `localhost`, HTTP port `8123` or native port `9000`, user `dbt`, password `dbt`.
Every table and column has a description, stored as a ClickHouse comment.

## Project structure

```
ingestion/load_bronze.py     loads one batch of CSV files into bronze
scripts/run_batches.sh       the full run
docker/clickhouse/           ClickHouse config holding the PII salt
jaffle/                      the dbt project (models, macros, tests, seed)
output/                      output after batch 1 and batch 2
```

| Layer | Database | Tables |
| --- | --- | --- |
| Bronze | `jaffle_bronze` | `cdc_orders`, `cdc_payments`, `customers`: the files as they are, plus `batch_id` |
| Silver | `jaffle_silver` | `orders`, `payments` (current state), `customers_history` (every version) |
| Gold | `jaffle_gold` | `finance_daily_revenue`, and Finance's numbers (`finance_daily_revenue_reference`) |

- **Bronze is loaded by a Python script,** because dbt does not load files. Every column is kept as text, so a load never rejects a row; typing happens in silver.
- **Bronze is partitioned by `batch_id`,** so a filter on a batch reads only that batch, and reloading a batch replaces it instead of duplicating it. A new column in a later file (`payments.gateway`) is added automatically.
- **`customers_history` is built from all exports kept in bronze,** not with a dbt snapshot, so it can always be rebuilt. A version is valid from its `updated_at`.
- **Gold is rebuilt in full on every run,** because a status change can move revenue on any past day.

## Incremental approach, and what could break it

`orders` and `payments` are incremental (`delete_insert` on the record id).

- **One row per record:** the event with the highest `lsn` (the position in the database log). Not `source_ts`, which is not reliable for ordering, and not file order: events land late and out of order.
- **Each run** reads only bronze batches newer than the last one applied, merges them with the current rows for the same ids, keeps the highest `lsn`, and replaces those ids.
- **Late events cannot overwrite newer state.** Example: order 1310 was deleted in batch 1, and an older update for it arrived in batch 2. The current row has the higher `lsn` and wins, so the order stays deleted.
- **Deleted records stay as rows** with `is_deleted = true`, so a late update cannot bring them back.
- **Duplicate deliveries** (60 order events appear in both batches) keep the first copy.

After batch 2, the incremental tables equal a full refresh on all the data, compared on every
column: see [output/incremental_vs_full_refresh.txt](output/incremental_vs_full_refresh.txt).

What could break it:

- **Loading batches out of order, or reloading a batch already applied.** It would be skipped. Fix: `dbt run --full-refresh`.
- **`lsn` no longer comparable,** e.g. after a database restore. Needs a re-snapshot and a full refresh.
- **Events never captured.** No model can rebuild them (see the 13 Apr outage below).
- **A run failing between the delete and the insert,** or two runs at once. Fix: `--full-refresh`, and run one at a time.

## Reconciliation with Finance

```sql
select
    target.*,
    actual.order_count actual_order_count,
    actual.amount actual_amount
from
    jaffle_gold.finance_daily_revenue_reference target
left join
    jaffle_gold.finance_daily_revenue actual
    on target.order_date = actual.order_date
    and target.payment_method = actual.payment_method
where target.order_count <> actual.order_count or target.amount <> actual.amount;
```

The same check runs as a dbt test (`assert_finance_daily_revenue_matches_finance`). After batch 2,
27 of 31 rows match. The 4 that differ are all on 13 Apr:

| Date | Method | Finance orders | Our orders | Finance amount | Our amount |
| --- | --- | --- | --- | --- | --- |
| 2018-04-13 | bank_transfer | 52 | 42 | 1592 | 1461 |
| 2018-04-13 | coupon | 57 | 48 | 944 | 805 |
| 2018-04-13 | credit_card | 279 | 240 | 9086 | 7862 |
| 2018-04-13 | gift_card | 40 | 30 | 1324 | 1059 |

**Cause: payment events are missing for 13 Apr, 10:00–14:00 UTC.** Orders kept arriving in that
window, but there is no payment event at all, and those 66 orders are the only orders without a
payment. Kafka offsets have no gaps, so the changes never reached Kafka (most likely the payments
connector was down). The fix is a re-snapshot of `payments` at the source.

Also worth knowing:

- **Customers 900–902** have orders but are in no customers export. Finance counts their orders, so gold only excludes customers known to be test accounts.
- **Payment 2186 is −$39 `success`.** Finance counts it too.
- **After batch 1 only, all 31 rows differ.** Expected: 14–16 Apr have not arrived, and later returns are not yet applied.

## PII

Name, email and phone are kept as they are in bronze only. `customers_history` stores salted hashes
instead (HMAC-SHA256 of the normalised value), so they can still be joined and compared but not reversed.
The salt is held by ClickHouse, not dbt: it comes from `PII_SALT` in `.env`, and dbt reads it with
`getSetting('custom_pii_salt')`, so it never appears in dbt code, compiled SQL or logs.

## What I would add next

- Access control: only the loader and dbt can read bronze.
- Monitoring for CDC gaps (hours with orders but no payments, source freshness).
- An orchestrator running one batch at a time, in order, with tests after each run.
- CI running `dbt build` on every change.
