"""Read live-windows.sh output. Compare page turns within cycles of eight."""
import random
import sys
from collections import defaultdict
from statistics import mean, median

turns, rest = [], []
for line in sys.stdin:
    f = line.rstrip("\n").split("\t")
    (turns if f[0] == "turn" else rest).append(f)
cycles = defaultdict(lambda: defaultdict(list))
for f in turns:
    cycles[int(f[1]) // 8][f[2]].append(float(f[3]) / 1000)
for mode in ("off", "full"):
    v = [x for c in cycles.values() for x in c[mode]]
    print("%-4s %d turns, CPU ms median %.2f mean %.2f" % (mode, len(v), median(v), mean(v)))
random.seed(1)
base = mean(x for c in cycles.values() for x in c["off"])
d = [mean(c["full"]) - mean(c["off"]) for c in cycles.values()]
for name, middle in ("mean", mean), ("median", median):
    boot = sorted(middle(random.choices(d, k=len(d))) for _ in range(5000))
    print("extra ms, %s of cycles %.3f (95%% %.3f to %.3f) = %.2f%% (%.2f to %.2f)" % (
        name, middle(d), boot[125], boot[4875], *(100 * x / base for x in (middle(d), boot[125], boot[4875]))))
full = [f for f in turns if f[2] == "full"]
print("queue median %d max %d" % (median(int(f[4]) for f in turns), max(int(f[4]) for f in turns)))
print("per full turn: events %.1f callbacks %.1f plugin CPU ms median %.2f" % (
    mean(int(f[5]) for f in full), mean(int(f[6]) for f in full), median(float(f[7]) for f in full) / 1000))
for f in rest:
    print(*f)
