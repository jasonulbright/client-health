# Troubleshooting

This page lists the most common problems with their cause and fix. The window shows a fixed text. The reason is in the log file: open **Log Output** and select **Open Log File**.

## WinRM did not answer

The **Connection** column of the matrix says Offline, and the finding says "WinRM did not answer. The log file has the reason."

| Cause | Fix |
|---|---|
| The computer is off, or the name is wrong. | Check the name. Test it with `Test-NetConnection <name> -Port 5985`. |
| WinRM is not on. | On the computer, run `Enable-PSRemoting` in an elevated PowerShell, or turn on WinRM with Group Policy. See [External references](external-references.md). |
| The firewall blocks the port. | Allow TCP port 5985 (HTTP) from this computer. |
| The name resolves to the wrong address. | Check DNS for the name. |

![A scan of a computer that does not answer](images/scan-offline.png)

## The account is not an administrator

The row says "The account is not an administrator on this computer. Most checks return NotRun."

Use an account that is a local administrator on the computer, or set an alternate credential.

## The scan stops at a refused credential

The account name or the password is wrong, or the account is locked, disabled or expired. The tool stops, so that the account does not lock. Check the account, select **Set**, and scan again. See [Targets](core/targets.md). See [Permissions](reference/permissions.md).

## A check returns Not run

The check could not run. The finding says why. Common causes:

- The account has no local administrator rights.
- The check needs a part that the computer lacks, for example **DNS Registration** needs a DNS domain and an IPv4 address.
- Both limits of **Low Disk Space** are 0.

## The scan finds many problems on a computer that works

Some checks report findings that do not stop the ConfigMgr client, for example **Orphaned Windows Installer Files** and **Unquoted Program Paths (CWE-428)**. Clear the tick of a check in **Checks** to leave it out of a scan. See [Checks](core/checks.md).

## The repair button is off

| Cause | Fix |
|---|---|
| **Enable Actions** is off. | Turn on **Enable Actions**. A dry run needs no switch: tick **Dry Run (WhatIf)**. |
| No computer is ticked. | Tick a computer, or select **Tick All With a Finding**. |
| The scan found nothing that a repair can fix. | Point at the check in **Checks**. A check with "Manual:" has no repair. |

With **Dry Run (WhatIf)** ticked, the button needs only a ticked computer.

## The result of a repair is still Fail

The tool runs the check again after a repair. The cell keeps the text Fail when the repair did not fix the problem, or when the computer must restart first. Check the finding and the action log. See [Repair](core/repair.md).

## The tool shows a warning when you close the window

If you close the window while work runs, the tool shows "Work Still Running". Select **Wait** to keep the window open.

## Where to look

| What | Where |
|---|---|
| The reason of a failure | The log file. Select **Open Log File**. |
| What a repair did | `ClientHealth-actions.log`. Find the action ID from the result notice. |
| A start that fails | `Logs\ClientHealth-startup-<time>.txt` and `Logs\ClientHealth-crash-<time>.txt`. |

See [Files and logs](reference/files-and-logs.md) and [Error messages](reference/error-messages.md).
