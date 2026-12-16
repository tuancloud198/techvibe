{#-
    Pseudonymise a PII value: HMAC-SHA256 keyed with the salt, as 64 lowercase hex chars.
    The same input always gives the same hash, so hashed columns can still be joined,
    counted and compared across versions; without the salt they cannot be reversed by
    hashing a list of known emails or phone numbers. NULL stays NULL.

    The salt is never in dbt: it is the ClickHouse setting custom_pii_salt, set read-only
    from the server's PII_SALT environment variable (docker/clickhouse/users.d/pii_salt.xml).
    Callers normalise the value first so formatting differences do not change the hash.
-#}
{% macro pii_hash(expression) -%}
    lower(hex(HMAC('sha256', {{ expression }}, getSetting('custom_pii_salt'))))
{%- endmacro %}


{#- Fail the model before it runs if the salt is missing or too short to be safe. -#}
{% macro assert_pii_salt_configured() -%}
    select throwIf(
        length(getSetting('custom_pii_salt')) < 32,
        'custom_pii_salt is missing or shorter than 32 characters: set PII_SALT for the ClickHouse server'
    )
{%- endmacro %}
