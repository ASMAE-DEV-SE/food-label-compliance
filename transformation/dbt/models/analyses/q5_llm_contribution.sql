-- q5: what does the LLM translation add on top of the multilingual lexicon, per label language?

select
    coalesce(p.label_lang, 'unknown') as label_lang,
    count(distinct case when p.is_llm_enriched then p.product_key end) as products_enriched,
    sum(case when c.evidence = 'llm_only' then 1 else 0 end) as allergens_found_only_by_llm,
    sum(case when c.evidence = 'text_only' and p.is_llm_enriched then 1 else 0 end) as allergens_missed_by_llm,
    sum(case when c.evidence = 'text_and_llm' then 1 else 0 end) as allergens_confirmed_by_both
from {{ ref('dim_product') }} as p
left join {{ ref('fct_allergen_checks') }} as c on c.product_key = p.product_key
where p.is_llm_enriched
group by coalesce(p.label_lang, 'unknown')
order by products_enriched desc
