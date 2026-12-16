{{
    config(
        materialized='table',
        engine='MergeTree()',
        order_by='(customer_id, valid_from)',
        pre_hook="{{ assert_pii_salt_configured() }}",
    )
}}

-- Every version of every customer (SCD type 2), rebuilt from all daily exports in bronze.
-- Bronze keeps each export, so history can always be rebuilt; a dbt snapshot would only
-- see the exports present at the times it happened to run.
-- A version is valid from its updated_at: exports can lag behind the app (batch 1's newest
-- updated_at is 26 Mar, yet changes from 10-12 Apr only show up in batch 2's export).
--
-- PII (name, email, phone) is hashed in the first CTE with a salted HMAC (macros/pii_hash.sql)
-- and never reaches this table in clear. Values are normalised before hashing so that
-- formatting alone (case, spaces, phone punctuation) does not look like a change.

with exports as (
    select
        toUInt64(src.id)                                                       as customer_id,
        {{ pii_hash("lower(trim(src.first_name))") }}                             as first_name_hash,
        {{ pii_hash("lower(trim(src.last_name))") }}                              as last_name_hash,
        {{ pii_hash("lower(trim(src.email))") }}                                  as email_hash,
        {{ pii_hash("replaceRegexpAll(src.phone, '[^0-9]', '')") }}               as phone_hash,
        assumeNotNull(src.is_test) = 'true'                                    as is_test,
        parseDateTime64BestEffort(assumeNotNull(src.created_at), 3, 'UTC')     as created_at,
        parseDateTime64BestEffort(assumeNotNull(src.updated_at), 3, 'UTC')     as updated_at,
        src.batch_id                                                           as batch_id
    from {{ source('bronze', 'customers') }} as src
),

latest_export as (
    select max(batch_id) as batch_id from {{ source('bronze', 'customers') }}
),

-- The same version appears in every export until it changes: keep it once.
versions as (
    select
        customer_id,
        first_name_hash,
        last_name_hash,
        email_hash,
        phone_hash,
        is_test,
        created_at,
        updated_at,
        min(batch_id) as _first_seen_batch_id,
        max(batch_id) as _last_seen_batch_id
    from exports
    group by all
)

select
    customer_id,
    first_name_hash,
    last_name_hash,
    email_hash,
    phone_hash,
    is_test,
    created_at,
    updated_at,
    updated_at as valid_from,
    leadInFrame(toNullable(updated_at)) over (
        partition by customer_id
        order by updated_at
        rows between unbounded preceding and unbounded following
    ) as valid_to,
    -- Current: the newest version, and the customer is still in the latest export
    -- (a customer missing from it was deleted in the app).
    valid_to is null and _last_seen_batch_id = (select batch_id from latest_export) as is_current,
    _first_seen_batch_id,
    _last_seen_batch_id
from versions
