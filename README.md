# Battery log

Battery log is a [KOReader](https://github.com/koreader/koreader) plugin that shows what drains your e-reader's
battery. It records the battery level along with what the device was doing: reading or asleep, light on or off,
Wi-Fi on or off. From that it works out how long the battery will last, what uses the most, and which nights went
wrong.

<p>
<img src="screenshots/home.png" width="260" alt="Overview: 57%, about 17 hours of reading left, a warning about one night, battery used per hour reading and asleep, and the last 24 hours">
<img src="screenshots/bad-night.png" width="260" alt="One night in detail: lost 16% in 8.8 hours, Wi-Fi was the likely cause">
<img src="screenshots/days-color.png" width="260" alt="Battery used each day, on a color screen">
</p>

*The screenshots show the real plugin in KOReader's emulator, with invented data.*

- **It never wakes your device.** It records only while the device is already awake.
- **Your data stays on the device.** The plugin sends nothing anywhere. It leaves out book titles unless you ask
  for them.
- **It doesn't guess early.** Until it has enough data, it says so.
- **It is made for e-ink.** The figures are large, nothing moves, and every page is one or two taps away. It
  works in black and white; color is a bonus.

The UI is heavily inspired by [Kobalt](https://github.com/nicoverbruggen/kobalt) (see [Credits](#credits)).

## Install

1. Download `batterylog.koplugin.zip` from the [latest release](../../releases/latest) and unzip it.
2. Connect your device over USB and copy the `batterylog.koplugin` folder to:
   - Kindle: `koreader/plugins/`
   - Kobo: `.adds/koreader/plugins/` (your computer may hide the `.adds` folder)
3. Restart KOReader. Recording starts by itself.
4. Open **Tools → Battery log → Open Battery log**, in the library or in a book. For a shortcut, assign the
   **Battery log** action to a gesture.

Swipe left or right to turn pages, and down to go back. Your own gestures keep working while Battery log is open.
If you tap a button or chart, Battery log uses the tap; anywhere else, your tap gestures work. If a gesture moves
you in the book or closes it, Battery log closes too.

Open **Overview → ⋯** for battery diagnostics. Jump to the latest sleep of at least an hour, compare
frontlight or Wi-Fi use while reading, or compare the last seven days with the previous seven.
**Reading drain over time** shows six 30-day periods at a time. Use the arrows for the previous six. Different reading habits can change these rates,
so a rise alone does not show battery wear.

**Reading left and measurements** shows the reading time and estimated rate error behind the forecast.
The other measurements follow the period selected under **Used per hour**. They show how much time was
recorded, how much preceded recording, how much is missing since then, how many sleeps fell entirely within the period, and how often the plugin
used the fuel gauge or the battery percentage. Opening a shortcut leaves your saved filters in place.

Now read as usual. Expect the first estimates after about a day and the first tips after about a week.

<img src="screenshots/first-day.png" width="260" alt="Just installed: recording since today, nothing measured yet">

I use it with KOReader v2026.07.1 on a Kindle Paperwhite and a Kobo Libra Colour. I haven't tried other devices or
versions. If your device doesn't report something, such as battery temperature, the plugin leaves it blank.

- **KOReader:** use v2023.04 or later. Recording doesn't work in some older versions.
- **Touch screen:** you need one. With keys alone you can't get past the first page.
- **Language:** English only.
- **Android and PocketBook:** time you spend in other apps is recorded as sleep, because KOReader can't tell the two
  apart there. Take the figures for sleep with care.

**To update,** delete the old `batterylog.koplugin` folder, copy in the new one and restart KOReader. You keep
your records; they are stored elsewhere.

**To uninstall,** delete the folder. Your records stay in `koreader/settings/batterylog.sqlite3`, and files you
saved for a computer in `koreader/batterylog/`. Delete those too if you don't want them. A few settings stay in
KOReader's own settings file and do no harm.

## What it can tell you

### "Will it last my trip?"

**Overview** shows how many hours of reading you have left, and how many days at your usual pace, sleep
included. Below that is what an hour of reading costs, and an hour of sleep. Those two figures appear after ten
minutes, marked as rough until there is enough data to trust them. They cover the last 30 days; tap **Used per
hour** to choose 24 hours, 7 days or a year instead.

### "It lost a lot overnight. Why?"

When a sleep in the past week cost far more than usual, **Overview** says so under the battery level. Tap the
warning to see that sleep and, if the plugin can tell, the likely cause. Here Wi-Fi stayed busy all night, and
the battery lost 16% instead of about 1%. Once you have opened that sleep, the warning goes away.

**Asleep** lists the past year's sleeps of an hour or more, except while charging. Sort it by date or by how much
each one cost. Tap **Unusual** or the **More than usual** count to see just the outliers.
The sleep details show CPU time to help identify busy processes. CPU time cannot tell you the exact battery use of a process.

<p>
<img src="screenshots/bad-night.png" width="260" alt="Lost 16% in 8.8 h, usually about 1%. Wi-Fi was busy, the likely cause">
<img src="screenshots/asleep.png" width="260" alt="Every sleep, with what it lost">
</p>

### "How much does the light cost? And Wi-Fi?"

**Causes** says what the light adds, or Wi-Fi, and what you can do about it. The insight uses the last 60 days of reading. The activity and period controls apply to the bars below them, which show the battery used per
hour at each light level, or with Wi-Fi on and off. A fair comparison changes one thing at a time, so tap a bar to
split it by the other: the picture on the right compares Wi-Fi on and off at the same light level.

<p>
<img src="screenshots/light.png" width="260" alt="Light above 25% adds about 3% an hour. Battery used per hour by light: 2.3% with the light off, 6.2% at 76-100%">
<img src="screenshots/wifi.png" width="260" alt="With the light at 26-50%: 3.1% an hour with Wi-Fi off, 4.6% with it on">
</p>

### "Where did today's battery go?"

**Days** shows a week at a time and splits each day into use and sleep. Tap a day for its timeline, then tap the chart to highlight a matching event.
Swipe right for an older week and left for a newer one. You can also tap a week marked with a chevron below the daily chart. The averages a day leave out today and the day recording began, which aren't
full days. **Level** draws the battery level itself. A line marks the latest reading; tap
elsewhere on the chart to move it, and the text below gives the time, the level and what the device was doing. It
also shows when you plugged the device in and unplugged it. **Year** groups charge counts into 30-day periods. The oldest period may be shorter.

<p>
<img src="screenshots/days.png" width="260" alt="Battery used each day, split into in use and asleep">
<img src="screenshots/day.png" width="260" alt="One day: level chart, state strip and a list of what happened">
<img src="screenshots/level.png" width="260" alt="Battery level over 24 hours, with a moment marked: 14:36, 65%, asleep">
</p>

### "How long has this charge lasted?"

Choose **Charge** in **Level**. The chart starts when you last plugged the device in. Below it you see how long ago
you unplugged it and what it has used since. Once it has used 20%, you also see how long a full charge would last.
The arrow goes back to earlier charges.

<img src="screenshots/level-charge.png" width="260" alt="Plugged in 20:05 at 13%, unplugged 21:25. 24 hours since then, used 20%; a full charge lasts 5.1 days">

### "Did that update make it worse?"

Wait a week, then open **Advanced → Compare periods**. It sets the last 7 or 30 days against the ones before, and
says when a difference is too small to mean anything. In this example reading costs the same as before. Sleep
costs more, and the page points to that one bad night.

<img src="screenshots/compare.png" width="260" alt="Reading: no clear change. Asleep: uses more than before, with one unusual sleep">

### "Is my battery wearing out?"

A **Complete** cycle has records from unplugging to plugging in again without gaps. The ongoing cycle is **Current**. A past cycle with missing observations is **Incomplete**. Tap a cycle to see its chart.

**Advanced → Charge cycles** shows how long each charge lasted, and how long a full one would have. If the
numbers fall over the months, your battery may be aging. You may also just be reading more, or with a brighter
light.

<p>
<img src="screenshots/cycles.png" width="260" alt="Charge cycles, each with how long a full charge would last">
<img src="screenshots/level-30-days.png" width="260" alt="Battery level over 30 days, with the times of each charge">
</p>

### "I have my own question"

**Advanced → Explore** lets you ask it. Group your records by one or two things, such as light, Wi-Fi, book
format or hour of the day, and hold others constant. Tap a bar to look inside it; the arrow at the top goes back.

Do PDFs use more battery than EPUBs? Group by book format. Then hold *Screen in use* at reading, and hold the
light and Wi-Fi at one value each. If a bar is only an outline, it has too little data to trust.

<img src="screenshots/explore.png" width="260" alt="Explore: drain by light and Wi-Fi together, with error margins">

To work on a computer instead, choose **Advanced → Save CSV files**. It writes three CSV files to
`koreader/batterylog/`. Start with `intervals.csv`: each row is a stretch of time, what the device was doing, and
how far the battery fell.

**Before you share these files,** know what is in them: when you used your device and when it slept, its model, the
processes that ran, and, if you enable **Include recorded book titles**, any titles still in the log.
The switch starts off each time you open the export page. Each save replaces the same three files. Deleting the log leaves exports in place.

## Settings

Open **Battery log → Advanced → Settings**:

| Setting | Default | |
|---|---|---|
| Keep recording | on | If you turn it off, you keep what is already recorded |
| Check every | 2 min | Only while you use the device |
| Background processes | on | Needed to find the cause of a bad night, but the most work for the device |
| Book titles | off | Lets you compare books in Explore. Turning it off keeps the titles already recorded |
| Remove recorded book titles | | Clears the titles in the log. Damaged copies and exports stay unchanged |

**Tools → Battery log** has only what must work when the pages can't open: **Keep recording** and
**Delete all recorded data**. The second asks first. You can't undo it.

### Managing records

**Advanced → Records** shows how many records you have, how much space they take and which dates are compressed.
Nothing is compressed or deleted automatically.

- **Compress records** keeps every reading in the database but hides the selected records from charts, statistics
  and CSV exports.
- **Delete records** permanently removes the selected records, even if compressed. It leaves existing CSV files
  alone. To save a full copy first, use **Open with compressed records** if you have any.
- **Open with compressed records** opens a temporary copy of the full history, marked *Archive*. Choose
  **Advanced → Save CSV files** during this visit to include compressed records. To go back, choose
  **Records → Return to the ordinary view** or close Battery log. The copy takes time and temporary storage to
  build. New readings appear next time.

Compressing or deleting doesn't make the database file smaller. The space is reused for new records.

To choose the records, select an age, such as **90 days**, or two days in the calendar. The days can be in
different months, in either order, and both are included. For a single day, select it once. Select the month's name
to jump to another month or year. You see how many records that is before you confirm.

The plugin uses the device's local calendar and the time a reading was taken. Process readings use their end
time. A gap in the readings breaks a charge cycle.

Removing titles and deleting all data also apply to compressed records. Earlier versions cannot read compressed
records. Keep a backup before downgrading.

## Does it drain the battery itself?

It should use far less than reading does, but I haven't measured it on a device yet.

It takes a reading when something changes: the device sleeps or wakes, you open a book, plug in the charger, or
change the light or Wi-Fi. It also takes one when you touch the screen or press a button, if the last is more
than 2 minutes old. While the device sleeps, the plugin does nothing.

The records grow by roughly 5 to 15 MB a year, depending on how much you read.

## What it can't tell you

- **Which app drained the battery outside KOReader.** It sees only the total.
- **How much battery one process used.** It knows how long each process kept the processor busy, and infers the
  likely cause from that.
- **Much about short stretches.** Many devices report the battery in whole percents, so a few minutes of reading
  may show no change at all. The Advanced pages give the margin of error as ±.
- **Whether Bluetooth was on,** on some devices. Explore then says *Bluetooth not known*.

Averages leave out time spent charging, time when recording was off, and time around a crash.

## Something wrong?

[Open an issue](../../issues). Say which device and KOReader version you have, and include any lines that mention
`batterylog` in `koreader/crash.log`. Issues are public: look through anything you attach first. If it works on a
device I haven't tried, I'd like to hear that too.

## For developers

Changes are welcome. Two rules: no repeating timers, and never let color be the only way to tell two things apart.

[docs/design.md](docs/design.md) explains what the plugin records, how it calculates its numbers, and why.
`tools/check.sh` runs the tests; you need LuaJIT and SQLite, but not KOReader.

| File | What it does |
|---|---|
| `main.lua` | Handles KOReader's events and the menu |
| `bl_collector.lua`, `bl_recorder.lua` | Read the device, and decide when to |
| `bl_store.lua` | Keeps the records in SQLite, and defines the `intervals` view |
| `bl_analysis.lua` | Calculates all the numbers |
| `bl_dashboard.lua`, `bl_advanced.lua`, `bl_data.lua` | Build the pages |
| `bl_history.lua`, `bl_codec.lua` | Compress and delete records |
| `bl_page.lua`, `bl_draw.lua`, `bl_text.lua` | Lay out, draw and word them |
| `bl_gettext.lua` | Keeps the text in English |
| `fonts/`, `icons/` | Make the pages look the same on every device |

## Credits

**The UI is heavily inspired by [Kobalt](https://github.com/nicoverbruggen/kobalt)**, Nico Verbruggen's e-book
reader for e-ink. The serif figures, spaced capitals, shaded bands and black selections all follow its example.
Thank you! The plugin uses none of Kobalt's code, and its author isn't involved.

The fonts are [Instrument Serif](https://github.com/Instrument/instrument-serif) and
[IBM Plex](https://github.com/IBM/plex) (SIL Open Font License). The icons are from
[Phosphor](https://phosphoricons.com) (MIT); `battery.svg` is adapted from theirs.

## License

[GNU AGPL v3](LICENSE), like KOReader. The fonts and icons keep their own licenses, in `fonts/` and `icons/`.
