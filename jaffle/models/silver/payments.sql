{{
    config(
        materialized='incremental',
        incremental_strategy='delete_insert',
        unique_key='payment_id',
        engine='MergeTree()',
        order_by='payment_id',
        on_schema_change='fail',
    )
}}

-- Current state of every payment in the app database: one row per payment_id.
-- Deleted payments (none so far) would be kept as tombstones with is_deleted = true.

with events as (
    select
        toUInt64(src.id)                                                       as payment_id,
        toUInt64OrNull(src.order_id)                                           as order_id,
        nullIf(src.payment_method, '')                                         as payment_method,
        toInt64OrNull(src.amount)                                              as amount_cents,
        toDecimal64OrNull(src.amount, 2) / 100                                 as amount, -- dollars, Decimal(18, 2)
        nullIf(src.status, '')                                                 as status,
        -- Added by the source team during the week: NULL before it existed or when empty.
        nullIf({{ column_or_null(source('bronze', 'cdc_payments'), 'gateway', table_alias='src') }}, '') as gateway,
        parseDateTime64BestEffortOrNull(src.created_at, 3, 'UTC')              as created_at,
        parseDateTime64BestEffortOrNull(src.updated_at, 3, 'UTC')              as updated_at,
        assumeNotNull(src.op) = 'd'                                            as is_deleted,
        toUInt64(assumeNotNull(src.lsn))                                       as _lsn,
        assumeNotNull(src.op)                                                  as _op,
        assumeNotNull(src.event_id)                                            as _event_id,
        parseDateTime64BestEffort(assumeNotNull(src.source_ts), 3, 'UTC')      as _source_ts,
        parseDateTime64BestEffort(assumeNotNull(src.ingested_at), 3, 'UTC')    as _ingested_at,
        src.batch_id                                                           as _batch_id
    from {{ source('bronze', 'cdc_payments') }} as src
    {{ cdc_batch_filter() }}
)

{{ cdc_current_state(
    key='payment_id',
    columns=['payment_id', 'order_id', 'payment_method', 'amount_cents', 'amount', 'status', 'gateway',
             'created_at', 'updated_at', 'is_deleted',
             '_lsn', '_op', '_event_id', '_source_ts', '_ingested_at', '_batch_id'],
) }}
