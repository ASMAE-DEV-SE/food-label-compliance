with checks as (
    select
        code,
        sum(case when is_declared then 1 else 0 end) as declared_allergens_n,
        sum(case when is_detected then 1 else 0 end) as detected_allergens_n,
        sum(case when is_undeclared then 1 else 0 end) as undeclared_allergens_n
    from {{ ref('curated_allergen_checks') }}
    group by code
),

base as (
    select
        p.*,
        coalesce(t.is_llm_enriched, false) as is_llm_enriched,
        coalesce(c.declared_allergens_n, 0) as declared_allergens_n,
        coalesce(c.detected_allergens_n, 0) as detected_allergens_n,
        coalesce(c.undeclared_allergens_n, 0) as undeclared_allergens_n
    from {{ ref('curated_products') }} as p
    left join {{ ref('curated_label_texts') }} as t on t.code = p.code
    left join checks as c on c.code = p.code
)

select
    {{ surrogate_key(['code']) }} as product_label_id,
    {{ surrogate_key(['code']) }} as product_key,
    {{ surrogate_key(["coalesce(brand, 'unknown')"]) }} as brand_key,
    {{ surrogate_key(["coalesce(category_root, 'en:unknown')", "coalesce(category_leaf, 'en:unknown')"]) }} as category_key,
    cast(last_modified_at as date) as date_key,
    is_food,
    has_ingredients,
    has_arabic_ingredients,
    has_quantity,
    has_nutriscore,
    is_llm_enriched,
    declared_allergens_n,
    detected_allergens_n,
    undeclared_allergens_n,
    additives_n,
    nova_group,
    completeness,
    popularity,
    greatest(
        0,
        100
        - case when has_ingredients then 0 else 40 end
        - case when has_arabic_ingredients then 0 else 20 end
        - case when has_quantity then 0 else 10 end
        - case when has_nutriscore then 0 else 10 end
        - least(30, 15 * undeclared_allergens_n)
    ) as listing_quality_score
from base
