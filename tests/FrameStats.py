"""Correlate a SCROLL_CHECK output log with the same run's mpv dump-stats file."""
from bisect import bisect_left, bisect_right
import re
import sys
from pathlib import Path
from statistics import mean


def spans(renders, missed, start, end):
    frames = renders[max(0, bisect_right(renders, start)-1):bisect_right(renders, end)+1]
    burst = recovery = gap = 0
    for a, b in zip(frames, frames[1:]):
        gap = max(gap, b - a)
        first = bisect_left(missed, a)
        count = bisect_left(missed, b) - first
        if count:
            burst = max(burst, count)
            recovery = max(recovery, b - missed[first])
    return burst, gap, recovery


def summarize(path, events):
    log = path.read_text()
    intervals = [(int(a), int(b)) for a, b in re.findall(r"mpv window (\d+) (\d+)", log)]
    drops = [int(n) for n in re.findall(r" drops (\d+) (?:decoderDrops|callbackGapMS)", log)]
    if not intervals or len(intervals) != len(drops):
        raise ValueError(f"{path} has no matching mpv sample windows")
    renders, lost = [], []
    with events.open() as source:
        for row in source:
            if row.endswith(" glcb-render\n"):
                renders.append(int(row.split()[0]))
            elif row.endswith(" drop-vo\n"):
                lost.append(int(row.split()[0]))
    if not renders:
        raise ValueError("no rendered frames")
    renders.sort()
    lost.sort()
    print("pass   renders   voDrops   maxRun   longestRenderGapMS   firstDropToRenderMS")
    totals = []
    for number, (start, end) in enumerate(intervals, start=1):
        frames = [t for t in renders if start < t <= end]
        missed = [t for t in lost if start < t <= end]
        if not frames:
            raise ValueError("sample times outside the mpv log")
        # Include the frame on each side of a sampling boundary. A stall can
        # straddle the start or end of a wheel pass.
        burst, gap, recovery = spans(renders, missed, start, end)
        totals.append((len(missed), burst, gap, recovery))
        print(f"{number:4} {len(frames):9} {len(missed):9} {burst:8} {gap/1e3:20.2f} {recovery/1e3:21.2f}")
    print("sampled drops", sum(drops), "event drops", sum(t[0] for t in totals),
          "longest run", max(t[1] for t in totals),
          "max gap ms", round(max(t[2] for t in totals) / 1e3, 2),
          "first drop to render ms", round(max(t[3] for t in totals) / 1e3, 2))
    start, end = intervals[0][0], intervals[-1][1]
    all_drops = [t for t in lost if start < t <= end]
    burst, gap, recovery = spans(renders, lost, start, end)
    print("including turnarounds: drops", len(all_drops), "maximum adjacent run", burst,
          "render gap ms", round(gap / 1e3, 2), "first drop to next render ms", round(recovery / 1e3, 2))
    energy = [float(v) for v in re.findall(r"process joules ([\d.]+)", log)]
    duration = [float(v) for v in re.findall(r"(?:play|3x) wall ([\d.]+)", log)]
    if len(energy) == len(duration) and sum(duration):
        print("mean process energy per second J/s", round(sum(energy) / sum(duration), 3))
    rates = [float(v) for v in re.findall(r"motion ([\d.]+) Hz", log)]
    if rates:
        p95 = [float(v) for v in re.findall(r"pass [^\n]+? p95 ([\d.]+)", log)]
        slow = [int(v) for v in re.findall(r" >25 (\d+)", log)]
        print("motion Hz", round(mean(rates), 2), "mean p95 ms", round(mean(p95), 2), "over 25 ms", sum(slow))
        modes = re.findall(r"^row mode (\w+) native", log, re.M)
        if modes:
            if not all(len(modes) == len(numbers) for numbers in (totals, rates, p95, slow)):
                raise ValueError("layout comparison is incomplete")
            for name in dict.fromkeys(modes):
                indices = [i for i, mode in enumerate(modes) if mode == name]
                print(name, "passes", len(indices),
                      "motion Hz", round(mean(rates[i] for i in indices), 2),
                      "p95 ms", round(mean(p95[i] for i in indices), 2),
                      "over 25 ms", sum(slow[i] for i in indices),
                      "drops", sum(totals[i][0] for i in indices))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: python3 tests/FrameStats.py run.log mpv-stats.log")
    summarize(Path(sys.argv[1]), Path(sys.argv[2]))
