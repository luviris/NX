"""Report P50/P95 and the sampled peak RSS for each completed local run."""
import csv
import json
import math
from pathlib import Path
import statistics
import sys


def stats(values):
    rows = sorted(values)
    if not rows:
        return None
    return dict(count=len(rows), p50=round(statistics.median(rows), 2),
                p95=round(rows[math.ceil(len(rows) * .95) - 1], 2))


def summarize(directory):
    nav = json.loads((directory / "navigation.json").read_text())
    assert len(nav) >= 30
    print(directory.name, "failed or offset > 3px", sum(row["error"] > 3 for row in nav))
    for key in ("home", "detail", "back"):
        print(key, stats([row[key] for row in nav]))
    if not (directory / "scans.json").exists():
        return
    progress = json.loads((directory / "progress.json").read_text())
    print("scan", stats(json.loads((directory / "scans.json").read_text())), progress)
    with (directory / "rss.csv").open() as f:
        samples = list(csv.DictReader(f))
    for key in ("hostKiB", "contentKiB"):
        rss = [int(row[key]) for row in samples if row[key]]
        if rss:
            print(key, "peakMiB", round(max(rss) / 1024, 2), "n", len(rss))


if __name__ == "__main__":
    for arg in sys.argv[1:]:
        summarize(Path(arg))
