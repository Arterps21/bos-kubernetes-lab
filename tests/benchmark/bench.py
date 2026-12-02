#!/usr/bin/env python3
import csv
import http.client
import json
import statistics
import subprocess
import sys
import time
from pathlib import Path

mode = sys.argv[1]
folder = Path(sys.argv[2])
count = 200

url = "/api/v1/namespaces/bos-benchmark/pods?dryRun=All"


def load_pod(filename):
    text = subprocess.check_output(
        ["kubectl", "create", "--dry-run=client", "-f", filename, "-o", "json"],
        text=True
    )
    return json.loads(text)


def send(connection, pod):
    start = time.perf_counter()

    connection.request(
        "POST",
        url,
        json.dumps(pod),
        {"Content-Type": "application/json"}
    )

    response = connection.getresponse()
    message = response.read().decode(errors="replace")
    ms = (time.perf_counter() - start) * 1000

    return response.status, message, ms


def measure():
    safe = load_pod("tests/benchmark/safe.yaml")
    unsafe = load_pod("tests/benchmark/unsafe.yaml")

    connection = http.client.HTTPConnection("127.0.0.1", 18081, timeout=5)
    output = folder / f"{mode}.csv"

    with output.open("w", newline="") as file:
        writer = csv.writer(file)
        writer.writerow(["mode", "scenario", "http_status", "latency_ms"])

        for i in range(count + 10):
            for name, pod in [("safe", safe), ("unsafe", unsafe)]:
                status, message, ms = send(connection, pod)

                denied = name == "unsafe" and mode != "baseline"

                if denied:
                    correct = (
                        400 <= status < 500
                        and "bench: hostNetwork forbidden" in message
                    )
                else:
                    correct = status == 201

                if not correct or ms > 3000:
                    sys.exit(
                        f"Unexpected response: {mode}/{name}, "
                        f"HTTP {status}, {ms:.0f} ms: {message[:250]}"
                    )

                # Первые 10 запросов каждого типа не учитываем
                if i >= 10:
                    writer.writerow([mode, name, status, round(ms, 3)])

                time.sleep(0.1)

            if i >= 10 and (i - 9) % 50 == 0:
                print(f"{mode}: {i - 9}/200", flush=True)

    connection.close()
    print(f"Saved: {output}")


def summary():
    print("mode          test        mean(ms)  p50(ms)  p95(ms)")

    for name in ["baseline", "vap", "gatekeeper", "kyverno"]:
        with (folder / f"{name}.csv").open() as file:
            rows = list(csv.DictReader(file))

        for scenario in ["safe", "unsafe"]:
            values = sorted(
                float(row["latency_ms"])
                for row in rows
                if row["scenario"] == scenario
            )

            if len(values) != count:
                sys.exit(f"Incorrect sample count: {name}/{scenario}")

            mean = statistics.mean(values)
            p50 = statistics.median(values)
            p95 = values[189]

            print(
                f"{name:<13} {scenario:<10} "
                f"{mean:>8.2f} {p50:>8.2f} {p95:>8.2f}"
            )


folder.mkdir(parents=True, exist_ok=True)

if mode == "summary":
    summary()
else:
    measure()
