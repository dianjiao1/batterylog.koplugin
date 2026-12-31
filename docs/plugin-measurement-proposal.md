# Plugin CPU measurement

Released in 0.8.0 after short runs on a Kobo Libra Colour and a Kindle Paperwhite. Measuring is a switch, off by default, that can stay
on for days or months. It keeps small daily totals in the database. An earlier draft measured randomly chosen
two-minute windows. Kobo tests showed no need for that, see below.

## Decisions

- **Off by default.** Off installs no hooks. While on, the setting survives restarts.
- **Time everything while on.** No sampling. This is simpler, counts rare bursts correctly, and also covers opening
  and closing books, the library, sleep and wake. Whoever turns it on accepts the extra CPU.
- **Store one total per plugin and day,** not one per battery sample.

## What the pages show

- **Layout:** totals first: combined CPU, battery and time measured. Below, the five busiest plugins or patches, each
  with a bar and one figure. The others share a row that opens the rest. Tapping a plugin opens its own page with a chart.
- **No color.** Bars use the black `charted` style. There is only one kind of bar, so color would say nothing, and
  black avoids the color refresh.
- **A switch:** "Measure plugins and patches", at the bottom once there is something to show, as it is rarely touched.
- **A period:** week, month or year. The list has each plugin's CPU time. Its own page
  adds its share, event and callback counts and a chart by day, by five days, or by month for a year.
- **Two views:** *While reading* gives CPU per measured hour of reading. *Everything else* gives totals only, since
  work such as opening a book depends on how often you do it, not on time.
- **Coverage:** "Measured 5 h of 7 h read". Days without measurement are gaps, not zeros.
- **Little data:** below 10 measured minutes, keep the layout and say that the order may change.
- **Battery:** one rough estimate for all plugins together, and one on each plugin's page. See below.
- **Limits:** patches share the ranking but only scheduled callbacks count. Core code and background processes have no rows.

Show units that keep short durations readable, including values below 1 ms.

## Measuring for months

1. Start on the tick after Battery log loads, if the setting is on. Wrap plugin callbacks already in the task queue
   then, or slow timers queued earlier are missed. Add no timer.
2. Keep one row of running totals per plugin in memory. At each battery sample, move them to that day's totals and
   set them back to zero in place. Wrapped callbacks hold on to their row, so replacing it would lose later calls.
3. Attribute the totals to the context in which the time since the last sample was spent: reading or other. Work in
   sleep and wake handlers counts as other. Add the same span to the measured time if the device was awake.
4. Switching it on or off starts or ends a span, so only measured time counts.
5. Use `os.clock`. KOReader runs in one thread, so it equals the thread's CPU time. It needs no FFI, and costs less
   where LuaJIT interprets the code. On 32-bit devices it wraps after 36 minutes of CPU. The one call that spans
   the wrap goes untimed.
6. A fault must never reach the reader. Give up after a few in a row, as recording does.
7. Memory must not grow. Totals are bounded by the number of plugins and patches, and the caches for callbacks are weak.

A span that crosses midnight counts for the day it ends. It is usually about two minutes.

## Storage

One new table. Existing tables and the `intervals` view don't change.

| Column | Meaning |
| --- | --- |
| `day` | Local date as a number, such as 20270131 |
| `context` | `reading` or `other` |
| `plugin` | Plugin directory name, `patches/filename.lua`, or empty for the row that holds the measured time |
| `secs` | Measured time, only in that row |
| `events`, `callbacks`, `cpu_us` | Totals |

The key is day, context and plugin. A write adds to the row if it exists. The row with the measured time shows that
a day was measured even if no plugin did anything. Store no function names, absolute paths, book data or single calls.

**Size.** On synthetic data, a year took 0.5 MB with 12 active plugins and 1.5 MB with 40. One row per plugin and
battery sample would take about 7 MB with 12 plugins and an hour of reading a day. It would let you compare plugin
CPU with light or Wi-Fi, which no page needs.

- **Writing:** use the transaction that writes the battery samples, so there are no extra writes. If it fails, keep
  the totals in memory for the next one. A crash loses what a lost battery sample would lose.
- **Deleting:** the Records page already selects whole local days, so the same range applies. *Delete all recorded
  data* clears this table too.
- **Compressing:** leave the totals alone. They are small, and stay visible when battery records are compressed.
  Copy them into the temporary combined history.
- **Exporting:** add `plugins.csv`.
- **Upgrading:** raising `VERSION` alone breaks existing databases. The current step runs for every older version
  and fails on version 4 with "table archive already exists". Give each version its own step. Going from 4 to 5 must
  only create the new table. Test upgrades from versions 0 to 4.

## Estimating battery use

Multiply a plugin's CPU time by the battery used per second of CPU. An hour's test on the Kobo with a known load
gave 0.0012% per CPU second (95% interval 0.0006 to 0.0017). The page uses the upper end. In that hour all other
plugins together used about 2.5 CPU seconds, or 0.003% of the battery, while the device used about 1.8%.

- An earlier fit to 154 awake intervals in normal use gave 0.0075% (0.004 to 0.012). CPU work comes with screen
  updates and Wi-Fi there, so it probably counted part of their cost as CPU.
- It leaves out what a plugin causes elsewhere: Wi-Fi, extra screen updates, storage, and keeping the device awake.
  Those can cost far more than its CPU time, so the page must say "from processor time only".
- Show only limits, such as "under 0.01% an hour", never exact values.
- Each device needs its own factor, from the same test (`tools/cpuload.koplugin`). Without one, show no estimate.
- **Later:** work the factor out on each device from its own history. The log already has battery drops, light and
  Wi-Fi. It would also need KOReader's total CPU time per interval, which only the process snapshots hold now. With
  enough varied days, the extra drain per extra CPU second gives each plugin's added battery use, and a range that
  narrows over time. Until the range is narrow enough, keep showing a limit.
- For a plugin's full cost, compare days with it on and off. At 2% an hour, small differences would take weeks to see.

## Before release

| Check | Limit |
| --- | --- |
| Average added CPU on real page turns, with at least 200 turns timed | At most 5% |
| Fake plugin's counts | Exact, also across restart, sleep and switching on and off |
| Fake plugin's CPU, with its own scheduling included in its record | Within 5% |
| Memory after a simulated month of calls | No growth after collection |
| Extra wakeups, with the HTTP inspector off | None |
| A real week with it on | No faults, and totals match the sum of the days |

The 5% is a first suggestion. The longer test below meets it.

## Still to do

1. On the Kobo, repeat the live test with the finished code, and test sleep and resume.
2. Leave it on for a week.

## Test results so far

Kobo Libra Colour, KOReader v2026.07.1.

**Live page turns.** `tools/live-windows.sh` turned one page of a book forward and back by itself, with 40 plugins
loaded. It timed the UI thread from the start of the turn to the next wait for input. The CPU shifts between 600 and
2000 MHz, so each turn followed a short warm-up.

| | Off | Timing |
| --- | ---: | ---: |
| Turns | 300 | 300 |
| Average CPU | 60.4 ms | 60.8 ms |

Timing added 0.5 ms or 0.8% on average (95% interval -1.9% to 3.4%). A turn made 12 plugin events and 1 callback. At
the cost per call in the benchmark, that adds up to less than 0.1 ms. An earlier, shorter test without the warm-up
gave 4%, with an interval from 0% to 8%. It used the older timing code.

Measured plugin CPU was a median of 0.5 ms per turn, about 1%. This is one book and pages just visited, without
sync, opening, closing or sleep. A long record matters mainly for those and for spotting a plugin that changes.

**Fake plugin.** It kept its own record of fixed work, a slow timer, rare bursts and cancelled callbacks. The
profiler counted every event and callback in both runs, 72 and 88. No cancelled callback ran. It measured 3% more CPU
than the record in the first run and 13% more in the second, where the work was smaller. Both come to about 0.15 ms
per call. The record left out the plugin's own scheduling. With that included, the two agreed within 0.3% in the
emulator, for 22 events and 28 callbacks. The Kobo run hasn't been repeated with it.

**Battery factor.** `tools/cpuload.koplugin` turned a page every minute for an hour, with ten minutes of added work
and ten of rest in turn, light at 12% and Wi-Fi off. Each block of work was 66.7 CPU seconds, with the processor at
2000 MHz.

| | Work | Rest |
| --- | ---: | ---: |
| Charge used per block | 7, 6, 6 mAh | 5, 5, 5 mAh |
| Battery per hour, from the fit | 2.0% | 1.6% |

A fit of charge to time and CPU gave 0.0217 mAh per CPU second, of a full charge of 1888 mAh. Allowing for a drain
that changes over the hour made no difference. It is one hour on one device, and the gauge moves in steps of 1 mAh.
Battery log recorded 201.2 CPU seconds for the plugin, whose own count was 200.0 without its logging.

**Idle.** With the HTTP inspector stopped, the input loop woke once in each ten seconds with timing on, and 8 and 2
times with it off. Timing added no wakeups. The queue held 5 to 8 tasks throughout.

**Benchmark.** In a separate process, timing added 70 µs to a simulated page turn of 15 plugin events and 2 plugin
callbacks (`tools/bench-windows.sh`, 4 seeds). Before the timing code was simplified it was 119 µs. Picking up 30
queued callbacks took 0.24 ms, and 0.73 ms at the 95th percentile. The script now compares only off and on.

**Why not sampling.** Timing one window in four cut the added CPU from 70 to 22 µs. But a plugin that worked in rare
bursts had its weekly share off by a median of 6 points in simulation, at an hour of reading a day. That is a poor
trade once measuring is a choice.

Sleep and resume haven't been tested.

**Battery Log itself.** Inside KOReader on the Kobo, a sample took 3.4 ms of CPU, a process snapshot 12.6 ms and
writing four samples 5.8 ms.

## Standby is separate

- **The obvious measurement is wrong.** KOReader's autosuspend plugin enters standby inside its `AllowStandby`
  handler, which runs before Battery log's. Battery log would see the block end only after the device wakes, and
  count standby as blocked time. A correct version must subtract the change in `Device.total_standby_time` or
  observe the transition itself.
- **Naming the plugin would mislead.** Autosuspend blocks standby after each input until its timeout, and goes on
  while Wi-Fi is on or, on some devices, while charging. It would be blamed for all of that. Requests made through
  KOReader's Trapper show Trapper as the caller, not the plugin that used it.
- **It may have nothing to show.** Autostandby is off by default in KOReader.
