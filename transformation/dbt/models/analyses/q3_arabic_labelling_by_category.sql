-- q3: per product family, how many listings give the ingredient list in Arabic, as Moroccan labelling rules require?

select
    c.category_root_label as category,
    count(*) as products_n,
    round(100 * avg(case when f.has_ingredients then 1 else 0 end), 1) as pct_with_ingredients,
    round(100 * avg(case when f.has_arabic_ingredients then 1 else 0 end), 1) as pct_with_arabic_ingredients,
    round(avg(f.listing_quality_score), 1) as avg_quality_score
from {{ ref('fct_product_labels') }} as f
inner join {{ ref('dim_category') }} as c on c.category_key = f.category_key
where f.is_food and c.category_root != 'en:unknown'
group by c.category_root_label
having count(*) >= 50
order by pct_with_arabic_ingredients asc
