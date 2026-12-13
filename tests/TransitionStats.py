"""Summarize PanelCheck marker CSVs. Screen samples cannot measure decoder drops."""
import csv
import sys
from pathlib import Path
from statistics import median


def summarize(path):
    with path.open() as stream:
        rows = [(float(r["ms"]), *(int(r[k]) for k in ("x", "y", "width", "height", "frame")))
                for r in csv.DictReader(stream)]
    pairs = list(zip(rows, rows[1:]))
    moves = [b[0] for a, b in pairs if a[1:5] != b[1:5]]
    if len(moves) < 2:
        raise ValueError(f"{path} has no measurable motion")
    steps = [abs(b[3] - a[3]) for a, b in pairs]
    motion = [b - a for a, b in zip(moves, moves[1:])]
    ratios = [abs(r[3] / r[4] * 9 / 16 - 1) for r in rows if r[4]]
    # The probe starts after playback begins. Frame zero in the middle of a
    # clip means the sampled position missed the counter during a handoff.
    changes = []
    for r in rows:
        if r[5] > 0 and (not changes or changes[-1][5] != r[5]):
            changes.append(r)
    gaps = [(a[0], b[0], b[0] - a[0]) for a, b in zip(changes, changes[1:])]
    before = [ms for start, end, ms in gaps if start < moves[0] and end >= moves[0] - 150]
    during = [ms for start, end, ms in gaps if start >= moves[0] and end <= moves[-1]]
    after = [ms for start, end, ms in gaps if end > moves[-1] and start <= moves[-1] + 150]
    return (path.stem, len(rows), sum(r[3] == 0 for r in rows), sum(r[5] == 0 for r in rows),
            len(set(r[3] for r in rows)), len(moves), max(steps), round(100 * max(ratios), 2),
            round(median(motion), 1), *(round(max(g), 1) if g else "" for g in (before, during, after)))


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: python3 tests/TransitionStats.py motion.csv [more.csv ...]")
    output = csv.writer(sys.stdout, lineterminator="\n")
    output.writerow(("test", "samples", "absent", "zeroCounter", "uniqueWidths", "changes",
                     "maxWidthDelta", "aspectErrorPercent", "medianMotionMS",
                     "maxCounterGapBeforeMS", "maxCounterGapDuringMS", "maxCounterGapAfterMS"))
    for name in sys.argv[1:]:
        output.writerow(summarize(Path(name)))
