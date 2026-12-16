# Computers

The Computers view scans the computers and shows the result as a matrix.

## What it does

A scan runs the ticked checks on each computer. The matrix shows one row for each computer. The columns are the repair box, the computer name, the worst result of the row, and one column for each check. The box under the matrix shows the findings of the selected computer.

## When to use it

Use it to find the computers where the ConfigMgr client, or the Windows parts it needs, are not healthy.

## Requirements

- At least one check ticked on the [Checks](checks.md) view.
- WinRM access and local administrator rights on the computers. See [Permissions](../reference/permissions.md).

## Steps

### Scan

1. Choose the target on the Computers view. See [Targets](targets.md).
2. Select **Scan**. The tool tests the connection to each computer first. A computer that does not answer gets one row with the result Offline.
3. Wait for the progress bar to end. Select **Cancel** to stop before the next check. The scan keeps the results that are done.

![The scan while it runs](../images/scan-running.png)

### Review the matrix

![The matrix after a scan](../images/computers-matrix.png)

1. Look at the **Result** column. It shows the worst result of the row.
2. Look at the check columns. The colors are green (Pass), yellow (Fail and Restart), red (Error and Offline) and grey (Not run and On demand).
3. Select a row. The box under the matrix lists each finding with its fix. An automatic repair starts with "Fix:". A step that you do starts with "Manual fix:". When every check passed, it says "Every check passed."
4. Point at a cell to see the finding of that check in a tooltip.

After a scan, the tool ticks the Repair box of each computer that has a finding that a repair can fix.

### Filter the matrix

- Enter text in **Filter** to show only the computers whose name contains the text, or that have a finding that contains it.
- Tick **Only computers with a finding** to hide the computers where every check passed.

![The matrix with only the computers that have a finding](../images/computers-only-findings.png)

![The matrix filtered by name](../images/computers-filter.png)

### Tick computers for a repair

- Select **Tick all with a finding** to tick every computer that has a finding.
- Select **Clear ticks** to clear all boxes.
- Tick or clear one box in the **Repair** column.

Only a computer with a repairable finding can be ticked. See [Repair](repair.md).

### Check a computer that does not answer

A computer that WinRM cannot reach gets one `Connection` row. Its result is Offline. The row says that WinRM did not answer. The log file has the reason.

![A scan of a computer that does not exist](../images/scan-offline.png)

### Work in the light theme

Turn the **Dark theme** switch off in the sidebar to use the light theme. The tool saves the choice.

![The Computers view in the light theme](../images/computers-light.png)

## Options and settings of this page

| Result | Cell text | Meaning |
|---|---|---|
| Healthy | Pass | The check found no problem. |
| Repaired | Pass | A repair fixed the problem. |
| Issue | Fail | The check found a problem. |
| Repair failed | Fail | A repair ran and did not fix the problem. |
| Restart required | Restart | The computer must restart. |
| Error | Error | The check itself failed. |
| Unreachable | Offline | WinRM did not answer. |
| Not run | Not run | The check could not run, for example for a missing right or a missing part. |
| Available | On demand | The check is not ticked by default. It is a repair that you start on purpose. |

See [Status values](../reference/status-values.md) for the exit codes.

## Limits

- The matrix shows the last scan. A new scan replaces it.
- The scan runs the checks of one computer one after the other. It handles several computers at the same time. See [Checks](checks.md).
- A scan of this computer, or of one name that is this computer, runs with no WinRM.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| WinRM did not answer. The log file has the reason. | The computer is off, the name is wrong, or WinRM is blocked. | Check the name and WinRM. See [Troubleshooting](../troubleshooting.md). |
| The account is not an administrator on this computer. Most checks return NotRun. | The account has no local administrator rights. | Use an account with these rights, or set an alternate credential. |
| The run stopped. The log file has the reason. | The scan failed before it ended. | Select **Open log file** and look at the last lines. |
| Tick one or more checks in the Checks panel. | No check is ticked. | Tick a check on the Checks view. |

## Links

- [Targets](targets.md)
- [Checks](checks.md)
- [Repair](repair.md)
- [Export](export.md)
