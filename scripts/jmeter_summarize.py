import csv
import statistics
import sys


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: jmeter_summarize.py <results.jtl> <summary.json>")
    codes = {}
    elapsed = []
    with open(sys.argv[1], "r", encoding="utf-8", newline="") as source:
        reader = csv.DictReader(source)
        for row in reader:
            code = row.get("responseCode", "")
            codes[code] = codes.get(code, 0) + 1
            try:
                elapsed.append(int(row.get("elapsed", "0")))
            except ValueError:
                pass
    elapsed.sort()
    p95 = elapsed[int(len(elapsed) * 0.95) - 1] if elapsed else 0
    summary = {
        "total": len(elapsed),
        "codes": codes,
        "p95_ms": p95,
        "avg_ms": round(statistics.mean(elapsed), 2) if elapsed else 0,
        "max_ms": max(elapsed) if elapsed else 0,
    }
    import json
    with open(sys.argv[2], "w", encoding="utf-8") as target:
        json.dump(summary, target, ensure_ascii=False, indent=2)
    print(json.dumps(summary, ensure_ascii=False))


if __name__ == "__main__":
    main()
