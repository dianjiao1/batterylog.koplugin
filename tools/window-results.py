"""Read bench-windows.sh stdout. Compare paired runs with identical work."""
import sys
from collections import defaultdict
from statistics import median

runs = defaultdict(dict)
for line in sys.stdin:
    if not line.startswith("bench\t"):
        continue
    _, seed, load, mode, us, raw = line.rstrip("\n").split("\t")
    group = runs[int(seed), int(load)]
    assert mode not in group
    group[mode] = float(us)
    if mode == "full":
        cpu = [float(v) for v in raw.split(",")]
        assert len(cpu) == 8 and sum(cpu) > 0
        group["first"] = cpu[-1] == max(cpu)
        group["share"] = cpu[-1] * 100 / sum(cpu)
        group["busy"] = cpu[-1] / 1000 / 8 / 100

seeds = sorted(set(s for s, _ in runs))
loads = [0, 1, 5, 20, -1]
assert seeds and len(runs) == len(loads) * len(seeds)
extra = [g["full"] - g["off"] for g in runs.values()]
print("added us/burst median %.2f range %.2f to %.2f" % (median(extra), min(extra), max(extra)))
print("load | off, full (median us/burst) | busy plugin: us/burst, share %, times first, share range")
for load in loads:
    data = [runs[s, load] for s in seeds]
    shares = [g["share"] for g in data]
    print(load, "| %.2f %.2f | %.2f %.2f %d %.2f-%.2f" % (
        median(g["off"] for g in data), median(g["full"] for g in data), median(g["busy"] for g in data),
        median(shares), sum(g["first"] for g in data), min(shares), max(shares)))
