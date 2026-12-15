# Troubleshooting

This page lists the most common problems with their cause and fix. The window shows a fixed text. The reason is in the log file: select **Open Log File** under the matrix.

## WinRM did not answer

The matrix row has the result Offline and the text "WinRM did not answer. The log file has the reason."

| Cause | Fix |
|---|---|
| The computer is off, or the name is wrong. | Check the name. Test it with `Test-NetConnection <name> -Port 5985`. |
| WinRM is not on. | On the computer, run `Enable-PSRemoting` in an elevated PowerShell, or turn on WinRM with Group Policy. See [External references](external-references.md). |
| The firewall blocks the port. | Allow TCP port 5985 (HTTP) from this computer. |
| The name resolves to the wrong address. | Check DNS for the name. |

![A scan of a computer that does not answer](images/scan-offline.png)

## The account is not an administrator

The row says "The account is not an administrator on this computer. Most checks return NotRun."

Use an account that is a local administrator on the computer, or set an alternate credential. See [Permissions](reference/permissions.md).

## A check returns Not run

The check could not run. The finding says why. Common causes:

- The account has no local administrator rights.
- The computer has no ConfigMgr client. The check **ConfigMgr client service** returns Not run when the service is not installed.
- The check needs a part that the computer lacks, for example **DNS Registration** needs a DNS domain and an IPv4 address.
- Both limits of **Low disk space** are 0.

## The scan finds many problems on a computer that works

Some checks report findings that do not stop the ConfigMgr client, for example **Orphaned Windows Installer files** and **Unquoted program paths (CWE-428)**. Clear the tick of a check on the Checks view to leave it out of a scan. See [Checks](core/checks.md).

## The Repair button is off

| Cause | Fix |
|---|---|
| **Enable Actions** is off. | Turn on **Enable Actions** in the sidebar. |
| No computer is ticked. | Tick a computer, or select **Tick All With a Finding**. |
| The scan found nothing that a repair can fix. | Check the Repair column on the Checks view. A check with "Manual:" has no repair. |

**Dry Run** needs only a ticked computer.

## The result of a repair is still Fail

The tool runs the check again after a repair. The row keeps the result Fail when the repair did not fix the problem, or when the computer must restart first. Check the finding and the action log. See [Repair](core/repair.md).

## The tool shows a warning when you close the window

If you close the window while work runs, the tool shows "Work Still Running". Select **Wait** to keep the window open.

## Where to look

| What | Where |
|---|---|
| The reason of a failure | The log file. Select **Open Log File**. |
| What a repair did | `ClientHealth-actions.log`. Find the action ID from the result notice. |
| A start that fails | `Logs\ClientHealth-startup-<time>.txt` and `Logs\ClientHealth-crash-<time>.txt`. |

See [Files and logs](reference/files-and-logs.md) and [Error messages](reference/error-messages.md).
