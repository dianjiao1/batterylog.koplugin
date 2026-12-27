# How Battery log works, and why

The [README](../README.md) is for using it. This is for changing it, or for checking its numbers.

## Why another battery plugin

It is meant to answer questions such as "what does brightness cost with Wi-Fi off?", which need the
battery level next to what the device was doing. Other tools do something else: KOReader's *Battery
statistics* keeps only awake and asleep totals,
[batterygraph](https://github.com/ura23/batterygraph.koplugin) plots the level,
[sleepwaketracker](https://github.com/right9code/sleepwaketracker.koplugin) logs the level at sleep and
wake, and [DoctorBattery](https://github.com/LoShady/DoctorBattery.koplugin) is a one-off health reading.

## What it records

Each sample holds:

- **Battery:** level, charging or not, and the fuel gauge's finer charge, current, voltage and
  temperature where the kernel has them.
- **State:** awake, asleep or outside KOReader; the screen in use (reader, home, library); book format;
  night mode; rotation.
- **Light and radios:** light on, brightness, warmth, Wi-Fi (off, on, connected), Bluetooth, SSH server.
- **Activity since the last sample:** page turns, input, standby and sleep time, processor busy time,
  Wi-Fi bytes; also load, free memory and the processor governor.

Every 15 minutes of use, and at each sleep and wake, it also notes which processes used the processor.
Book titles are recorded only if *Record book titles* is ticked.

## When it takes a sample

When something changes (sleep, wake, charger, light, Wi-Fi, book, screen), and on a touch or button
press if the last sample is over 2 minutes old. There is no repeating timer, so it never wakes the
device or keeps it from standing by. The one exception is a single reading 3 seconds after you wake it.

A sample is a dozen small file reads. Rows are written ten at a time, and when the device sleeps. It
never turns Wi-Fi or anything else on. What it costs has not been measured on a device yet.

## How the numbers are made

Drain is total drop over total time, in % an hour. Charging is left out.

- **Rounding.** The level usually moves in whole percents, so every number has a rounding error, larger the more
  separate stretches it is made of. *Advanced* shows it as ±. Elsewhere, a number that could be off by
  more than 0.3 % an hour and a quarter of itself, or covers under an hour, says "too early to tell".
  *Used per hour* in *Overview* shows from 10 minutes on, marked as rough.
- **What the light and Wi-Fi add** is compared like for like: bright and dim reading at the same Wi-Fi
  state, and the other way round, over the last 60 days. It takes about 2 hours of reading on each side.
  The bars on *Causes* are plain averages, so they can differ from it.
- **An unusual sleep** lost over 2.5 times what yours usually do, and at least 3% more. It takes 5 sleeps
  of 3 hours or more to know what is usual. Wi-Fi is named as the likely cause when its processes make up
  at least half of the extra processor time that night.
- **Time it doesn't know about.** Outside KOReader, or powered off, only the total drop is known: mode
  `closed`. With *Keep recording* off it is `off`, and after a crash or a flat battery `unknown`. Those two
  are left out of every average and blank in the charts.
- **Unannounced changes**, such as the device's own software switching Wi-Fi, are noticed at the next sample.
- **Bluetooth** is read from the Kindle's Bluetooth service or the kernel's radio switches. Neither way has
  been checked on a device.

## The pages

The UI is heavily inspired by [Kobalt](https://github.com/nicoverbruggen/kobalt) by Nico Verbruggen: serif
figures, spaced capitals, shaded bands, and black for what is selected. Black, gray and hatching carry the
meaning; a color screen only adds color on top. The fonts and icons are the plugin's own.

- Every part of *Overview* is always there, in the same place and size, with a dash for what isn't known yet.
  Parts that came and went were confusing. Only the line under the battery changes.
- The longest period is a year, so that no page gets slower as records add up. *Level* and *Days* go back to
  earlier ones, and *Charge cycles* and the export have everything.

[SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin)'s home screen needs three things from the
page, or closing Battery log leaves the bare library:

- a `name`: SimpleUI closes the home screen for sleep, and brings it back only after a page with a name or a
  title bar;
- `_sui_keep_homescreen`: otherwise it closes the home screen for a named page too;
- closing a moment after X is tapped: a second tap would open the main menu, whose button is right below, and
  SimpleUI doesn't bring the home screen back while a menu is open.

## The exported files

**Advanced → Save data for a computer** writes `intervals.csv` (a row per stretch of time, with its state and
drop: start with this), `samples.csv` and `processes.csv` to `koreader/batterylog/`. For example, drain by
brightness and Wi-Fi, in Python:

```python
import pandas as pd
d = pd.read_csv("intervals.csv")
d = d[(d["mode"] == "awake") & (d.charging == 0) & (d.secs > 0)]
d["light"] = pd.cut(d.fl_pct, [-1, 0, 10, 25, 50, 75, 100])
g = d.groupby(["light", "wifi"], observed=True)[["drop_pct", "secs"]].sum()
print(g.drop_pct / g.secs * 3600)   # % an hour
```

The records themselves are in `koreader/settings/batterylog.sqlite3`.

## Tests

`luajit tests/run.lua` runs the real plugin files on a computer, with stand-ins for KOReader's modules, on
made-up records: moved clocks, crashes, time zones, a database from an older version, four years of use. It
can't show how a page looks, and doesn't cover `main.lua` (events and menu) or `bl_draw.lua` (drawing).
