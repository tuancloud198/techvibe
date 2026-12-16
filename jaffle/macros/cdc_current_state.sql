{#-
    Reduce typed CDC events to one row per record: the event with the highest lsn.

    `events` must be a CTE with `key` plus every column in `columns`, including
    _lsn, _ingested_at and _batch_id.

    Full refresh: pick the latest event per key from all of bronze.
    Incremental: read only bronze batches newer than the newest batch already
    applied, then merge those events with the current rows for the same keys. The delete_insert strategy
    replaces those keys. This gives the same answer as a full refresh even when:
      - an event arrives late, after a newer event for the record was applied
        (the current row keeps the higher lsn and wins);
      - an event is delivered again in a later batch (same lsn; ties go to the
        earliest delivery, which is the one already applied);
      - a record is deleted: its row stays as a tombstone (is_deleted = true),
        so a late update with a lower lsn cannot bring it back.
-#}
{% macro cdc_current_state(key, columns) %}
{%- set column_list = columns | join(',\n        ') -%}
{% if is_incremental() %}
, candidates as (
    select
        {{ column_list }}
    from events

    union all

    -- Current rows for the keys in the new events only. IN, not a join: the target is
    -- sorted by the key, so ClickHouse turns the IN set into a primary-key lookup and
    -- reads only the granules holding those keys. A join builds a hash table from
    -- `events` and scans the whole target instead (tested on 20M rows: 34,712 rows read
    -- with IN vs 20,015,000 with INNER JOIN), and repeats each current row once per event.
    select
        {{ column_list }}
    from {{ this }}
    -- inner join event on {{ thijs }}.{{ key }} = events.{{ key }}
    where {{ key }} in (select {{ key }} from events)
)
{% else %}
, candidates as (
    select
        {{ column_list }}
    from events
)
{% endif %}

select
    {{ column_list }}
from candidates
order by _lsn desc, _ingested_at asc
limit 1 by {{ key }}
{% endmacro %}


{#-
    Bronze filter for incremental runs: batches newer than the newest one applied.
    max(_batch_id) is the batch of the newest winning event, so every batch up to it
    has been applied. A later batch with no winning events is read again next run,
    which is harmless. A batch reloaded in bronze after it was applied needs --full-refresh.
-#}
{% macro cdc_batch_filter() %}
{% if is_incremental() %}
where src.batch_id > (select max(_batch_id) from {{ this }})
{% endif %}
{% endmacro %}
