"""Offline verification tools for the AuraNote open-set review. No third-party dependencies."""

import argparse
import json
import math
import random
from collections import Counter, defaultdict
from itertools import permutations
from pathlib import Path


def read_turns(path):
    """Read RTTM for one recording, or JSON rows with start, end and label."""
    if path.suffix == ".rttm":
        rows = [line.split() for line in path.read_text().splitlines() if line.startswith("SPEAKER ")]
        if len({(row[1], row[2]) for row in rows}) > 1:
            raise ValueError("Expected a single recording and channel")
        return [(float(row[3]), float(row[3]) + float(row[4]), row[7]) for row in rows]
    payload = json.loads(path.read_text())
    rows = payload["turns"] if isinstance(payload, dict) else payload
    return [(float(row["start"]), float(row["end"]), str(row["label"])) for row in rows]


def max_correct(overlaps, reference_labels, system_labels):
    """Find a one-to-one global label mapping, allowing unmatched system labels."""
    bits = {label: 1 << i for i, label in enumerate(sorted(reference_labels))}
    if len(bits) > 16:
        raise ValueError("This small-fixture scorer supports at most 16 reference speakers")
    best = {0: 0.0}
    for system in sorted(system_labels):
        updated = dict(best)
        for mask, score in best.items():
            for reference, bit in bits.items():
                if not (mask & bit):
                    option = score + overlaps[reference, system]
                    updated[mask | bit] = max(updated.get(mask | bit, 0), option)
        best = updated
    return max(best.values())


def score(reference, system, duration):
    """Full file, no collar, including overlaps. '?' is an abstention."""
    events = defaultdict(list)
    events[0.0] = []
    events[duration] = []
    names = [set(), set()]
    for side, rows in enumerate((reference, system)):
        for start, end, label in rows:
            if not (math.isfinite(start) and math.isfinite(end)) or end < start:
                raise ValueError("Invalid turn")
            start, end = max(0.0, start), min(duration, end)
            if end <= start or label in ("", "?"):
                continue
            names[side].add(label)
            events[start].append((side, label, 1))
            events[end].append((side, label, -1))
    counts = [Counter(), Counter()]
    overlaps = Counter()
    ref_seconds = detectable = miss = false_alarm = 0.0
    times = sorted(events)
    for start, end in zip(times, times[1:]):
        for side, label, delta in events[start]:
            counts[side][label] += delta
        ref, hyp = [{key for key, value in counter.items() if value > 0} for counter in counts]
        step = end - start
        ref_seconds += len(ref) * step
        detectable += min(len(ref), len(hyp)) * step
        miss += max(0, len(ref) - len(hyp)) * step
        false_alarm += max(0, len(hyp) - len(ref)) * step
        for r in ref:
            for h in hyp:
                overlaps[r, h] += step
    confusion = max(0.0, detectable - max_correct(overlaps, *names))
    return dict(reference_speakers=len(names[0]), predicted_speakers=len(names[1]),
                reference_seconds=ref_seconds, miss_seconds=miss, false_alarm_seconds=false_alarm,
                confusion_seconds=confusion,
                der=(miss + false_alarm + confusion) / ref_seconds if ref_seconds else None)


def contribution(windows, cap):
    """One accepted registration. Each row is (effective seconds, unit embedding)."""
    duration = sum(t for t, _ in windows)
    if duration <= 0:
        raise ValueError("Empty contribution")
    scale = min(duration, cap) / duration
    return tuple(scale * sum(t * v[i] for t, v in windows) for i in range(len(windows[0][1])))


def normalize(vector):
    length = math.sqrt(sum(x * x for x in vector))
    return tuple(x / length for x in vector)


def remaining_windows(windows, changed):
    """A correction invalidates any intersecting half-open source window."""
    left, right = changed
    return {k: v for k, v in windows.items() if min(k[1], right) <= max(k[0], left)}


def self_test():
    ref = [(0, 2, "a"), (1, 3, "b")]
    perfect = [(0, 2, "x"), (1, 3, "y"), (1, 1.5, "x")]
    assert score(ref, perfect, 4)["der"] == 0
    one = score(ref, [(0, 3, "x"), (3, 4, "other")], 4)
    assert [one[k] for k in ("miss_seconds", "false_alarm_seconds", "confusion_seconds")] == [1, 1, 1]
    assert score(ref, [(0, 3, "?")], 3)["der"] == 1
    assert score([], [(0, 1, "x")], 1)["der"] is None
    assert score([(0, 2, "a"), (2, 4, "b")], [(0, 4, "x")], 4)["der"] == 0.5

    rng = random.Random(241212)
    overlap_checks = 0
    for _ in range(40):
        width = rng.randint(2, 5)
        refs, hyps = list(range(width)), list(range(width))
        overlaps = Counter({(r, h): rng.randrange(10) for r in refs for h in hyps})
        exhaustive = max(sum(overlaps[r, h] for h, r in enumerate(p)) for p in permutations(refs))
        assert max_correct(overlaps, refs, hyps) == exhaustive
        overlap_checks += 1

    trials = 1000
    for _ in range(trials):
        windows = [[(rng.randint(2, 19), normalize([rng.uniform(0.05, 1) for _ in range(6)]))
                    for _ in range(rng.randint(2, 6))] for _ in range(rng.randint(2, 6))]
        cap = 30
        parts = [contribution(group, cap) for group in windows]
        weighted_sum = tuple(map(sum, zip(*parts)))
        shuffled = parts[:]
        rng.shuffle(shuffled)
        assert math.dist(normalize(weighted_sum), normalize(tuple(map(sum, zip(*shuffled))))) < 1e-12
        revised = contribution(windows[0][1:], cap)
        incremental = [s - old + new for s, old, new in zip(weighted_sum, parts[0], revised)]
        rebuilt = tuple(map(sum, zip(revised, *parts[1:])))
        assert math.dist(normalize(incremental), normalize(rebuilt)) < 1e-12
    intervals = {(0, 32000): 1, (32000, 64000): 2, (64000, 96000): 3}
    assert list(remaining_windows(intervals, (32000, 32001)).values()) == [1, 3]
    assert list(remaining_windows(intervals, (31999, 32001)).values()) == [3]
    assert remaining_windows(intervals, (96000, 96100)) == intervals
    print(f"PASS: DER fixtures, {overlap_checks} exhaustive mappings, {trials} "
          "order/revocation trials and half-open boundaries (reference implementation).")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    command = parser.add_subparsers(dest="command", required=True)
    command.add_parser("self-test")
    evaluate = command.add_parser("score")
    evaluate.add_argument("reference", type=Path)
    evaluate.add_argument("prediction", type=Path)
    evaluate.add_argument("duration", type=float)
    args = parser.parse_args()
    if args.command == "self-test":
        self_test()
    else:
        print(json.dumps(score(read_turns(args.reference), read_turns(args.prediction), args.duration), indent=2))
