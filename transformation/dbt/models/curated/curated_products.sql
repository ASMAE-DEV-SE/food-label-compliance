with ranked as (
    select
        *,
        row_number() over (partition by code order by rev desc, collected_at desc) as revision_rank
    from {{ source('landing', 'products') }}
),

latest as (
    select * from ranked where revision_rank = 1
),

cleaned as (
    select
        code,
        rev,
        coalesce(nullif(trim(product_name), ''), nullif(trim(product_name_ar), '')) as product_name,
        nullif(trim(product_name_ar), '') as product_name_ar,
        nullif(replace(lower(trim({{ split_part_at('brands', "','", 1) }})), 'xx:', ''), '') as brand,
        {{ split_part_at('categories', "','", 1) }} as category_root,
        {{ last_part('categories', "','") }} as category_leaf,
        lower(lang) as label_lang,
        nullif(trim(quantity), '') as quantity_text,
        case
            when product_quantity > 0 and lower(product_quantity_unit) in ('g', 'ml') then product_quantity
        end as quantity_value,
        case
            when product_quantity > 0 and lower(product_quantity_unit) in ('g', 'ml') then lower(product_quantity_unit)
        end as quantity_unit,
        nullif(trim(ingredients_text_ar), '') as ingredients_text_ar,
        coalesce(
            nullif(trim(ingredients_text), ''),
            nullif(trim(ingredients_text_fr), ''),
            nullif(trim(ingredients_text_ar), '')
        ) as ingredients_text,
        nullif(allergens, '') as declared_allergens,
        nullif(traces, '') as declared_traces,
        nullif(additives, '') as additives,
        coalesce(additives_n, 0) as additives_n,
        case when lower(nutriscore_grade) in ('a', 'b', 'c', 'd', 'e') then lower(nutriscore_grade) end as nutriscore_grade,
        case when nova_group between 1 and 4 then nova_group end as nova_group,
        case when completeness between 0 and 1 then completeness end as completeness,
        coalesce(unique_scans_n, 0) as popularity,
        nullif(stores, '') as stores,
        created_at,
        last_modified_at,
        ingredients_hash,
        collected_at
    from latest
)

select
    *,
    (
        category_root is not null
        and category_root not in ('en:incorrect-product-type', 'en:non-food-products', 'en:cosmetics', 'en:open-beauty-facts', 'en:pet-food')
        and not coalesce({{ regex_contains('lower(ingredients_text)', "'" ~ var('non_food_pattern') ~ "'") }}, false)
    ) as is_food,
    ingredients_text is not null as has_ingredients,
    ingredients_text_ar is not null as has_arabic_ingredients,
    quantity_value is not null as has_quantity,
    nutriscore_grade is not null as has_nutriscore
from cleaned
