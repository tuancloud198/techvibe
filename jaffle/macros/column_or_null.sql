{#-
    Select a column that may not exist yet in a bronze table, e.g. payments.gateway,
    which the source team added mid-week. Before the column lands it is NULL, so the
    model has the same columns and types whichever batches are loaded.
-#}
{% macro column_or_null(relation, column_name, table_alias=none, null_type='Nullable(String)') %}
    {%- if execute -%}
        {%- set existing = adapter.get_columns_in_relation(relation) | map(attribute='name') | list -%}
    {%- else -%}
        {%- set existing = [] -%}
    {%- endif -%}
    {%- if column_name in existing -%}
        {{ (table_alias ~ '.') if table_alias }}{{ adapter.quote(column_name) }}
    {%- else -%}
        cast(NULL as {{ null_type }})
    {%- endif -%}
{% endmacro %}
