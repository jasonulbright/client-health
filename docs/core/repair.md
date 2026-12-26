# Repair

A repair changes a computer to fix a finding. The tool repairs only after you turn on **Enable Actions** and confirm.

## What it does

A repair runs the fix for each finding that a repair can fix, on each ticked computer. A dry run shows what the repair would do and changes nothing. **Dry Run (WhatIf)** turns the repair button into a dry run. Each repair and each dry run goes to the action log with an action ID.

## When to use it

Use a dry run first. Use a repair when the dry run shows the change that you want.

## Requirements

- A scan with at least one finding that a repair can fix.
- A ticked computer. Only a computer with a repairable finding can be ticked.
- For a repair: **Enable Actions** is on. It is off at each start of the tool, and the tool does not save it.
- WinRM access and local administrator rights on the computer.

## Steps

### Turn on Enable Actions

1. Turn on **Enable Actions**, at the right of the action row.
2. **Repair Ticked Computers** becomes available when at least one computer is ticked.

![Enable Actions on, with computers ticked](../images/repair-actions-on.png)

### Run a dry run

1. Tick the computers.
2. Tick **Dry Run (WhatIf)**. It needs no **Enable Actions**.
3. Select **Repair Ticked Computers**.
4. In the **Confirm Action** dialog, select **Dry Run**, or **Cancel**. The dialog has no **Run** button.
5. Wait for the end. A notice shows how many results the dry run made and how many it could not do.

![The notice at the end of a dry run](../images/dry-run-result.png)

The matrix shows the result of the dry run. The row keeps its finding, because a dry run changes nothing.

![The matrix after a dry run](../images/dry-run-matrix.png)

### Repair

1. Clear **Dry Run (WhatIf)**. Tick the computers.
2. Select **Repair Ticked Computers**.
3. In the **Confirm Action** dialog, check the number of computers, the names of the first five, and the list of repairs. Select **Run** to repair, **Dry Run** to do a dry run, or **Cancel**. **Cancel** is the default.

   ![The Confirm Action dialog](../images/repair-confirm-dialog.png)

4. Wait for the end. The tool writes a STARTED line to the action log before the work and an OK or FAILED line after it. Then it runs the check again and replaces the rows of the matrix with the new result.
5. A notice shows how many results the repair made and how many it could not do.

The dialog in the light theme:

![The Confirm Action dialog in the light theme](../images/repair-confirm-light.png)

### Close the window while work runs

If you close the window while work runs, the tool shows the warning **Work Still Running**. The text depends on the work. Select **Wait** to keep the window open. Select **Close Anyway** to close it. The window waits at most 30 seconds for the work to reach its next step, so that the tool can remove the copies of a repair source.

| Work | What **Close Anyway** does |
|---|---|
| Scan or dry run | Stops the work. A scan and a dry run change nothing. |
| Repair | Stops the wait. The repair can stop before it is complete, and the result is not known. |

For a repair or a dry run, the tool writes a CLOSED line to the action log.

The image shows the warning during a dry run.

![The warning when work still runs](../images/repair-close-warning.png)

### Review the action log

Each repair and each dry run writes lines to `ClientHealth-actions.log`. The fields are in [Reference: files and logs](../reference/files-and-logs.md). The notice gives the action ID. Use it to find the lines.

## Options and settings of this page

| Item | Meaning |
|---|---|
| Enable Actions | Off at each start. Needed for a repair. Not needed for a dry run. |
| Dry Run (WhatIf) | Calls the repair with `-WhatIf`. Nothing changes. A repair script that does not support `-WhatIf` runs its check instead. |
| Cancel (action row) | Stops before the next check. A repair that runs now is not cut off. |
| Confirm Action | Shows the number of computers, the names of the first five, and the list of repairs. |

What each repair does is in [Reference: checks](../reference/checks.md). A check with "Manual:" in the Repair column has no repair. The text says what to do by hand.

## Limits

- The repair of a check that is on demand, **Windows Update Components Reset**, runs only when you start it on purpose, with the command line parameter `-RepairCheck`. See [Command line](command-line.md).
- The check **Stale and Orphaned User Profiles** removes profiles in a repair. Do a dry run first. See [Reference: checks](../reference/checks.md).
- A repair can need a restart. Restart the computer, then scan again.
- The tool does not undo a repair. Some repairs write a backup, and the reference page says which.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| The run stopped. The log file has the reason. | The repair failed before it ended. | Open **Log Output** and select **Open Log File**. Check the action log for the action ID. |
| The box for an alternate credential is ticked, but no credential is set. Set the credential, or clear the box. | The credential is missing. | Select **Set**, or clear the box. |
| Repair Failed (notice) | The tool could not do the repair on one or more computers. | Check the FAILED line of the action log and the log file. |

## Links

- [Computers](computers.md)
- [Reference: checks](../reference/checks.md)
- [Reference: files and logs](../reference/files-and-logs.md)
