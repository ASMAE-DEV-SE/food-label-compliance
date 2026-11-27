with lexicon as (
    select allergen_code, pattern from {{ ref('allergen_lexicon') }}
),

texts as (
    select * from {{ ref('curated_label_texts') }} where is_food
),

detected_original as (
    select distinct t.code, l.allergen_code
    from texts as t
    cross join lexicon as l
    where {{ regex_contains('t.contains_text', 'l.pattern') }}
),

detected_llm as (
    select distinct t.code, l.allergen_code
    from texts as t
    cross join lexicon as l
    where t.is_llm_enriched and {{ regex_contains('t.llm_contains_text', 'l.pattern') }}
),

declared_tags as (
    {{ explode_tags(ref('curated_products'), 'code', 'declared_allergens') }}
),

declared as (
    select distinct code, replace(tag, 'en:', '') as allergen_code
    from declared_tags
    where replace(tag, 'en:', '') in (select allergen_code from {{ ref('allergens') }})
        and code in (select code from texts)
),

keys as (
    select code, allergen_code from detected_original
    union distinct
    select code, allergen_code from detected_llm
    union distinct
    select code, allergen_code from declared
)

select
    k.code,
    k.allergen_code,
    d.code is not null as is_declared,
    o.code is not null as is_detected_in_text,
    m.code is not null as is_detected_by_llm,
    (o.code is not null or m.code is not null) as is_detected,
    (o.code is not null or m.code is not null) and d.code is null as is_undeclared,
    case
        when o.code is not null and m.code is not null then 'text_and_llm'
        when o.code is not null then 'text_only'
        when m.code is not null then 'llm_only'
        else 'declared_only'
    end as evidence
from keys as k
left join declared as d on d.code = k.code and d.allergen_code = k.allergen_code
left join detected_original as o on o.code = k.code and o.allergen_code = k.allergen_code
left join detected_llm as m on m.code = k.code and m.allergen_code = k.allergen_code
