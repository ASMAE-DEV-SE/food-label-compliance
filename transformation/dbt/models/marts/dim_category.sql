with categories as (
    select distinct
        coalesce(category_root, 'en:unknown') as category_root,
        coalesce(category_leaf, 'en:unknown') as category_leaf
    from {{ ref('curated_products') }}
)

select
    {{ surrogate_key(['category_root', 'category_leaf']) }} as category_key,
    category_root,
    category_leaf,
    replace(replace(category_root, 'en:', ''), '-', ' ') as category_root_label,
    replace(replace(category_leaf, 'en:', ''), '-', ' ') as category_leaf_label
from categories
