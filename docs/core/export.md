# Export

**Export Report** saves the result of the last scan to files.

## What it does

The button writes a CSV file with one line for each computer and check, a CSV file with the matrix, and an HTML report. The HTML report is one self-contained page.

## When to use it

Use the CSV files to process the result in a script or a spreadsheet. Use the HTML file to share the result with a person.

## Requirements

A scan. Before the first scan, the button is off.

## Steps

### Export a scan

1. Select **Scan (No Change)** and wait for the end.
2. Select **Export Report**.
3. In the **Save As** dialog, keep the name `ClientHealth-<yyyyMMdd-HHmmss>` or enter another. The dialog opens in the `Documents\ClientHealth` folder.
4. Choose the type. **HTML and CSV Report** writes all three files. **CSV Only** writes the two CSV files.
5. Select **Save**. The log drawer and the status line show the paths.

![The Save As dialog of Export Report](../images/export-save-dialog.png)

![The log after the export](../images/exported.png)

Select **Cancel** in the dialog to stop. The tool writes nothing.

## Options and settings of this page

| File | Content |
|---|---|
| `<name>.csv` | One line for each computer and check: ComputerName, CheckId, Check, Status, Finding, ProposedFix, CanRepair, Mode, ExitCode, ScriptStatus, LogPath, Time, Detail and Reason. |
| `<name>-matrix.csv` | One line for each computer, one column for each check. |
| `<name>.html` | One page with the matrix and the findings. |

Under SYSTEM, the command line writes to `%windir%\Logs\WindowsRepair\ClientHealth`. See [Command line](command-line.md).

A new export replaces a CSV file in one step, so that a stopped export keeps the old file. CSV text that starts with `=`, `+`, `-` or `@` gets a quote before it, so that a spreadsheet does not read it as a formula. Numbers stay numbers.

## Limits

- The files hold the last scan. A new scan does not change them.
- The command line can also write JSON. The window does not.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| The report was not written. Check the folder and the file name. The log file has the reason. (dialog **Export**) | The tool could not write the file. | Choose a folder that your account can write to, then export again. |

## Links

- [Computers](computers.md)
- [Command line](command-line.md)
