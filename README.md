# Client Health

[![Latest release](https://img.shields.io/github/v/release/jasonulbright/client-health?label=release)](https://github.com/jasonulbright/client-health/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/jasonulbright/client-health/total?label=downloads)](https://github.com/jasonulbright/client-health/releases)
[![Platform](https://img.shields.io/badge/platform-Windows-0078D4)](#requirements)
[![License](https://img.shields.io/github/license/jasonulbright/client-health)](LICENSE)

Check the health of the ConfigMgr client on one computer or on many computers. The tool has 27 checks. A scan runs 26 of them by default; Windows Update Components Reset is on demand. It reaches other computers over WinRM and shows one row for each computer and one column for each ticked check. Fix a finding with a repair, after a confirmation and a dry run. Export the result as CSV or HTML. The scan only reads. A repair runs only when **Enable Actions** is on. Each repair and each dry run goes to an action log.

![Client Health after a scan of two computers](docs/images/computers-matrix.png)

## User guide

The user guide is in [docs/index.md](docs/index.md). It has a page for each part of the window, a page for each check, the command line, reference pages and troubleshooting. Every image in it is a capture of the running window.

## Features

- One window and an Options dialog. The left panel holds the targets, the credential and the checks. The right panel holds the actions, the filter, the matrix, the findings and the log drawer.
- Has 27 checks, for example the ConfigMgr client and its version, identity and database, the client cache, the Microsoft Policy Platform, site assignment, pending restart, inventory age, the WMI repository, Group Policy Registry.pol, the component store, disk space and stale user profiles. See [docs/reference/checks.md](docs/reference/checks.md).
- Takes the computers from a list of names, a list file, an Active Directory group or an OU. It can also check the computer that runs the tool.
- Scans many computers at the same time (default 32, up to 256) and keeps going when one computer does not answer.
- Shows the result as a matrix: Pass, Fail, Restart, Error, Offline, Not run and On demand. A tooltip on a cell gives the finding. The box under the matrix gives the findings and the fixes.
- Takes a repair source for the Component Store check: an ISO, WIM or ESD file, or a folder.
- Repairs a finding on one computer or many. Each repair asks for a confirmation that shows the computer count, offers a dry run, and writes to the action log with an action ID. The tool checks the computer again after the repair.
- Exports the result as CSV (list and matrix) and as a self-contained HTML report.
- Runs from the command line as `Invoke-ClientHealth.ps1`, also under SYSTEM from a ConfigMgr script or package. The exit code tells the result.
- Dark and light themes with a runtime toggle, like the other tools of the AppPackager Suite.

## Requirements

- Windows 10 / 11 or Server 2016+
- PowerShell 5.1 (PowerShell 7 also works)
- .NET Framework 4.7.2+
- WinRM access to each computer that you check, and an account that is a local administrator on it. The tool needs no ConfigMgr console. A connection to a site is optional: the client checks read the expected values from it.

The window connects with the Windows account that runs it, or with an alternate credential that you give. The tool keeps the credential in memory only and stores no password.

## Quick start

1. Download the release zip from the [Releases](https://github.com/jasonulbright/client-health/releases) page and extract it.
2. Run `start-clienthealth.ps1` with Windows PowerShell.
3. In **Targets**, choose **Computer Names or FQDNs**, enter the names, and select **Scan (No Change)**.

See [docs/getting-started.md](docs/getting-started.md) for the steps with images.

## Command line

```powershell
.\Invoke-ClientHealth.ps1 -ComputerName PC01,PC02
.\Invoke-ClientHealth.ps1 -ADGroup 'Workstations' -Check 'DiskSpace','PendingReboot' -NoReport
.\Invoke-ClientHealth.ps1 -ComputerName PC01 -Repair -RepairCheck CcmCache -WhatIf
```

| Parameter | Use |
|---|---|
| `-ComputerName`, `-ComputerListPath`, `-ADGroup` | The computers to check. With none of them, the script checks the computer that runs it. |
| `-Check`, `-IncludeOnDemand`, `-ListChecks` | The checks to run. |
| `-Repair`, `-RepairCheck` | Repair the findings. Add `-WhatIf` for a dry run. |
| `-ReportPath`, `-ReportFormat`, `-NoReport`, `-PassThru` | The report. |
| `-Gui` | Open the window. |

The full list is in [docs/core/command-line.md](docs/core/command-line.md). The exit codes are 0 (healthy), 1 (issue), 2 (error), 3 (not run), 4 (unreachable) and 3010 (restart required).

## Files

The tool writes its settings, its logs and its reports in known folders. The list is in [docs/reference/files-and-logs.md](docs/reference/files-and-logs.md).

## Tests

The Pester tests are in `Tests`. They run on Windows PowerShell 5.1 and on PowerShell 7, on a lab computer, not on a development computer.

## Structure

| Folder | Content |
|---|---|
| `Checks` | One file for each check: its settings, the check and the repair. |
| `Scripts` | The scripts that some checks run on the target computer. |
| `Module` | The `ClientHealth` module: targets, scan, repair and reports. |
| `Lib` | The shared libraries of the AppPackager Suite. |
| `docs` | The user guide and its images. |
| `tools/guide-capture` | The command that takes the images of the guide. |
| `Tests` | The Pester tests. |

## License

MIT. See [LICENSE](LICENSE).
