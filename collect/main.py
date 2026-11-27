import argparse
import json
import logging
import re
import time
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

import yaml

from llm_enrich import PROMPT_VERSION, IngredientNormalizer
from off_client import OpenFoodFactsClient, ingredients_source
from storage import build_warehouse

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
log = logging.getLogger("collect")

CONFIG_DIR = Path(__file__).resolve().parent / "config"


def load_config():
    pipeline = yaml.safe_load((CONFIG_DIR / "pipeline.yaml").read_text(encoding="utf-8"))
    tables = yaml.safe_load((CONFIG_DIR / "tables.yaml").read_text(encoding="utf-8"))
    return pipeline, tables


ARABIC = re.compile(r"[؀-ۿ]")


def needs_translation(product):
    text, lang = ingredients_source(product)
    if not text:
        return False
    return bool(ARABIC.search(text)) or (lang or "").lower() not in ("fr", "en")


def run(max_products=None, max_llm_calls=None, skip_llm=False, max_llm_minutes=None):
    pipeline, tables = load_config()
    warehouse = build_warehouse(pipeline, tables)
    started = datetime.now(timezone.utc)
    run_id = started.strftime("%Y%m%dT%H%M%SZ") + "-" + uuid.uuid4().hex[:6]
    run_date = started.date().isoformat()

    watermark = warehouse.watermark()
    if watermark is None:
        since = datetime.fromisoformat(pipeline["source"]["first_run_since"]).replace(tzinfo=timezone.utc)
    else:
        since = watermark - timedelta(hours=1)
    log.info("run %s: collecting products modified since %s", run_id, since.isoformat())

    known = warehouse.known_revisions()
    client = OpenFoodFactsClient(pipeline["source"])
    fetched, new_rows, max_seen = 0, [], since
    for row in client.modified_since(since.timestamp(), limit=max_products):
        fetched += 1
        if row["last_modified_at"] and row["last_modified_at"] > max_seen:
            max_seen = row["last_modified_at"]
        if not row["code"] or known.get(row["code"], -1) >= row["rev"]:
            continue
        row.update(run_id=run_id, collected_at=started)
        new_rows.append(row)
    warehouse.land("products", new_rows, run_id, run_date)
    log.info("fetched %s products, %s new revisions", fetched, len(new_rows))

    llm_calls, backlog = 0, 0
    if not skip_llm:
        llm_cfg = pipeline["llm"]
        budget = max_llm_calls if max_llm_calls is not None else llm_cfg["max_calls_per_run"]
        minutes = max_llm_minutes if max_llm_minutes is not None else llm_cfg["max_minutes_per_run"]
        deadline = time.monotonic() + minutes * 60
        done = warehouse.enriched_hashes(PROMPT_VERSION)
        todo = [p for p in warehouse.latest_products() if p["ingredients_hash"] not in done]
        todo.sort(key=lambda p: (needs_translation(p), p["popularity"]), reverse=True)
        normalizer = IngredientNormalizer(llm_cfg)
        enriched, batch_no = [], 0
        for product in todo[:budget]:
            if time.monotonic() > deadline:
                log.info("time budget of %s min reached, stopping enrichment", minutes)
                break
            text, _ = ingredients_source(product)
            try:
                result = normalizer.normalize(text)
            except Exception as exc:
                log.warning("enrichment failed for %s: %s", product["code"], exc)
                continue
            llm_calls += 1
            result.update(
                code=product["code"],
                ingredients_hash=product["ingredients_hash"],
                run_id=run_id,
                enriched_at=datetime.now(timezone.utc),
            )
            enriched.append(result)
            if len(enriched) == 25:
                batch_no += 1
                warehouse.land("label_enrichment", enriched, f"{run_id}-{batch_no:03d}", run_date)
                log.info("enriched %s/%s", llm_calls, min(budget, len(todo)))
                enriched = []
        warehouse.land("label_enrichment", enriched, f"{run_id}-{batch_no + 1:03d}", run_date)
        backlog = max(0, len(todo) - llm_calls)
        log.info("llm calls: %s, backlog left: %s", llm_calls, backlog)

    summary = {
        "run_id": run_id,
        "started_at": started,
        "finished_at": datetime.now(timezone.utc),
        "since": since,
        "watermark": max_seen,
        "products_fetched": fetched,
        "products_new_revision": len(new_rows),
        "llm_calls": llm_calls,
        "llm_backlog": backlog,
        "status": "success",
    }
    warehouse.land("collect_runs", [summary], run_id, run_date)
    return {k: (v.isoformat() if isinstance(v, datetime) else v) for k, v in summary.items()}


def collect_http(request):
    args = request.args
    result = run(
        max_products=int(args["max_products"]) if "max_products" in args else None,
        max_llm_calls=int(args["max_llm_calls"]) if "max_llm_calls" in args else None,
        skip_llm=args.get("skip_llm") == "true",
        max_llm_minutes=int(args["max_llm_minutes"]) if "max_llm_minutes" in args else None,
    )
    return json.dumps({"status": "ok", **result}), 200, {"Content-Type": "application/json"}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="collect moroccan food labels from open food facts")
    parser.add_argument("--max-products", type=int)
    parser.add_argument("--max-llm-calls", type=int)
    parser.add_argument("--max-llm-minutes", type=int)
    parser.add_argument("--skip-llm", action="store_true")
    a = parser.parse_args()
    print(json.dumps(run(a.max_products, a.max_llm_calls, a.skip_llm, a.max_llm_minutes), indent=2))
