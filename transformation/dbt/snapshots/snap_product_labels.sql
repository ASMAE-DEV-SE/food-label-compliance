{% snapshot snap_product_labels %}
{{
    config(
        unique_key='code',
        strategy='check',
        check_cols=[
            'product_name', 'brand', 'quantity_text', 'ingredients_hash',
            'declared_allergens', 'declared_traces', 'nutriscore_grade', 'nova_group', 'has_arabic_ingredients'
        ],
        hard_deletes='invalidate'
    )
}}

select
    code,
    rev,
    product_name,
    brand,
    quantity_text,
    ingredients_hash,
    declared_allergens,
    declared_traces,
    nutriscore_grade,
    nova_group,
    has_arabic_ingredients,
    last_modified_at
from {{ ref('curated_products') }}

{% endsnapshot %}
