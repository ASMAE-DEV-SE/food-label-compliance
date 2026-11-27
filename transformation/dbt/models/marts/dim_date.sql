with dates as (
    select distinct cast(last_modified_at as date) as date_day
    from {{ ref('curated_products') }}
    where last_modified_at is not null
)

select
    date_day as date_key,
    extract(year from date_day) as year_number,
    extract(quarter from date_day) as quarter_number,
    extract(month from date_day) as month_number,
    cast(extract(year from date_day) as {{ dbt.type_string() }}) || '-Q' || cast(extract(quarter from date_day) as {{ dbt.type_string() }}) as year_quarter
from dates
