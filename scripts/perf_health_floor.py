#!/usr/bin/env python3
"""Measure the HTTP-only floor for a given concurrency without touching business logic."""
import argparse
import concurrent.futures
import threading
import time
import urllib.request


def run_one(url, barrier, timeout):
    barrier.wait()
    started = time.perf_counter()
    try:
        with urllib.request.urlopen(url, timeout=timeout) as response:
            response.read()
        return (time.perf_counter() - started) * 1000.0, 200
    except Exception as error:  # noqa: BLE001 - benchmark reports any failure
        return (time.perf_counter() - started) * 1000.0, str(error)


def main():
    parser = argparse.ArgumentParser(description="Measure concurrent HTTP health endpoint latency")
    parser.add_argument("--url", default="http://127.0.0.1:8080/actuator/health")
    parser.add_argument("--threads", type=int, default=200)
    parser.add_argument("--timeout", type=float, default=30.0)
    args = parser.parse_args()

    barrier = threading.Barrier(args.threads)
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.threads) as pool:
        results = list(pool.map(
            lambda _: run_one(args.url, barrier, args.timeout),
            range(args.threads)
        ))

    latencies = sorted(result[0] for result in results)
    failures = sum(1 for result in results if result[1] != 200)
    p95_index = max(0, int(len(latencies) * 0.95) - 1)
    print("url=%s threads=%s failures=%s avg=%.1fms p50=%.1fms p95=%.1fms max=%.1fms" % (
        args.url,
        args.threads,
        failures,
        sum(latencies) / len(latencies),
        latencies[len(latencies) // 2],
        latencies[p95_index],
        latencies[-1]
    ))


if __name__ == "__main__":
    main()
