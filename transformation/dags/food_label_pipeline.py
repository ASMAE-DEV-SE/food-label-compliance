import os
from datetime import datetime, timedelta

from airflow import DAG
from airflow.operators.bash import BashOperator
from airflow.operators.python import PythonOperator

BACKEND = os.getenv("PIPELINE_BACKEND", "local")
COLLECT_FUNCTION_URL = os.getenv("COLLECT_FUNCTION_URL", "")
DBT_DIR = os.getenv("DBT_PROJECT_DIR", "/opt/airflow/dbt")
COLLECT_DIR = os.getenv("COLLECT_DIR", "/opt/airflow/collect")
MAX_LLM_CALLS = os.getenv("MAX_LLM_CALLS", "150")
MAX_LLM_MINUTES = os.getenv("MAX_LLM_MINUTES", "90")


def trigger_collect(**_):
    import google.auth.transport.requests
    import google.oauth2.id_token
    import requests

    auth_req = google.auth.transport.requests.Request()
    token = google.oauth2.id_token.fetch_id_token(auth_req, COLLECT_FUNCTION_URL)
    response = requests.post(
        COLLECT_FUNCTION_URL,
        params={"max_llm_calls": MAX_LLM_CALLS, "max_llm_minutes": MAX_LLM_MINUTES},
        headers={"Authorization": f"Bearer {token}"},
        timeout=3600,
    )
    response.raise_for_status()
    return response.json()


if BACKEND == "gcp":
    dbt_command = (
        "set -euo pipefail; "
        "python -m venv /tmp/dbt_venv && /tmp/dbt_venv/bin/pip install -q 'dbt-bigquery~=1.9.0' && "
        f"rm -rf /tmp/dbt_project && cp -r {DBT_DIR} /tmp/dbt_project && cd /tmp/dbt_project && "
        "/tmp/dbt_venv/bin/dbt source freshness --profiles-dir . --target gcp && "
        "/tmp/dbt_venv/bin/dbt build --profiles-dir . --target gcp"
    )
else:
    dbt_command = (
        f"set -euo pipefail; cd {DBT_DIR} && "
        "dbt source freshness --profiles-dir . --target local && "
        "dbt build --profiles-dir . --target local"
    )

default_args = {
    "owner": "data-engineering",
    "retries": 1,
    "retry_delay": timedelta(minutes=10),
}

with DAG(
    dag_id="food_label_pipeline",
    description="open food facts (morocco) -> llm normalisation -> landing -> dbt star schema",
    start_date=datetime(2026, 11, 1),
    schedule="@daily",
    catchup=False,
    max_active_runs=1,
    default_args=default_args,
    tags=["open-food-facts", "llm", "dbt"],
) as dag:
    if BACKEND == "gcp":
        collect = PythonOperator(task_id="trigger_collect", python_callable=trigger_collect, execution_timeout=timedelta(hours=1))
    else:
        collect = BashOperator(
            task_id="collect",
            bash_command=f"cd {COLLECT_DIR} && python main.py --max-llm-calls {MAX_LLM_CALLS} --max-llm-minutes {MAX_LLM_MINUTES}",
            execution_timeout=timedelta(hours=2),
        )

    dbt_build = BashOperator(task_id="dbt_build", bash_command=dbt_command, execution_timeout=timedelta(minutes=45))

    collect >> dbt_build
