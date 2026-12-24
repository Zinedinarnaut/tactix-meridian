#!/usr/bin/env python3
"""Alternate two disposable Atlas benchmark builds on the same local gallery."""
import argparse
import json
from pathlib import Path
from statistics import median
import bench


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("baseline", type=Path, help="Saved copy of the earlier Benchmark Atlas.app")
    parser.add_argument("output", type=Path)
    parser.add_argument("--pairs", type=int, default=4)
    parser.add_argument("--debug", action="store_true")
    args = parser.parse_args()
    if args.output.exists() or not 1 <= args.pairs <= 20:
        parser.error("Use a new output file and 1 to 20 pairs")
    paths = {"before": args.baseline.resolve(), "after": bench.APPS["Atlas"].resolve()}
    if paths["before"] == paths["after"]:
        parser.error("The baseline and new build must be different copies")
    versions = {}
    for name, path in paths.items():
        bench.APPS["Atlas"] = path
        versions[name] = bench.version("Atlas")  # rejects production bundles
    data = {"versions": versions, "pairs": [], "excluded": []}
    pages = bench.assets()
    print(versions, flush=True)
    for number in range(1, args.pairs + 1):
        order = ["before", "after"] if number % 2 else ["after", "before"]
        for attempt in range(4):
            workload = bench.competing()
            pair = {"pair": number, "other_graphics_job": workload is not None}
            try:
                for name in order:
                    if bench.competing() != workload:
                        raise RuntimeError("Background workload changed")
                    bench.APPS["Atlas"] = paths[name]
                    run = bench.trial("Atlas", number, pages, bench.WORK / "launch", args.debug, workload)
                    events = run["events"]
                    pair[name] = {
                        "paint_ms": [round(e["ms"], 2) for e in events if e["action"] == "opened"],
                        "first_byte_ms": [round(e["ttfb"], 2) for e in events if e["action"] == "opened"],
                        "return_ms": [round(e["ms"], 2) for e in events if e["action"] == "returned"],
                        "scroll_p95_ms": run["metrics"]["scroll_p95_ms"]
                    }
                    print(number, name, pair[name]["paint_ms"], flush=True)
                if bench.competing() != workload:
                    raise RuntimeError("Background workload changed")
            except RuntimeError as error:
                if not (str(error) == "Background workload changed" or str(error).startswith("Timed out after")) or attempt == 3:
                    raise
                data["excluded"].append({"pair": number, "reason": str(error)})
                print("Discarding unmatched pair", number, str(error), flush=True)
                continue
            data["pairs"].append(pair)
            break
    for name in paths:
        data[name] = {field: round(median(value for pair in data["pairs"] for value in pair[name][field]), 2)
                      for field in ("paint_ms", "first_byte_ms", "return_ms")}
        print(name, "median", data[name])
    with args.output.open("x") as f:
        json.dump(data, f, indent=2, allow_nan=False)
        f.write("\n")


if __name__ == "__main__":
    main()
