select allergen_check_id
from {{ ref('fct_allergen_checks') }}
where is_undeclared and (is_declared or not is_detected)
