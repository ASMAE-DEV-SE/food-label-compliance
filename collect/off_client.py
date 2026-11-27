import hashlib
import logging
import time
from datetime import datetime, timezone

import requests

log = logging.getLogger(__name__)

FIELDS = [
    "code", "rev", "product_name", "product_name_ar", "brands", "categories", "lang",
    "quantity", "product_quantity", "product_quantity_unit",
    "ingredients_text", "ingredients_text_fr", "ingredients_text_ar",
    "allergens", "traces", "additives", "additives_n", "nutriscore_grade", "nova_group",
    "completeness", "unique_scans_n", "stores", "created_t", "last_modified_t",
]


def _as_list_text(value):
    if value is None:
        return None
    if isinstance(value, list):
        return ",".join(str(v) for v in value) or None
    return str(value) or None


def _as_int(value):
    try:
        return int(value) if value not in (None, "") else None
    except (TypeError, ValueError):
        return None


def _as_float(value):
    try:
        return float(value) if value not in (None, "") else None
    except (TypeError, ValueError):
        return None


def _ts(epoch):
    epoch = _as_int(epoch)
    return datetime.fromtimestamp(epoch, tz=timezone.utc) if epoch else None


def ingredients_source(row):
    for key, lang in (("ingredients_text", None), ("ingredients_text_fr", "fr"), ("ingredients_text_ar", "ar")):
        text = (row.get(key) or "").strip()
        if text:
            return text, lang or row.get("lang") or "unknown"
    return None, None


def ingredients_hash(row):
    parts = [(row.get(k) or "").strip() for k in ("ingredients_text", "ingredients_text_fr", "ingredients_text_ar")]
    if not any(parts):
        return None
    return hashlib.sha256("\x1f".join(parts).encode("utf-8")).hexdigest()


def normalize(hit):
    row = {
        "code": str(hit.get("code") or "").strip(),
        "rev": _as_int(hit.get("rev")) or 0,
        "product_name": hit.get("product_name") or None,
        "product_name_ar": hit.get("product_name_ar") or None,
        "brands": _as_list_text(hit.get("brands")),
        "categories": _as_list_text(hit.get("categories")),
        "lang": hit.get("lang") or None,
        "quantity": hit.get("quantity") or None,
        "product_quantity": _as_float(hit.get("product_quantity")),
        "product_quantity_unit": hit.get("product_quantity_unit") or None,
        "ingredients_text": hit.get("ingredients_text") or None,
        "ingredients_text_fr": hit.get("ingredients_text_fr") or None,
        "ingredients_text_ar": hit.get("ingredients_text_ar") or None,
        "allergens": _as_list_text(hit.get("allergens")),
        "traces": _as_list_text(hit.get("traces")),
        "additives": _as_list_text(hit.get("additives")),
        "additives_n": _as_int(hit.get("additives_n")),
        "nutriscore_grade": hit.get("nutriscore_grade") or None,
        "nova_group": _as_int(hit.get("nova_group")),
        "completeness": _as_float(hit.get("completeness")),
        "unique_scans_n": _as_int(hit.get("unique_scans_n")),
        "stores": _as_list_text(hit.get("stores")),
        "created_at": _ts(hit.get("created_t")),
        "last_modified_at": _ts(hit.get("last_modified_t")),
    }
    row["ingredients_hash"] = ingredients_hash(row)
    return row


class OpenFoodFactsClient:
    def __init__(self, cfg):
        self.cfg = cfg
        self.session = requests.Session()
        self.session.headers["User-Agent"] = cfg["user_agent"]
        self._last_call = 0.0

    def _get(self, params):
        for attempt in range(1, self.cfg["max_retries"] + 1):
            wait = self.cfg["request_delay_s"] - (time.monotonic() - self._last_call)
            if wait > 0:
                time.sleep(wait)
            self._last_call = time.monotonic()
            try:
                resp = self.session.get(self.cfg["search_url"], params=params, timeout=self.cfg["timeout_s"])
                if resp.status_code == 200:
                    return resp.json()
                if resp.status_code not in (429, 500, 502, 503, 504):
                    resp.raise_for_status()
                log.warning("search api returned %s (attempt %s)", resp.status_code, attempt)
            except (requests.ConnectionError, requests.Timeout) as exc:
                log.warning("search api unreachable: %s (attempt %s)", exc, attempt)
            time.sleep(min(60, 2 ** attempt))
        raise RuntimeError("open food facts search api unavailable after retries")

    def modified_since(self, since_epoch, limit=None):
        page_size = self.cfg["page_size"]
        max_pages = self.cfg["max_hits_per_window"] // page_size
        cursor = int(since_epoch)
        seen = set()
        while True:
            query = f'{self.cfg["country_query"]} AND last_modified_t:>={cursor}'
            last_ts, fetched_in_window = cursor, 0
            for page in range(1, max_pages + 1):
                body = self._get({
                    "q": query,
                    "page": page,
                    "page_size": page_size,
                    "sort_by": "last_modified_t",
                    "fields": ",".join(FIELDS),
                })
                hits = body.get("hits", [])
                for hit in hits:
                    code = str(hit.get("code") or "")
                    if not code or code in seen:
                        continue
                    seen.add(code)
                    last_ts = max(last_ts, _as_int(hit.get("last_modified_t")) or last_ts)
                    yield normalize(hit)
                    if limit and len(seen) >= limit:
                        return
                fetched_in_window += len(hits)
                if len(hits) < page_size:
                    return
            if fetched_in_window == 0 or last_ts == cursor:
                return
            log.info("window full at %s hits, moving cursor to %s", fetched_in_window, last_ts)
            cursor = last_ts
