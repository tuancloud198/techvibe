{#-
    Store the descriptions of dbt sources (the bronze tables) as ClickHouse table and column
    comments. persist_docs only covers what dbt builds; bronze is written by
    ingestion/load_bronze.py, so this runs as an on-run-end hook after `dbt run` / `dbt build`.
    Tables or columns that do not exist yet (e.g. gateway before batch 2) are skipped and
    picked up on a later run.
-#}
{% macro persist_source_docs() %}
    {%- if execute and flags.WHICH in ('run', 'build') -%}
        {%- for source in graph.sources.values() -%}
            {%- set relation = adapter.get_relation(database=source.database, schema=source.schema, identifier=source.identifier) -%}
            {%- if relation is not none -%}
                {%- set existing = adapter.get_columns_in_relation(relation) | map(attribute='name') | list -%}
                {%- set alters = [] -%}
                {%- if source.description -%}
                    {%- do alters.append('modify comment ' ~ clickhouse_escape_comment(source.description)) -%}
                {%- endif -%}
                {%- for name, column in source.columns.items() if name in existing and column.description -%}
                    {%- do alters.append('comment column `' ~ name ~ '` ' ~ clickhouse_escape_comment(column.description)) -%}
                {%- endfor -%}
                {%- if alters -%}
                    {%- do run_query('alter table ' ~ relation ~ ' ' ~ (alters | join(', '))) -%}
                {%- endif -%}
            {%- endif -%}
        {%- endfor -%}
    {%- endif -%}
{% endmacro %}
