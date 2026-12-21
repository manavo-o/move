# Moving your data

[Back to Move](../README.md)

## Routine text

Use **Today → Import** for a plan you want to repeat. Paste the following example or select **Choose Routine File** for a plain text file. Tap **Review Routine**, check the targets and give the routine a name.

```text
Squat 3x8
Bench Press 3x8-12
Plank 3x45
```

The first number is the set count. The second is the target per set, in seconds for the plank. Move accepts up to 80 lines and 32 KiB. Structured entries work offline. Free-form interpretation depends on Apple Intelligence availability.

## Completed workouts

Finish or discard any active workout before starting a history import. In **History → Import History**, choose the units for weights that have no unit label, then select **Choose History File**.

| Reading mode | When to use it |
| --- | --- |
| **Table or JSON** | Move exports, supported CSV files such as Strong and Hevy, or JSON data. |
| **Map Columns** | Delimited files where Move does not recognize the headers. Assign the columns once for the whole file. |
| **Notes** | Dated text, PDFs or images on devices with Apple Intelligence. Check dates, set counts and weights against the original. |

Open the workout preview before choosing **Import Workouts**. **Discard Preview** leaves the journal unchanged. For notes, **Save Unparsed Lines** is available when some lines could not be read. **Keep Original File** retains a separate copy for details such as RPE or distance that the set log does not capture.

## Back up and restore

1. In **History**, tap the up arrow for **Export History**. Check the workout count and tap **Save to Files**.
2. Save the JSON Lines file somewhere private outside the app. It contains completed workouts with dates, exercises and sets. Weights are in kilograms regardless of display units.
3. On the destination phone, choose **Import History → Table or JSON** and select the file. Inspect the preview and import it.

A history export excludes routines, settings and the in-progress workout. An **Exercise Summary** from Settings contains aggregate numbers for the [desktop companion](companion.md), so it cannot restore individual workouts.
