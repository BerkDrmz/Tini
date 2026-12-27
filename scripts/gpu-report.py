"""Report active GPU intervals attributed to a Tını test process by xctrace."""
import argparse
from collections import Counter
from xml.etree import ElementTree as ET


def read_intervals(path, pid):
    tree = ET.parse(path)
    refs = {node.get("id"): node for node in tree.iter() if node.get("id")}
    columns = [column.findtext("mnemonic") for column in tree.findall(".//col")]
    intervals = []
    for row in tree.iter("row"):
        fields = {key: refs[cell.get("ref")] if cell.get("ref") else cell
                  for key, cell in zip(columns, row)}
        process = fields["process"]
        child = process.find("pid")
        if child is None:
            continue
        if child.get("ref"):
            child = refs[child.get("ref")]
        if child.text != str(pid) or fields["state"].get("fmt") != "Active":
            continue
        if fields["event-depth"].text != "0":
            continue
        start = int(fields["start"].text)
        duration = int(fields["duration"].text)
        intervals.append((start, start + duration, fields["channel-name"].get("fmt")))
    return sorted(intervals)


def active_ns(intervals):
    # Compute and render engines can run simultaneously. Count elapsed time once.
    total = end = 0
    for start, stop, _ in intervals:
        total += max(0, stop - max(start, end))
        end = max(stop, end)
    return total


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("xml", help="exported metal-gpu-intervals table")
    parser.add_argument("pid", type=int)
    parser.add_argument("--seconds", type=float, help="limit to the first N seconds of the trace")
    args = parser.parse_args()
    spans = read_intervals(args.xml, args.pid)
    if args.seconds is not None:
        limit = int(args.seconds * 1e9)
        spans = [(start, min(end, limit), channel) for start, end, channel in spans if start < limit]
    if not spans:
        parser.error("No attributable GPU intervals. Check the PID, trace and target.")
    print("GPU active time (ms)", round(active_ns(spans) / 1e6, 6))
    print("Interval counts", dict(Counter(span[2] for span in spans)))
