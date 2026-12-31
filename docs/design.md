# How Battery log works, and why

The [README](../README.md) tells you how to use the plugin. Read this if you want to change it or check its
numbers.

## Why another battery plugin

I wanted to know what brightness costs when Wi-Fi is off. To answer that, you need the battery level and what the
device was doing at the time. I found no plugin that records both:

- KOReader's own *Battery statistics* keeps only totals for awake and asleep.
- [batterygraph](https://github.com/ura23/batterygraph.koplugin) plots the level.
- [sleepwaketracker](https://github.com/right9code/sleepwaketracker.koplugin) logs the level at sleep and wake.
- [DoctorBattery](https://github.com/LoShady/DoctorBattery.koplugin) checks the battery's health once.

## What it records

The plugin takes samples. Each one holds:

- **Battery:** the level and whether it is charging. Where the kernel offers them, also the fuel gauge's finer
  charge, current, voltage and temperature.
- **State:** awake, asleep or outside KOReader; the screen in use (reader, home, library); book format; night
  mode; rotation.
- **Light and radios:** light on or off, brightness, warmth, Wi-Fi (off, on, connected), Bluetooth, SSH server.
- **Activity since the last sample:** page turns, input, standby and sleep time, processor time, Wi-Fi bytes.
- **System:** load, free memory, processor governor.

Every 15 minutes of use, and at each sleep and wake, it also notes which processes used the processor. It records
book titles only if you turn on *Record book titles*.

## When it takes a sample

It takes one when something changes: sleep, wake, charger, light, Wi-Fi, book or screen. It also takes one on a
touch or button press, if the last is over 2 minutes old.

It has no repeating timer, so it never wakes the device or keeps it from standing by. It has two timers that
run once: 3 seconds after you wake the device, because the light and Wi-Fi take a moment to come back, and 4 seconds
after unplugging if the device still says it is charging.

A sample reads about a dozen small files. The plugin writes its rows ten at a time. It also writes them when the
device goes to sleep, you plug it in or unplug it, a book closes, and KOReader saves its settings or exits. It
never turns on Wi-Fi or anything else. Its own cost is estimated, not measured: on a Kobo Libra Colour a sample took 3.4 ms
of CPU, a process snapshot 12.6 ms and writing four samples 5.8 ms. At one of each sample and snapshot every two
minutes that is about 0.5 CPU seconds an hour, or about 0.001% of the battery at the upper factor in
[the measurement doc](plugin-measurement-proposal.md#estimating-battery-use). The README says under 0.01% to allow for
what CPU time leaves out.

## How it calculates the numbers

Drain is the total drop divided by the total time, in % an hour. Charging doesn't count.

**Rounding.** Most devices report whole percents, so every number carries a rounding error. The more separate
stretches a number is built from, the larger the error. *Advanced* shows it as ±. Elsewhere, the plugin says it is
too early to tell when a number covers less than an hour, or when its error exceeds both 0.3 % an hour and a quarter
of the number itself. *Used per hour* in *Overview* is the exception: it appears after 10 minutes, marked as rough.

Where the fuel gauge was used, a stretch counts for much less. The gauge's own steps are 0.05 to 0.07% on the
Paperwhite and the Libra Colour. It is taken to read in steps of 0.2% to cover its lag, and of 0.4% over a sleep: on
the Libra Colour two of 18 sleeps ended with 0.2 and 0.3% more charge than they began with.

**Comparing.** A finer reading doesn't make two weeks more alike. With a gauge, *Compare periods* and the tips in
*Causes* therefore go by how much separate sessions differ. Pieces less than 30 minutes apart are one session, because
they share a book, a light and a room. This needs five sessions, none of which outweighs the rest. With fewer, and
without a gauge, the margin is the one for whole percents. In simulated records without any real difference, counting
every stretch by itself claimed one in up to 41% of cases.

**Two readings of one battery.** The fuel gauge and the whole percentage can fall at different times. Counting
both would count the same drop twice. From one charge to the next, the plugin uses one reading throughout,
even if you choose a shorter period.

It uses the finer gauge reading if every sample gives a positive charge and the same positive full capacity. The
total drop must agree with the fall in percentage to within 2 percentage points or 10% of that fall, whichever is
larger, and a gauge that hasn't moved while the percentage has is taken to be stuck. Otherwise it uses the whole
percentage. If the two drift apart or catch up, the choice can change for the whole stretch.

**Units.** Most kernels give charge in µAh, current in µA and voltage in µV. The Kindle Oasis gives mAh, mA and mV,
but its design capacity in µAh. The records and exports keep what the device said, and drain only uses ratios.
*Battery health* tells the units apart by the size of each reading: a capacity or voltage below 100,000 can't be in
the smaller unit.

**The chip's own figures.** Capacity and cycles in *Battery health* come from the battery chip, which can lose both
when it loses power and then start again from the design capacity. A Kindle Oasis a few years old reported 100% and 5
cycles. The page therefore calls them the chip's, and adds a warning from 95% with fewer than 20 cycles. It says "may",
because a new battery looks the same.

**Delayed Kobo gauge.** MediaTek Kobos can report the old charge at wake. When the next sample is a screen,
light, Wi-Fi or input update within five seconds, the intervals view uses its charge and percentage on both
sides of the wake boundary. This counts the short wake-up cost with sleep. It preserves the total drop, times
and activity counters. It requires three consecutive readings off charge, with the same positive capacity,
positive charge readings and no rise in the whole percentage. The finer charge can move in either direction.
Only a trusted gauge qualifies. KOReader must report at least a minute in suspend. Through wake, the
percentage must stay the same and charge must change by at most 1 mAh. After wake, the charge must change
by at least 2 mAh. A single 1 mAh step also occurs during normal use, so we leave it where it was recorded.
The same view applies to older records and to a copy opened with compressed records. Stored samples stay intact.

If a light or Wi-Fi event arrives in the first half second, the recorder can take the battery reading from
a later merged event, including the existing three-second check. No extra timer runs.

**Delayed Kobo charging state.** On the Libra Colour, both recorded unplug events still read as charging, and the
right state came within 4 seconds. Asleep, nothing else would correct it until the device wakes, and the night would
count as charging. If the state is still charging when the unplug event arrives, one more sample follows after 4
seconds, while the device is awake anyway.

**Plugging in.** The same gauge can jump the moment the cable goes in. If the sample at that moment shows a different
full capacity or more charge, the interval that it ends uses the whole percentage. The discharge before it keeps the gauge.

**Standby.** Live measurements shows the current KOReader capability and autostandby setting. A missing or
unsupported counter leaves standby time blank in new records. Older zeros cannot tell us whether standby
was enabled. Standby between inputs is separate from sleep.

**What light and Wi-Fi add.** The plugin compares like with like over the last 60 days: bright and dim reading with
Wi-Fi in the same state, then Wi-Fi on and off at the same light. It needs about 2 hours of reading on each side.
This is the sentence at the top of *Causes*. The bars below it are plain averages, so the two can differ.

**Unusual sleeps.** A sleep is unusual if it cost more than 2.5 times what yours usually do, and at least 3% more.
The plugin needs 5 sleeps of 3 hours or longer to know what is usual. It blames Wi-Fi when Wi-Fi's processes
used at least 3 times their usual processor time, at least 5 seconds an hour more, and at least half of that night's
extra.

**Did it suspend?** KOReader measures how long the processor was really stopped. On the Paperwhite, Oasis and Libra
Colour that was 92 to 100% of every sleep of half an hour or more off the charger. A sleep that falls short by at
least 15 minutes and a fifth of its length is marked. That is named as the likely cause of an unusual sleep if Wi-Fi
wasn't, and if the share is at least twice this device's median over five or more sleeps. Until a device has
reported any suspend it gets no such figure: there, 0 means that KOReader can't measure it.

**A day.** *Used a day* and *In use a day* cover full days only. Today and the day recording began would pull them
down.

**Time it can't see.** The database marks three kinds:

| Mode | When | In averages and charts |
|---|---|---|
| `closed` | Outside KOReader, or powered off | Only the total drop is known |
| `off` | *Keep recording* was off | Left out |
| `unknown` | After a crash, a flat battery or USB storage mode | Left out |

**A wrong clock.** A flat battery can set the clock to 1970. Sleep and use are timed by uptime, which doesn't
change with the clock, and a charge cycle's length is the sum of those times. A stretch of more than a year (14 days
for use) is taken for a clock error and left out.

**Light and Wi-Fi asleep.** During sleep the plugin records the light as off, and on a Kobo Wi-Fi too. KOReader
switches them off just after the sample is taken.

**Android and PocketBook.** There, KOReader tells plugins that the device sleeps whenever another app comes to the
front. The plugin can't tell the two apart, so both count as asleep.

**Silent changes.** If the device's own software switches Wi-Fi without telling KOReader, the plugin notices at the
next sample.

**Bluetooth.** The plugin asks the Kindle's Bluetooth service or reads the kernel's radio switches. Neither has been
checked on a device.

## Plugins and patches

Off by default. While it's on, `batterylog/activity.lua` counts the events and callbacks of each plugin, and the
scheduled callbacks of each patch, and adds up their CPU time. It adds no timer, and stopping puts back KOReader's handlers and queued actions. It starts on the
tick after the plugin loads, because KOReader lists the plugin's own handlers only then.

KOReader wraps plugin event handlers in a shared sandbox. Time calls through that sandbox, including direct input
events. For scheduled functions, also those queued before the start, use the defining .koplugin directory to
identify the plugin. For functions defined directly in the patches directory, store only `patches/filename.lua`
in the same plugin column. The slash keeps these keys distinct from plugin directory names. Weak caches let completed
callbacks go. Cancellation checks both the wrapped function and the original.

Read `os.clock` before and after each call. KOReader runs in one thread, so this is that thread's CPU time. On
32-bit devices it wraps after 36 minutes of CPU, and the one call that spans the wrap goes untimed. Subtract nested
measured calls so they count once. Work in core functions called synchronously is included. Background processes
and KOReader itself are not timed separately. Patch startup and method overrides have no hooks of their own.

At each battery sample, the recorder moves the totals to the day's row in memory and sets them to zero in place,
because wrapped callbacks hold on to their row. The time since the last sample counts as reading or as everything
else, going by what was on screen then. Work on going to sleep and waking counts as everything else, and the time
asleep doesn't count as measured. A span over midnight belongs to the day it ends.

The page shows a rate only for reading. Other work depends on how often you do something, not on time, so it gets a
total. The battery estimate is an upper limit from a factor per device model (`PER_CPU_SECOND` in
`batterylog/analysis.lua`), and models without a factor get none. [The proposal](plugin-measurement-proposal.md) has
the measurements behind this.

## The database

`koreader/settings/batterylog.sqlite3` holds the samples and the processes. The `intervals` view pairs up the samples,
and `cycles` saves each cycle once the next begins. Version 3 rebuilds the stretches from the original samples
and clears the saved cycles. The next visit to *Charge cycles* works them out again.

Each row in `stretches` covers consecutive intervals without charging. The plugin updates it when it writes
samples, in the same transaction. It keeps the first and last interval IDs and remembers any bad gauge reading.
To find the source for an interval, the view looks up the nearest stretch start at or before it and checks the end.
The `used_gauge` column identifies the source of each measured drop. Coverage counts overlapping wall-clock
seconds once and includes charging. The two drain source totals exclude charging.

**The file says which version its tables have** (`PRAGMA user_version`, now 6). To change a table, raise `VERSION`
in `batterylog/store.lua` and bring older files up to date in `Store:prepare`. The view needs no version: the plugin
replaces it whenever its text has changed.

### History and retention

Version 4 added the `archive` table. No version so far has changed the recorded rows, so files older than that all
take the same step: keep the samples and process readings, and rebuild the cycles and stretches from them. Version 5
added `plugin_days`: a row per day, context and plugin, and one with an empty name that holds the time measured.
The totals are written in the same transaction as the samples. They are small, so they are deleted by date but
never compressed or counted as records. Version 6 rebuilds the stretches, which now end before a gauge reading that
plugging in upset.

`batterylog/history.lua` handles date selection, compression, deletion and opening the combined history. The normal
dashboard and export only read active data. No timer or recording event starts maintenance. A manual selection
runs from local midnight on the first day up to midnight after the last day. Samples use their timestamp and
process readings use their end time. Timestamps determine membership even when the clock moved backwards.

Each archive block holds up to 128 rows in `Store.columns` order, including sample IDs. Format 1 uses a
version prefix, null markers, decimal numbers and byte-counted strings. Preserve that field order when adding
columns or introduce another codec version. The writer verifies zlib decompression before removing live rows.
Deletion also filters intersecting blocks. Each block keeps its number of rows and its first and last time in an
index of their own, so the Records page counts compressed records without reading the blocks, and deletion unpacks
only those that lie partly outside the range. Each operation commits together with any necessary cache invalidation.
SQLite reuses the freed pages, so the file never shrinks. The log is too small for a `VACUUM` to be worth offering.

The original IDs leave gaps in the active log. The intervals view requires consecutive IDs, and the cycle
query splits at gaps. Rebuilding stretches uses windows of 512 intervals. On an explicit request, the plugin
copies active rows and expands archive blocks into a separate temporary SQLite database, then rebuilds the
derived data there. The snapshot has its own cycle cache. Closing the dashboard closes the snapshot. It needs
temporary space proportional to the full history. The recorder keeps writing to the original database.

**A damaged file is set aside.** SQLite can't write to it again, so recording would stop for good. The plugin
renames it to `batterylog.sqlite3.damaged`, starts a new one, and tells you when you next open Battery log.
*Delete all recorded data* deletes both.

**An error after a tap is caught** (`guard` in `batterylog/page.lua`). KOReader doesn't catch those itself and would stop.
You see a message, and the page stays as it was.

## The pages

The UI is heavily inspired by [Kobalt](https://github.com/nicoverbruggen/kobalt) by Nico Verbruggen: serif figures,
monospaced capitals, shaded bands, and black for whatever is selected. Black, gray and hatching carry the meaning, so
nothing is lost without color. Dots mark time outside KOReader. The plugin brings its own fonts and icons.

**Text size.** The default adds a light stroke to the bundled fonts and uses larger captions without extra
letter spacing. Large text increases labels, titles and row spacing. It uses IBM Plex Sans Medium and
Mono Medium without added weight. Both sizes use the same light stroke for Instrument Serif.
The largest figures keep their size. Both modes share the same pages. A page under Settings lays itself out
again when it next appears if the size changed. The Tools menu also offers Large text before opening the log.

**Overview never changes shape.** Every part keeps its place and size, and shows a dash until it has a value. In an
earlier version parts came and went, which was confusing. Now only the line under the battery changes.

***Used per hour* covers the period you choose, *Reading left* doesn't.** The estimate always uses the last 14 days,
or 60 if those say too little, so looking at another period never changes it. *Causes* keeps a period of its own.

**A warning goes away once you have opened it.** Overview keeps the end time of the last unusual sleep you opened,
and warns only about newer ones. *Asleep* still marks them all.

**Looks tell you what a tap does,** so no page has to say "tap here":

| You see | A tap |
|---|---|
| A chevron `›` | Opens a page |
| Joined boxes, one of them black | Changes what this page shows |
| A box or band with an arrow down | Opens a list of choices |
| A single box | Does what it says, at once |
| A line with a ring on the *Level* chart | Moves the line to where you tapped |

The lists are KOReader's own dialog in the look of the pages, so scrolling and page-turn keys come with it. The
black row and the square corners have no option and reach inside the dialog. If a KOReader update breaks that, the
list still opens, with a tick for the current choice.

The line starts at the latest reading, so you see it before you tap. You can't drag it: e-ink is too slow to follow
a finger, and a tap does the same.

**The *Reading* figure opens *Causes* on *While reading*,** even if you last looked at *Everything* there.
Otherwise the bars wouldn't match the figure you tapped.

**Times of charges are never guessed.** *Level* gives the time you plugged in or unplugged only if the plugin got
the event. If KOReader was closed, or the device slept through it, the chart shows the rise without a time. Labels
that would overlap each other or the line are left out, the oldest first. *Year* has none.

**No period is longer than a year,** so no page slows down as records pile up. You can still page back to the
beginning in *Level* and *Days*, and *Charge cycles* and the export include everything.

**Gestures are passed on.** KOReader gives gestures only to the window on top, so the page hands those it doesn't
use to the book or file browser below (`Page:pass`). It passes them only to the Gestures plugin and Live Light
(another plugin, which sets the light with slides along the edges), not to KOReader's own page turns and menus. A
swipe goes to the gestures first, as in a book, and then turns the page. A tap goes to the page first. Actions
come back to the page, which hands them on through `active_widgets`. When the book moves or closes, the page
closes, or you wouldn't see what the gesture did.

**A page with color is refreshed like a book page with a picture** (`partial`, with the dither hint). That brings
out the colors on a Kobo and flashes only as often as KOReader's setting for full refreshes says. Everything else
uses `ui`, which doesn't flash.

**SimpleUI needs three things.** Without them, closing Battery log leaves you in the bare library instead of on
[SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin)'s home screen:

1. A `name` on the page. SimpleUI closes its home screen for sleep, and restores it only after a page with a name
   or a title bar.
2. `_sui_keep_homescreen`. Otherwise SimpleUI closes the home screen when a named page opens.
3. Closing on the next tick after you tap X. The main menu's button lies right below, so a second tap would open
   the menu, and SimpleUI doesn't restore the home screen while a menu is open.

## The exported files

**Advanced → Save data for a computer** writes four files to `koreader/batterylog/`: `intervals.csv`,
`samples.csv`, `processes.csv` and `plugins.csv`. Start with `intervals.csv`. Each row is a stretch of time, with the device's
state and how far the battery fell.

This Python example calculates drain by brightness and Wi-Fi:

```python
import pandas as pd
d = pd.read_csv("intervals.csv")
d = d[(d["mode"] == "awake") & (d.charging == 0) & (d.secs > 0)]
d["light"] = pd.cut(d.fl_pct, [-1, 0, 10, 25, 50, 75, 100])
g = d.groupby(["light", "wifi"], observed=True)[["drop_pct", "secs"]].sum()
print(g.drop_pct / g.secs * 3600)   # % an hour
```

The plugin keeps the records themselves in `koreader/settings/batterylog.sqlite3`.

## Language

The plugin is in English only. `batterylog/gettext.lua` stands in for KOReader's gettext, which would translate the few
words KOReader happens to use too and mix two languages on a page. The text is still marked with `_()`.

## Tests

`luajit tests/run.lua` runs the real plugin files on your computer, with stand-ins for KOReader's modules. The
records are invented to cause trouble: clocks that jump, crashes, time zones, a database from an older version, four
years of use.

The tests can't show you how a page looks, and they skip `batterylog/draw.lua` (drawing).

For a visual regression check, run `KO_DIR=/path/to/koreader/emulator python3 tools/check-screenshots.py 1071dca`.
The emulator directory must contain `luajit` and `reader.lua`. The script compares synthetic Days and Level
widgets at two screen sizes against that Git revision. Use another revision to change the baseline.
The fixtures exercise `batterylog/widgets.lua`, `batterylog/charts.lua`, `batterylog/draw.lua` and the page layout in `batterylog/page.lua`.
