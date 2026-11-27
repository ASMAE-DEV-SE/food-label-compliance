FROM apache/airflow:2.10.5-python3.11

RUN pip install --no-cache-dir \
    "dbt-core==1.9.11" \
    "dbt-duckdb==1.9.6" \
    "duckdb==2.0.1" \
    "pyyaml>=6.0" \
    "requests>=2.32"
