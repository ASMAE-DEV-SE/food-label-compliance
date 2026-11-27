import json
import logging
import os
import re
import time

import requests

log = logging.getLogger(__name__)

PROMPT_VERSION = "v2-grounded"

SYSTEM_PROMPT = (
    "You normalise food ingredient lists printed on labels sold in Morocco. "
    "The text may be French, Arabic, English, Spanish, German, Dutch or a mix, and may contain OCR noise. "
    "For every ingredient actually written in the text, return its short generic English name and the exact "
    "substring of the original text you translated it from (copy it character for character). "
    "Include sub-ingredients inside parentheses. Ignore percentages, nutrition values, addresses and claims. "
    "Items introduced by 'may contain', 'peut contenir', 'kann enthalten', 'puede contener', 'traces', 'قد يحتوي' "
    "go only to may_contain. Never add an ingredient that is not written in the text. "
    "If the text is not an ingredient list, return empty lists."
)

ITEM = {
    "type": "object",
    "properties": {"name": {"type": "string"}, "source": {"type": "string"}},
    "required": ["name", "source"],
    "additionalProperties": False,
}

RESPONSE_SCHEMA = {
    "type": "object",
    "properties": {
        "source_lang": {"type": "string", "enum": ["fr", "ar", "en", "es", "de", "nl", "it", "mixed", "unknown"]},
        "ingredients": {"type": "array", "items": ITEM},
        "may_contain": {"type": "array", "items": ITEM},
    },
    "required": ["source_lang", "ingredients", "may_contain"],
    "additionalProperties": False,
}

PERCENT = re.compile(r"\(?\s*\d+(?:[.,]\d+)?\s*%\s*\)?")


def _norm(text):
    return " ".join(str(text).lower().replace("_", " ").split())


def _ground(items, original):
    kept, dropped = [], 0
    haystack = _norm(original)
    for item in items or []:
        source = _norm(item.get("source", ""))
        name = " ".join(PERCENT.sub(" ", _norm(item.get("name", "")).replace("|", " ")).split())
        if not name or name.startswith(("may contain", "traces", "trace of")):
            continue
        if not source or source not in haystack:
            dropped += 1
            continue
        if name not in kept:
            kept.append(name)
    return kept, dropped


class IngredientNormalizer:
    def __init__(self, cfg):
        self.base_url = os.getenv(cfg["base_url_env"], cfg["default_base_url"]).rstrip("/")
        self.model = os.getenv(cfg["model_env"], cfg["default_model"])
        self.api_key = os.getenv(cfg["api_key_env"], "")
        self.timeout = cfg["timeout_s"]
        self.temperature = cfg["temperature"]
        self.session = requests.Session()
        if self.api_key:
            self.session.headers["Authorization"] = f"Bearer {self.api_key}"

    def normalize(self, text):
        text = text[:4000]
        payload = {
            "model": self.model,
            "temperature": self.temperature,
            "messages": [
                {"role": "system", "content": SYSTEM_PROMPT},
                {"role": "user", "content": text},
            ],
            "response_format": {
                "type": "json_schema",
                "json_schema": {"name": "ingredients", "schema": RESPONSE_SCHEMA, "strict": True},
            },
        }
        started = time.monotonic()
        for attempt in range(1, 4):
            resp = self.session.post(f"{self.base_url}/chat/completions", json=payload, timeout=self.timeout)
            if resp.status_code == 429:
                time.sleep(int(resp.headers.get("retry-after", 10 * attempt)))
                continue
            resp.raise_for_status()
            content = resp.json()["choices"][0]["message"]["content"]
            try:
                data = json.loads(content)
            except json.JSONDecodeError:
                log.warning("invalid json from model, attempt %s", attempt)
                continue
            ingredients, dropped_i = _ground(data.get("ingredients"), text)
            may_contain, dropped_m = _ground(data.get("may_contain"), text)
            return {
                "source_lang": data.get("source_lang") or "unknown",
                "ingredients_en": " | ".join(ingredients) or None,
                "may_contain_en": " | ".join(may_contain) or None,
                "ungrounded_n": dropped_i + dropped_m,
                "prompt_version": PROMPT_VERSION,
                "model": self.model,
                "latency_ms": int((time.monotonic() - started) * 1000),
            }
        raise RuntimeError("model did not return a valid answer")
