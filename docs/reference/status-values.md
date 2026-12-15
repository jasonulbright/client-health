# Status values

This page lists the statuses of a check result, the text in the matrix, and the exit codes of the command line.

## Statuses

| Status | Matrix text | Exit code | Meaning |
|---|---|---|---|
| Healthy | Pass | 0 | The check found no problem. |
| Repaired | Pass | 0 | A repair fixed the problem. |
| Issue | Fail | 1 | The check found a problem. |
| RepairFailed | Fail | 2 | A repair ran and did not fix the problem. |
| RebootRequired | Restart | 3010 | The computer must restart. |
| Available | On demand | 0 | The check is not ticked by default. When you tick it, a scan shows only the plan. |
| NotRun | Not run | 3 | The check could not run. |
| Error | Error | 2 | The check itself failed. |
| Unreachable | Offline | 4 | WinRM did not answer. |

## Result of a row

The **Result** column shows the worst status of the row. The order, from the worst, is Error, Unreachable, Not run, Issue, Restart, Healthy. On the command line, the exit code is the most severe code of all rows, in this order: 2, 4, 3, 1, 3010, 0.

## Colors

| Matrix text | Color |
|---|---|
| Pass | Green |
| Fail, Restart | Yellow |
| Error, Offline | Red |
| Not run, On demand | Grey |

## Links

- [Computers](../core/computers.md)
- [Command line](../core/command-line.md)
