{{
    config(
        materialized='incremental',
        incremental_strategy='delete_insert',
        unique_key='order_id',
        engine='MergeTree()',
        order_by='order_id',
        on_schema_change='fail',
    )
}}

-- Current state of every order in the app database: one row per order_id.
-- Deleted orders are kept as tombstones with is_deleted = true.

with events as (
    select
        toUInt64(src.id)                                                       as order_id,
        toUInt64OrNull(src.user_id)                                            as customer_id,
        nullIf(src.status, '')                                                 as status,
        parseDateTime64BestEffortOrNull(src.created_at, 3, 'UTC')              as created_at,
        parseDateTime64BestEffortOrNull(src.updated_at, 3, 'UTC')              as updated_at,
        assumeNotNull(src.op) = 'd'                                            as is_deleted,
        toUInt64(assumeNotNull(src.lsn))                                       as _lsn,
        assumeNotNull(src.op)                                                  as _op,
        assumeNotNull(src.event_id)                                            as _event_id,
        parseDateTime64BestEffort(assumeNotNull(src.source_ts), 3, 'UTC')      as _source_ts,
        parseDateTime64BestEffort(assumeNotNull(src.ingested_at), 3, 'UTC')    as _ingested_at,
        src.batch_id                                                           as _batch_id
    from {{ source('bronze', 'cdc_orders') }} as src
    {{ cdc_batch_filter() }}
)

{{ cdc_current_state(
    key='order_id',
    columns=['order_id', 'customer_id', 'status', 'created_at', 'updated_at', 'is_deleted',
             '_lsn', '_op', '_event_id', '_source_ts', '_ingested_at', '_batch_id'],
) }}
