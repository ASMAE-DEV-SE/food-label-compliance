select
    {{ surrogate_key(['allergen_code']) }} as allergen_key,
    allergen_code,
    label_fr,
    label_en,
    label_ar,
    allergen_group
from {{ ref('allergens') }}
