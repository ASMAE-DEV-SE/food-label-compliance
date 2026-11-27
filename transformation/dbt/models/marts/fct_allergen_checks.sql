select
    {{ surrogate_key(['c.code', 'c.allergen_code']) }} as allergen_check_id,
    {{ surrogate_key(['c.code']) }} as product_key,
    {{ surrogate_key(['c.allergen_code']) }} as allergen_key,
    {{ surrogate_key(["coalesce(p.brand, 'unknown')"]) }} as brand_key,
    {{ surrogate_key(["coalesce(p.category_root, 'en:unknown')", "coalesce(p.category_leaf, 'en:unknown')"]) }} as category_key,
    c.is_declared,
    c.is_detected,
    c.is_detected_in_text,
    c.is_detected_by_llm,
    c.is_undeclared,
    c.evidence
from {{ ref('curated_allergen_checks') }} as c
inner join {{ ref('curated_products') }} as p on p.code = c.code
