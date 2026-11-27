select distinct
    {{ surrogate_key(["coalesce(brand, 'unknown')"]) }} as brand_key,
    coalesce(brand, 'unknown') as brand
from {{ ref('curated_products') }}
