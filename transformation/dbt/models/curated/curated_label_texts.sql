with enrichment as (
    select
        *,
        row_number() over (partition by code, ingredients_hash order by enriched_at desc) as rn
    from {{ source('landing', 'label_enrichment') }}
    where prompt_version = '{{ var("llm_prompt_version") }}'
),

products as (
    select code, ingredients_hash, ingredients_text, is_food
    from {{ ref('curated_products') }}
    where has_ingredients
),

joined as (
    select
        p.code,
        p.ingredients_hash,
        p.is_food,
        lower(p.ingredients_text) as original_text,
        lower(e.ingredients_en) as llm_ingredients_en,
        lower(e.may_contain_en) as llm_may_contain_en,
        e.source_lang as llm_source_lang,
        e.model as llm_model,
        e.code is not null as is_llm_enriched
    from products as p
    left join enrichment as e
        on e.code = p.code
        and e.ingredients_hash = p.ingredients_hash
        and e.rn = 1
)

select
    code,
    ingredients_hash,
    original_text,
    {{ regex_replace_all(
        regex_replace_all('original_text', "'" ~ var('may_contain_pattern') ~ "'", "''"),
        "'" ~ var('false_friends_pattern') ~ "'", "' '"
    ) }} as contains_text,
    {{ regex_replace_all('coalesce(llm_ingredients_en, \'\')', "'" ~ var('false_friends_pattern') ~ "'", "' '") }} as llm_contains_text,
    is_food,
    llm_may_contain_en,
    llm_source_lang,
    llm_model,
    is_llm_enriched
from joined
