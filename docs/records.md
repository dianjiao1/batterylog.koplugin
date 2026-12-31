# Managing records

**Advanced → Records** shows how many records you have, how much space they take and which dates are compressed.
Nothing is compressed or deleted automatically.

## Choose a date range

To choose the records, select an age, such as **90 days**, or two days in the calendar. The days can be in
different months, in either order, and both are included. For a single day, select it once. Select the month's name
to jump to another month or year. You see how many records that is before you confirm.

## Compress, export or delete records

- **Compress records** keeps every reading in the database but hides the selected records from charts, statistics
  and CSV exports.
- **Delete records** permanently removes the selected records, even if compressed. It leaves existing CSV files
  alone. To save a full copy first, use **Open with compressed records** if you have any.
- **Open with compressed records** opens a temporary copy of the full history, marked *Archive*. Choose
  **Advanced → Save CSV files** during this visit to include compressed records. To go back, choose
  **Records → Return to the ordinary view** or close Battery log. The copy takes time and temporary storage to
  build. New readings appear next time.

Deleting also removes the plugin and patch totals of those days. Compressing leaves them on the Plugins and patches page.

Compressing or deleting doesn't make the database file smaller. The space is reused for new records.

## Dates and backups

The plugin uses the device's local calendar and the time a reading was taken. Process readings use their end
time. A gap in the readings breaks a charge cycle.

Removing titles and deleting all data also apply to compressed records. Earlier versions cannot read compressed
records. Keep a backup before downgrading.

[Back to Battery log](../README.md#settings)
