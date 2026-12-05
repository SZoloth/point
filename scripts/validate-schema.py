# /// script
# dependencies = ["jsonschema"]
# ///
"""Validate annotations against the Annotation Format Schema.
Usage: curl -s $POINT_URL/sessions/<id> | uv run scripts/validate-schema.py   (or pipe a JSON list/object)"""
import json, sys, urllib.request, jsonschema
SCHEMA_URL = "https://agentation.com/schema/annotation.v1.1.json"
schema = json.load(urllib.request.urlopen(SCHEMA_URL))
data = json.load(sys.stdin)
anns = data.get("annotations", data) if isinstance(data, dict) else data
anns = anns if isinstance(anns, list) else [anns]
bad = 0
for a in anns:
    errs = list(jsonschema.Draft202012Validator(schema).iter_errors(a))
    for e in errs: print(f"{a.get('id')}: {e.json_path}: {e.message}")
    bad += bool(errs)
print(f"{len(anns) - bad}/{len(anns)} annotations valid")
sys.exit(1 if bad or not anns else 0)
