import json
import logging
import os
from datetime import date, datetime
from pathlib import Path

log = logging.getLogger(__name__)

DUCK_TYPES = {"STRING": "VARCHAR", "INTEGER": "BIGINT", "FLOAT": "DOUBLE", "TIMESTAMP": "TIMESTAMPTZ", "BOOLEAN": "BOOLEAN"}


def _json_default(value):
    if isinstance(value, (datetime, date)):
        return value.isoformat()
    raise TypeError(type(value))


def to_ndjson(rows):
    return "".join(json.dumps(r, ensure_ascii=False, default=_json_default) + "\n" for r in rows)


class Warehouse:
    def __init__(self, pipeline_cfg, tables_cfg):
        self.cfg = pipeline_cfg
        self.tables = {t["table_id"]: t for t in tables_cfg["tables"]}
        self.dataset = pipeline_cfg["landing"]["dataset"]

    def object_path(self, table, run_id, run_date):
        return f'{self.cfg["landing"]["object_prefix"]}/{table}/dt={run_date}/{run_id}.ndjson'

    def watermark(self):
        sql = f"select max(watermark) from {self._fq('collect_runs')} where status = 'success'"
        value = self._scalar(sql)
        return value

    def known_revisions(self):
        sql = f"select code, max(rev) as rev from {self._fq('products')} group by code"
        return {code: rev for code, rev in self._rows(sql)}

    def enriched_hashes(self, prompt_version):
        sql = f"select distinct ingredients_hash from {self._fq('label_enrichment')} where prompt_version = '{prompt_version}'"
        return {h for (h,) in self._rows(sql)}

    def latest_products(self):
        sql = f"""
            select code, ingredients_hash, ingredients_text, ingredients_text_fr, ingredients_text_ar, lang,
                   coalesce(unique_scans_n, 0) as popularity
            from (
                select *, row_number() over (partition by code order by rev desc, collected_at desc) as rn
                from {self._fq('products')}
            ) where rn = 1 and ingredients_hash is not null
        """
        cols = ["code", "ingredients_hash", "ingredients_text", "ingredients_text_fr", "ingredients_text_ar", "lang", "popularity"]
        return [dict(zip(cols, r)) for r in self._rows(sql)]


class LocalWarehouse(Warehouse):
    def __init__(self, pipeline_cfg, tables_cfg, root):
        super().__init__(pipeline_cfg, tables_cfg)
        import duckdb

        self.root = Path(root)
        self.root.mkdir(parents=True, exist_ok=True)
        self.con = duckdb.connect(str(self.root / "warehouse.duckdb"))
        self.con.execute(f"create schema if not exists {self.dataset}")
        for table_id, spec in self.tables.items():
            cols = ", ".join(f'{c["name"]} {DUCK_TYPES[c["type"]]}' for c in spec["schema"])
            self.con.execute(f"create table if not exists {self._fq(table_id)} ({cols})")
            for c in spec["schema"]:
                self.con.execute(f'alter table {self._fq(table_id)} add column if not exists {c["name"]} {DUCK_TYPES[c["type"]]}')

    def _fq(self, table):
        return f"{self.dataset}.{table}"

    def _rows(self, sql):
        return self.con.execute(sql).fetchall()

    def _scalar(self, sql):
        return self.con.execute(sql).fetchone()[0]

    def land(self, table, rows, run_id, run_date):
        if not rows:
            return None
        path = self.root / "landing-raw" / self.object_path(table, run_id, run_date)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(to_ndjson(rows), encoding="utf-8")
        cols = [c["name"] for c in self.tables[table]["schema"]]
        types = ", ".join(f"'{c['name']}': '{DUCK_TYPES[c['type']]}'" for c in self.tables[table]["schema"])
        self.con.execute(
            f"insert into {self._fq(table)} ({', '.join(cols)}) "
            f"select {', '.join(cols)} from read_json(?, format='newline_delimited', columns={{{types}}})",
            [str(path)],
        )
        log.info("landed %s rows into %s (%s)", len(rows), table, path)
        return str(path)


class GcpWarehouse(Warehouse):
    def __init__(self, pipeline_cfg, tables_cfg, project_id, bucket):
        super().__init__(pipeline_cfg, tables_cfg)
        from google.cloud import bigquery, storage

        self.bigquery = bigquery
        self.project_id = project_id
        self.bq = bigquery.Client(project=project_id)
        self.bucket = storage.Client(project=project_id).bucket(bucket)

    def _fq(self, table):
        return f"`{self.project_id}.{self.dataset}.{table}`"

    def _rows(self, sql):
        return [tuple(r.values()) for r in self.bq.query(sql).result()]

    def _scalar(self, sql):
        rows = self._rows(sql)
        return rows[0][0] if rows else None

    def _schema(self, table):
        return [
            self.bigquery.SchemaField(c["name"], c["type"], mode=c.get("mode", "NULLABLE"))
            for c in self.tables[table]["schema"]
        ]

    def land(self, table, rows, run_id, run_date):
        if not rows:
            return None
        blob_name = self.object_path(table, run_id, run_date)
        self.bucket.blob(blob_name).upload_from_string(to_ndjson(rows), content_type="application/x-ndjson")
        uri = f"gs://{self.bucket.name}/{blob_name}"
        job = self.bq.load_table_from_uri(
            uri,
            f"{self.project_id}.{self.dataset}.{table}",
            job_config=self.bigquery.LoadJobConfig(
                source_format=self.bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
                schema=self._schema(table),
                write_disposition=self.bigquery.WriteDisposition.WRITE_APPEND,
                schema_update_options=[self.bigquery.SchemaUpdateOption.ALLOW_FIELD_ADDITION],
            ),
        )
        job.result()
        log.info("landed %s rows into %s (%s)", len(rows), table, uri)
        return uri


def build_warehouse(pipeline_cfg, tables_cfg):
    backend = os.getenv("PIPELINE_BACKEND", "local")
    if backend == "gcp":
        project_id = os.environ["GCP_PROJECT_ID"]
        bucket = os.getenv("LANDING_BUCKET", f'{project_id}-{pipeline_cfg["landing"]["bucket_suffix"]}')
        return GcpWarehouse(pipeline_cfg, tables_cfg, project_id, bucket)
    root = os.getenv("LOCAL_DATA_DIR", str(Path(__file__).resolve().parents[1] / "data"))
    return LocalWarehouse(pipeline_cfg, tables_cfg, root)
