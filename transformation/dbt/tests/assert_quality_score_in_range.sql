select product_label_id, listing_quality_score
from {{ ref('fct_product_labels') }}
where listing_quality_score < 0 or listing_quality_score > 100
