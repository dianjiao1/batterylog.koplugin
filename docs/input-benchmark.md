# Input monitoring benchmark

KOReader sends InputEvent before handling the input. Battery Log counts each
batch, then queues one check per widget for the next tick. That check catches
screen changes even when the sampling interval has not expired. Reusing the
callback and the protected poll function removes allocations without skipping
the check. Reading settings without an eager default keeps interval changes
visible while avoiding a new empty table at every check.

## Repeat the comparison

With the original plugin installed, run this from the feature worktree.

```sh
KO_REPO="$(cd ../../../.. && pwd)" tools/bench-input.sh kobo
```

The script streams the candidate main.lua to a separate KOReader LuaJIT process.
Both handlers use the installed recorder, scheduler methods and clock. A private
queue and synthetic reader screen isolate ordinary inputs between samples. No
battery readings, process scans, writes or actual page rendering are timed.

Each of 11 rounds alternates which version runs first. Each version warms up
for 500 ticks, then runs 5,000 ticks with garbage collection enabled. A separate
500-tick run with collection paused measures temporary allocations. CPU times
use the Linux thread clock. The reported percentage is the median of paired
savings. Times for four input batches cover the whole tick, including all four
calls and the single deferred check.

## Live check

`tools/bench-input.sh --bundle-live` prints a temporary Lua harness for KOReader's
HTTP inspector. Load it once from the Kobo's RAM-backed temporary directory.
On each reader input it runs 32 checks per version in private queues, alternating
order. It uses KOReader's running scheduler methods, settings and window stack.
The installed recorder continues to operate normally. Keep a book open and use
the physical page buttons. Results are at `globals/BLInputTrial`. Call
`globals/BLInputClear/` to remove the report and detach early if necessary.
The hook unregisters after 20 batches or on the first input after 110 seconds.
This measures the check itself, not page-turn latency or energy use.

## Results on Kobo Libra Colour

Compared to `9a42034` on KOReader v2026.07.1, the isolated run gave these
medians for the ordinary path between battery samples.

| Input batches per tick | Installed | Candidate | Median paired CPU saving |
|---|---:|---:|---:|
| 1 | 8.05 µs | 4.74 µs | 41% |
| 4 | 8.89 µs | 4.40 µs | 51% |

Allocations fell from 296 to 208 bytes per tick in both cases. This is temporary
allocation, not a reduction in retained memory. The size of the CPU saving
varies with workload and clock speed.

In the live check, the candidate was faster on 16 of 20 inputs. The median of
the 20 percentage savings was 31%. The two independently calculated medians
were 23.12 and 20.60 µs per check. This comparison includes queueing and
dispatch in private queues. It cannot predict a battery percentage saving.
