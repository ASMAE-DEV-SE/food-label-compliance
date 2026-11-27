select
    {{ surrogate_key(['p.code']) }} as product_key,
    p.code as barcode,
    p.product_name,
    p.product_name_ar,
    p.label_lang,
    p.quantity_text,
    p.quantity_value,
    p.quantity_unit,
    p.nutriscore_grade,
    p.nova_group,
    p.additives_n,
    p.has_ingredients,
    p.has_arabic_ingredients,
    p.is_food,
    coalesce(t.is_llm_enriched, false) as is_llm_enriched,
    t.llm_model,
    p.created_at,
    p.last_modified_at
from {{ ref('curated_products') }} as p
left join {{ ref('curated_label_texts') }} as t on t.code = p.code
