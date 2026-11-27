-- q2: which allergens are most often present in the ingredients but missing from the declared allergen list?

select
    a.allergen_code,
    a.label_fr,
    sum(case when c.is_detected then 1 else 0 end) as products_containing,
    sum(case when c.is_undeclared then 1 else 0 end) as products_undeclared,
    round(100 * sum(case when c.is_undeclared then 1 else 0 end) / nullif(sum(case when c.is_detected then 1 else 0 end), 0), 1) as pct_undeclared,
    sum(case when c.is_undeclared and c.evidence = 'llm_only' then 1 else 0 end) as undeclared_found_only_by_llm
from {{ ref('fct_allergen_checks') }} as c
inner join {{ ref('dim_allergen') }} as a on a.allergen_key = c.allergen_key
group by a.allergen_code, a.label_fr
order by products_undeclared desc
