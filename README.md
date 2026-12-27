# Battery log

A [KOReader](https://github.com/koreader/koreader) plugin that shows what drains your e-reader's
battery. It notes the battery level next to what the device was doing (light, Wi-Fi, reading,
asleep) and turns that into plain answers: how long the battery will last, what uses the most, and
whether last night was normal.

<p>
<img src="screenshots/home.png" width="260" alt="Overview: 57%, about 17 hours of reading left, a warning about one night, battery used per hour reading and asleep, and the last 24 hours">
<img src="screenshots/bad-night.png" width="260" alt="One night in detail: lost 16% in 8.8 hours, Wi-Fi was the likely cause">
<img src="screenshots/days-color.png" width="260" alt="Battery used each day, on a color screen">
</p>

*All screenshots are the real plugin running in KOReader's emulator, with invented data.*

- **Light on the battery.** It never wakes the device and has no repeating timer.
- **Private.** Everything stays on the device. Book titles are not recorded unless you turn that on.
- **Honest.** It says "too early to tell" until it has enough data.
- **Made for e-ink.** Large figures, thin lines, nothing animated; six pages along the bottom, and
  one tap to change between them. The UI is heavily inspired by
  [Kobalt](https://github.com/nicoverbruggen/kobalt) ([credits](#credits)).
- **Black and white or color.** Shades, stripes and labels carry the meaning; color is only an extra.

## Install

1. Download `batterylog.koplugin.zip` from the [latest release](../../releases/latest) and unzip it.
   Copy the `batterylog.koplugin` folder into `koreader/plugins/` on the device:
   `/mnt/us/koreader/plugins/` on a Kindle, `/mnt/onboard/.adds/koreader/plugins/` on a Kobo.
2. Restart KOReader. Recording starts by itself.
3. Open **Tools → Battery log → Open Battery log**. To open it while reading, assign
   the **Battery log** action to a gesture.

Then read as usual. The first estimates come after about a day, and tips after about a week.

<img src="screenshots/first-day.png" width="260" alt="Just installed: recording since today, nothing measured yet">

Used with KOReader v2026.07.1 on a Kindle Paperwhite and a Kobo Libra Colour. Other devices are
untested; a reading a device doesn't offer is left empty.

**To update,** delete the old `batterylog.koplugin` folder, copy the new one and restart KOReader. Your
records are kept elsewhere, so they stay.

**To remove it,** delete that folder. To delete the records too, first use *Delete all recorded data* in the
plugin's menu, or delete `koreader/settings/batterylog.sqlite3` afterwards.

## What you can use it for

### "Will it last my trip?"

**Overview** gives the hours of reading left, and the days left at your usual use, sleep included. It
also shows what an hour of reading and an hour asleep take, from the first ten minutes on; until that is
reliable it is marked as rough. The page always looks the same: only the line under the battery changes,
to say whether something needs attention.

### "It lost a lot overnight. Why?"

If the battery dropped far more than usual during a sleep in the last 7 days, the line under the
battery in **Overview** says so. Tap it to see that night and, when it can tell, the likely cause. Here Wi-Fi
kept working all night: 16% gone instead of about 1%. **Asleep** lists the last year's sleeps, newest or
most lost first.

<p>
<img src="screenshots/bad-night.png" width="260" alt="Lost 16% in 8.8 h, usually about 1%. Wi-Fi was busy, the likely cause">
<img src="screenshots/asleep.png" width="260" alt="Every sleep, with what it lost">
</p>

### "Is a brighter light worth it? Does Wi-Fi matter?"

**Causes** shows the battery used per hour at each light level, or with and without Wi-Fi. Tap a bar to split it by the
other one, so that you compare like with like: on the right, Wi-Fi on and off at the same light.
Below the bars it says what each adds, and what to do about it.

<p>
<img src="screenshots/light.png" width="260" alt="Battery used per hour by light: 2.3% with the light off, 6.2% at 76-100%">
<img src="screenshots/wifi.png" width="260" alt="With the light at 26-50%: 3.1% an hour with Wi-Fi off, 4.6% with it on">
</p>

### "Where did today's battery go?"

**Days** shows a week at a time, in use and asleep, with the weeks before it below. Tap a day for its
timeline, or a week to go to it. In **Level**, tap the chart for the exact time and level.

<p>
<img src="screenshots/days.png" width="260" alt="Battery used each day, split into in use and asleep">
<img src="screenshots/day.png" width="260" alt="One day: level chart, state strip and a list of what happened">
<img src="screenshots/level.png" width="260" alt="Battery level over 24 hours, with a tapped moment: 14:26, 65%, asleep">
</p>

### "Did that update make it worse?"

Wait a week, then open **Advanced → Compare periods**: the last 7 or 30 days against the ones
before. It says when a difference is too small to mean anything. Here reading didn't change, but
sleep got worse, because of that one night.

<img src="screenshots/compare.png" width="260" alt="Reading: no clear change. Asleep: more than before">

### "Is my battery wearing out?"

**Advanced → Charge cycles** shows how long each charge lasted, and how long a full one would. Take
a downward trend as a hint: reading more, or with a brighter light, shortens it too.

<p>
<img src="screenshots/cycles.png" width="260" alt="Charge cycles, each with how long a full charge would last">
<img src="screenshots/level-30-days.png" width="260" alt="Battery level over 30 days, with a mark at each charge">
</p>

### "I have my own question"

**Advanced → Explore** groups the records by one or two things (light, warmth, Wi-Fi, book format,
page turns, night mode, hour, weekday and more) and holds others constant. Tap a bar to hold its
value. An outlined bar has too little data to trust.

For example, to see whether PDFs use more than EPUBs, group by book format and hold *Screen in use*
at reading, and the same light and Wi-Fi.

<img src="screenshots/explore.png" width="260" alt="Explore: drain by light and Wi-Fi together, with error margins">

For anything else, **Advanced → Save data for a computer** writes three CSV files to
`koreader/batterylog/`. Start with `intervals.csv`: one row per stretch of time, with what the
device was doing and how much the battery dropped.

## Settings

In **Tools → Battery log**:

| Setting | Default | |
|---|---|---|
| Keep recording | on | Turning it off keeps what was recorded |
| Record background processes | on | Needed to name the likely cause of a bad night; also the heaviest step |
| Record book titles | off | Lets Explore compare books |
| Check the battery every | 2 min | While in use only |
| Delete all recorded data | | Asks first |

## What it costs

It takes a reading when something changes (sleep, wake, charger, light, Wi-Fi, book), and on a touch
or button press if the last one is over 2 minutes old. While the device sleeps it does nothing. The
cost is expected to be far below what reading itself uses, but it has not been measured on a device
yet. The records take a few MB a year, in `koreader/settings/batterylog.sqlite3`.

## Limits

- Outside KOReader it only knows the total drop, not which app caused it.
- It can't measure the battery use of a single process, only its processor time. A likely cause is
  an inference, not a measurement.
- Many devices report the battery in whole percents, so short stretches say little. Advanced shows
  the margin of error as ±.
- Time while charging, while recording was off, or around a crash is left out of the averages.
- Bluetooth can't be read on every device. It then shows as `?`.

## Something wrong?

[Open an issue](../../issues) with your device, the KOReader version, and any lines with `batterylog` in
`koreader/crash.log`. Reports from devices other than the two above are welcome, also when everything works.

## For developers

[docs/design.md](docs/design.md) explains what is recorded, how the numbers are made, and why.
`tools/check.sh` runs the tests; it needs LuaJIT and SQLite, not KOReader.

| File | |
|---|---|
| `main.lua` | KOReader events, menu |
| `bl_collector.lua`, `bl_recorder.lua` | Read the device; decide when to take a sample |
| `bl_store.lua` | SQLite tables, and the `intervals` view everything else reads |
| `bl_analysis.lua` | All the numbers |
| `bl_dashboard.lua`, `bl_advanced.lua` | The pages |
| `bl_page.lua`, `bl_draw.lua`, `bl_text.lua` | Layout, drawing, wording |
| `fonts/`, `icons/` | Loaded from here, so the pages look the same on every device |

Changes are welcome. Please keep it free of repeating timers, and never let color be the only way to tell two things
apart.

## Credits

**The UI is heavily inspired by [Kobalt](https://github.com/nicoverbruggen/kobalt)**, Nico Verbruggen's
e-book reader for e-ink: its serif figures, spaced capitals, shaded bands, and black for what is selected.
Thank you! None of Kobalt's code is used, and its author isn't involved in this plugin.

- Fonts: [Instrument Serif](https://github.com/Instrument/instrument-serif) and
  [IBM Plex](https://github.com/IBM/plex), under the SIL Open Font License.
- Icons: [Phosphor](https://phosphoricons.com) (MIT), except `battery.svg`.
- [KOReader](https://github.com/koreader/koreader), which it runs in.

## License

[GNU AGPL v3](LICENSE), like KOReader. The licenses of the fonts and icons are in `fonts/` and `icons/`.
