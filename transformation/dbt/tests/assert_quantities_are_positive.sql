select code, quantity_value
from {{ ref('curated_products') }}
where quantity_value <= 0
