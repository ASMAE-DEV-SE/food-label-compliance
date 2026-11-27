-- q1: which brands sold in Morocco have the weakest product listings, and on which checks do they fail?

select
    b.brand,
    count(*) as products_n,
    round(avg(f.listing_quality_score), 1) as avg_quality_score,
    round(100 * avg(case when f.has_ingredients then 0 else 1 end), 1) as pct_missing_ingredients,
    round(100 * avg(case when f.has_arabic_ingredients then 0 else 1 end), 1) as pct_missing_arabic_ingredients,
    round(100 * avg(case when f.undeclared_allergens_n > 0 then 1 else 0 end), 1) as pct_with_undeclared_allergen,
    sum(f.popularity) as total_scans
from {{ ref('fct_product_labels') }} as f
inner join {{ ref('dim_brand') }} as b on b.brand_key = f.brand_key
where f.is_food and b.brand != 'unknown'
group by b.brand
having count(*) >= 20
order by avg_quality_score asc, total_scans desc
