{% macro generate_schema_name(custom_schema_name, node) -%}
    {{ (custom_schema_name or target.schema) | trim }}
{%- endmacro %}

{% macro surrogate_key(columns) -%}
    {%- set parts = [] -%}
    {%- for c in columns -%}
        {%- do parts.append("coalesce(cast(" ~ c ~ " as " ~ dbt.type_string() ~ "), '~')") -%}
    {%- endfor -%}
    {%- if target.type == 'bigquery' -%}
        to_hex(md5(concat({{ parts | join(", '|', ") }})))
    {%- else -%}
        md5(concat({{ parts | join(", '|', ") }}))
    {%- endif -%}
{%- endmacro %}

{% macro regex_contains(text, pattern) -%}
    {%- if target.type == 'bigquery' -%}
        regexp_contains({{ text }}, {{ pattern }})
    {%- else -%}
        regexp_matches({{ text }}, {{ pattern }})
    {%- endif -%}
{%- endmacro %}

{% macro regex_replace_all(text, pattern, replacement) -%}
    {%- if target.type == 'bigquery' -%}
        regexp_replace({{ text }}, {{ pattern }}, {{ replacement }})
    {%- else -%}
        regexp_replace({{ text }}, {{ pattern }}, {{ replacement }}, 'g')
    {%- endif -%}
{%- endmacro %}

{% macro split_part_at(text, delimiter, position) -%}
    {%- if target.type == 'bigquery' -%}
        split({{ text }}, {{ delimiter }})[safe_offset({{ position - 1 }})]
    {%- else -%}
        nullif(split_part({{ text }}, {{ delimiter }}, {{ position }}), '')
    {%- endif -%}
{%- endmacro %}

{% macro last_part(text, delimiter) -%}
    {%- if target.type == 'bigquery' -%}
        array_reverse(split({{ text }}, {{ delimiter }}))[safe_offset(0)]
    {%- else -%}
        nullif(string_split({{ text }}, {{ delimiter }})[-1], '')
    {%- endif -%}
{%- endmacro %}

{% macro explode_tags(relation, key_column, tags_column) -%}
    {%- if target.type == 'bigquery' -%}
        select {{ key_column }}, trim(tag) as tag
        from {{ relation }}, unnest(split({{ tags_column }}, ',')) as tag
        where {{ tags_column }} is not null and trim(tag) != ''
    {%- else -%}
        select {{ key_column }}, tag
        from (
            select {{ key_column }}, trim(unnest(string_split({{ tags_column }}, ','))) as tag
            from {{ relation }}
            where {{ tags_column }} is not null
        )
        where tag != ''
    {%- endif -%}
{%- endmacro %}
