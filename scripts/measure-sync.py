#!/usr/bin/env python3
"""Compute visual minus acoustic onset times from one annotated recording."""
import argparse
import csv
import math
import statistics


def measure(stream, baseline_ms=0.0):
    if not math.isfinite(baseline_ms):
        raise ValueError("Geçersiz kayıt sapması")
    reader = csv.DictReader(stream)
    if reader.fieldnames != ["vocal_ms", "display_ms"]:
        raise ValueError("Başlık vocal_ms,display_ms olmalı")
    errors = []
    seen = set()
    for row in reader:
        try:
            vocal, display = float(row["vocal_ms"]), float(row["display_ms"])
            error = display - vocal - baseline_ms
            if None in row or min(vocal, display) < 0 or not math.isfinite(error):
                raise ValueError
        except (ValueError, TypeError):
            raise ValueError(f"Satır {reader.line_num} geçersiz") from None
        if vocal in seen:
            raise ValueError(f"Satır {reader.line_num} aynı vokal başlangıcını yineliyor")
        seen.add(vocal)
        errors.append(error)
    if not errors:
        raise ValueError("En az bir başlangıç çifti gerekli")
    absolute = sorted(map(abs, errors))
    return (len(errors), statistics.median(errors), statistics.mean(absolute),
            absolute[math.ceil(0.95 * len(errors)) - 1])


def main():
    parser = argparse.ArgumentParser(description="Aynı kayıtta işaretlenmiş vokal ve görüntü zamanlarını karşılaştırır.")
    parser.add_argument("csv_file")
    parser.add_argument("--baseline-ms", type=float, default=0,
                        help="Ölçülen kayıt sapması (görüntü eksi ses, ms)")
    args = parser.parse_args()
    try:
        with open(args.csv_file, encoding="utf-8-sig", newline="") as stream:
            count, median, mae, p95 = measure(stream, args.baseline_ms)
    except (OSError, ValueError, csv.Error) as exc:
        parser.error(str(exc))
    print(f"{count} örnek · medyan {median:+.1f} ms (− erken, + geç)")
    print(f"Ortalama mutlak fark {mae:.1f} ms · mutlak P95 {p95:.1f} ms")


if __name__ == "__main__":
    main()
