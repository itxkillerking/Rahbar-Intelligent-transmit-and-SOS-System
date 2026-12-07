#!/usr/bin/env python3
"""
Builds a compact offline Pakistan populated-places gazetteer from official
GeoNames data (https://download.geonames.org/export/dump/, CC BY 4.0).

Never fabricates coordinates or entries: fails cleanly if upstream GeoNames
files cannot be fetched or read.
"""

from __future__ import annotations

import argparse
import io
import json
import sys
import urllib.request
import zipfile
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

PK_ZIP_URL = "https://download.geonames.org/export/dump/PK.zip"
ADMIN1_URL = "https://download.geonames.org/export/dump/admin1CodesASCII.txt"

PRIORITY_CODES = {"PPLC", "PPLA", "PPLA2", "PPLA3", "PPLA4", "PPLX"}
POPULATED_CODES = {"PPL", "PPLL", "PPLS", "PPLG", "PPLR", "PPLF"}

# Compact target cap to keep bundled asset comfortably in the ~0.5-2.0 MB range.
MAX_PLACES = 25000


def fetch_bytes(url: str, cache_path: Path | None = None, refresh: bool = False) -> bytes:
    if cache_path and cache_path.exists() and not refresh:
        return cache_path.read_bytes()

    req = urllib.request.Request(
        url,
        headers={"User-Agent": "RAHBAR-FYP-Offline-Gazetteer-Builder/1.0"},
    )
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = resp.read()

    if cache_path:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        cache_path.write_bytes(data)
    return data


def parse_admin1(raw_bytes: bytes) -> dict[str, str]:
    admin1: dict[str, str] = {}
    for line in raw_bytes.decode("utf-8", errors="replace").splitlines():
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        code = parts[0].strip()
        if not code.startswith("PK."):
            continue
        admin1_id = code.split(".", 1)[1]
        name = parts[1].strip()
        # Normalize long official suffixes for cleaner display
        name = (
            name.replace(" Province", "")
            .replace(" Territory", "")
            .replace(" Capital", "")
            .strip()
        )
        if name == "Islamabad":
            name = "Islamabad"
        admin1[admin1_id] = name
    return admin1


def parse_pk_places(
    pk_zip_bytes: bytes,
    admin1_map: dict[str, str],
    max_places: int = MAX_PLACES,
) -> tuple[list[list[object]], Counter[str]]:
    with zipfile.ZipFile(io.BytesIO(pk_zip_bytes)) as zf:
        txt_names = [n for n in zf.namelist() if n.lower() == "pk.txt"]
        if not txt_names:
            raise RuntimeError("PK.txt not found inside PK.zip")
        raw_txt = zf.read(txt_names[0]).decode("utf-8", errors="replace")

    priority_entries: list[tuple[int, str, float, float, str, str, int]] = []
    populated_entries: list[tuple[int, str, float, float, str, str, int]] = []
    other_p_entries: list[tuple[int, str, float, float, str, str, int]] = []
    raw_counts: Counter[str] = Counter()

    seen_keys: set[tuple[str, str, float, float]] = set()

    for line in raw_txt.splitlines():
        if not line:
            continue
        cols = line.split("\t")
        if len(cols) < 15:
            continue

        feature_class = cols[6].strip()
        feature_code = cols[7].strip()
        country_code = cols[8].strip()
        if country_code != "PK" or feature_class != "P":
            continue

        raw_counts[feature_code] += 1
        name = (cols[2].strip() or cols[1].strip())
        if not name:
            continue

        try:
            lat = round(float(cols[4]), 5)
            lng = round(float(cols[5]), 5)
        except ValueError:
            continue

        admin1_code = cols[10].strip()
        if admin1_code not in admin1_map:
            admin1_code = ""

        try:
            population = max(0, int(cols[14] or 0))
        except ValueError:
            population = 0

        dedup_key = (name.lower(), admin1_code, round(lat, 4), round(lng, 4))
        if dedup_key in seen_keys:
            continue
        seen_keys.add(dedup_key)

        rank = 0 if feature_code == "PPLC" else (1 if feature_code.startswith("PPLA") else (2 if feature_code == "PPLX" else 3))
        record = (rank, name, lat, lng, admin1_code, feature_code, population)

        if feature_code in PRIORITY_CODES:
            priority_entries.append(record)
        elif feature_code in POPULATED_CODES and population > 0:
            populated_entries.append(record)
        elif feature_code in {"PPL", "PPLS", "PPLL"}:
            other_p_entries.append(record)

    priority_entries.sort(key=lambda r: (r[0], -r[6], r[1]))
    populated_entries.sort(key=lambda r: (-r[6], r[1]))
    other_p_entries.sort(key=lambda r: (r[4], r[1]))

    selected = list(priority_entries)
    remaining = max(0, max_places - len(selected))
    if remaining > 0:
        selected.extend(populated_entries[:remaining])
    remaining = max(0, max_places - len(selected))
    # Fill remaining capacity deterministically only with evenly distributed PPL entries across regions
    if remaining > 0 and other_p_entries:
        step = max(1, len(other_p_entries) // remaining)
        selected.extend(other_p_entries[::step][:remaining])

    compact_places: list[list[object]] = [
        [r[1], r[2], r[3], r[4], r[5], r[6]] for r in selected
    ]
    selected_counts = Counter(r[5] for r in selected)
    return compact_places, selected_counts


def main() -> int:
    parser = argparse.ArgumentParser(description="Build GeoNames offline Pakistan gazetteer JSON.")
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("assets/data/pakistan_places_offline.json"),
        help="Output JSON asset path",
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path("scratch/geonames"),
        help="Local download cache directory (gitignored)",
    )
    parser.add_argument("--refresh", action="store_true", help="Force re-download from GeoNames")
    args = parser.parse_args()

    try:
        pk_zip_bytes = fetch_bytes(
            PK_ZIP_URL,
            cache_path=args.cache_dir / "PK.zip",
            refresh=args.refresh,
        )
        admin1_bytes = fetch_bytes(
            ADMIN1_URL,
            cache_path=args.cache_dir / "admin1CodesASCII.txt",
            refresh=args.refresh,
        )
    except Exception as exc:
        print(f"ERROR: Failed downloading GeoNames data: {exc}", file=sys.stderr)
        return 1

    admin1_map = parse_admin1(admin1_bytes)
    places, counts = parse_pk_places(pk_zip_bytes, admin1_map)

    payload = {
        "meta": {
            "source": "GeoNames PK.zip (PK.txt + admin1CodesASCII.txt)",
            "attribution": "GeoNames (https://www.geonames.org/) licensed under CC BY 4.0",
            "generated_utc": datetime.now(timezone.utc).isoformat(),
            "count": len(places),
            "feature_counts": dict(counts),
        },
        "admin1": admin1_map,
        # Schema per row: [name, lat, lng, admin1_code, feature_code, population]
        "places": places,
    }

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(payload, ensure_ascii=False, separators=(",", ":")),
        encoding="utf-8",
    )
    size_bytes = args.output.stat().st_size
    print(
        f"Generated {args.output} with {len(places)} real GeoNames Pakistan places "
        f"({size_bytes / 1024:.1f} KB, counts={dict(counts)})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
