-- q4: which product families are the most ultra-processed (NOVA 4) and rely the most on additives?

select
    c.category_root_label as category,
    count(*) as products_with_nova,
    round(100 * avg(case when f.nova_group = 4 then 1 else 0 end), 1) as pct_ultra_processed,
    round(avg(f.additives_n), 2) as avg_additives,
    round(100 * avg(case when p.nutriscore_grade in ('d', 'e') then 1 else 0 end), 1) as pct_nutriscore_d_or_e
from {{ ref('fct_product_labels') }} as f
inner join {{ ref('dim_category') }} as c on c.category_key = f.category_key
inner join {{ ref('dim_product') }} as p on p.product_key = f.product_key
where f.is_food and f.nova_group is not null and c.category_root != 'en:unknown'
group by c.category_root_label
having count(*) >= 30
order by pct_ultra_processed desc
