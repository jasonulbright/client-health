# Computers

The window scans the computers and shows the result as a matrix.

## What it does

A scan runs the ticked checks on each computer. The matrix shows one row for each computer. The columns are the repair box, the computer name and one column for each ticked check. A **Connection** column shows before the check columns when a computer of the scan does not answer, or when the account is not an administrator on it. The box under the matrix shows the findings of the selected computer. **Log Output** under that box is a drawer with the messages of the tool. It is closed at the start.

## When to use it

Use it to find the computers where the ConfigMgr client, or the Windows parts it needs, are not healthy.

## Requirements

- At least one check ticked in [Checks](checks.md).
- WinRM access and local administrator rights on the computers. See [Permissions](../reference/permissions.md).

## Steps

### Scan

1. Choose the target. See [Targets](targets.md).
2. Select **Scan (No Change)**. The tool tests the connection to each computer first. A computer that does not answer gets one row with Offline in the **Connection** column.
3. Wait for the scan to end. Select **Cancel** to stop before the next check. The scan keeps the results that are done.

![The scan while it runs](../images/scan-running.png)

### Review the matrix

![The matrix after a scan](../images/computers-matrix.png)

1. Look at the check columns. The colors are green (Pass), yellow (Fail and Restart), red (Error and Offline) and grey (Not run and On demand).
2. Select a row. The box under the matrix lists each finding with its fix. An automatic repair starts with "Fix:". A step that you do starts with "Manual Fix:". When every check passed, it says "Every check passed."
3. Point at a cell to see the finding of that check in a tooltip.

The status line shows the number of computers, the number with a finding, and "read only" or "actions on".

After a scan, the tool ticks the Repair box of each computer that has a finding that a repair can fix.

### Filter the matrix

- Enter text in **Filter** to show only the computers whose name contains the text, or that have a finding that contains it.
- Tick **Only Computers With a Finding** to hide the computers where every check passed.

![The matrix with only the computers that have a finding](../images/computers-only-findings.png)

![The matrix filtered by name](../images/computers-filter.png)

### Tick computers for a repair

- Select **Tick All With a Finding** to tick every computer that has a finding.
- Select **Clear Ticks** to clear all boxes.
- Tick or clear one box in the **Repair** column.

Only a computer with a repairable finding can be ticked. See [Repair](repair.md).

### Check a computer that does not answer

A computer that WinRM cannot reach gets one row. The **Connection** column says Offline. The finding says that WinRM did not answer. The log file has the reason. The row counts as a finding in the filter and in the status line.

![A scan of a computer that does not exist](../images/scan-offline.png)

### Work in the light theme

Turn the **Dark Theme** switch off, at the bottom of the left panel, to use the light theme. The tool saves the choice.

![The window in the light theme](../images/computers-light.png)

### Read the log

Select **Log Output** to open the drawer. It shows the messages that the tool writes while it works. Select **Open Log File** to open the log file of the session.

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
- The scan runs one check after the other. Each check runs on several computers at the same time. See [Checks](checks.md).
- A scan of this computer, or of one name that is this computer, runs with no WinRM.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| WinRM did not answer. The log file has the reason. | The computer is off, the name is wrong, or WinRM is blocked. | Check the name and WinRM. See [Troubleshooting](../troubleshooting.md). |
| The account is not an administrator on this computer. Most checks return NotRun. | The account has no local administrator rights. | Use an account with these rights, or set an alternate credential. |
| This computer refused the alternate credential. The scan stopped, so that the account does not lock. | The user name or the password is wrong, or the account is locked, disabled or expired. | Check the account. Select **Set**, enter the credential again, and scan. |
| The run stopped. The log file has the reason. | The scan failed before it ended. | Open **Log Output**, select **Open Log File** and look at the last lines. |
| Tick one or more checks in the Checks list. | No check is ticked. | Tick a check in **Checks**. |

## Links

- [Targets](targets.md)
- [Checks](checks.md)
- [Repair](repair.md)
- [Export](export.md)
