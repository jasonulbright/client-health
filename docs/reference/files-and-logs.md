# Files and logs

This page lists every folder and file that the tool writes.

## Files beside the script

| Path | Content |
|---|---|
| `ClientHealth.prefs.json` | The settings: DarkMode, SiteCode, SMSProvider, InstallSource, ClientVersion, WantedSiteCode, ThrottleLimit and Server. |
| `ClientHealth.windowstate.json` | The size and position of the window. |
| `Logs\ClientHealth-<yyyyMMdd-HHmmss>.log` | The log of one session. The button **Open Log File** in the **Log Output** drawer opens it. |
| `Logs\ClientHealth-startup-<yyyyMMdd-HHmmss>.txt` | The transcript of the start of the tool. |
| `Logs\ClientHealth-crash-<yyyyMMdd-HHmmss>.txt` | The error of an unhandled exception. It is written only when one occurs. |

With a site chosen in the AppPackager Suite Launcher, the settings of the site are in `%LOCALAPPDATA%\AppPackagerData\sites\<SITE>\tools\client-health`.

## The action log

The tool writes each repair and each dry run to `ClientHealth-actions.log`.

| Case | Path |
|---|---|
| A site is chosen | `%LOCALAPPDATA%\AppPackagerData\sites\<SITE>\tools\client-health\ClientHealth-actions.log` |
| No site is chosen | `Logs\ClientHealth-actions.log` beside the script |

The tool appends to the file. The encoding is UTF-8 without a byte order mark. Each line has these fields, separated by ` | `.

| Field | Content |
|---|---|
| StartedAt | The local time, `yyyy-MM-dd HH:mm:ss`. |
| ActionId | Eight hexadecimal characters. The result notice shows the same id. |
| Account | The Windows account that ran the action. |
| Computer | The computers of the action. |
| Action | `Repair`. |
| Mode | `Dry run` or `Run`. |
| Outcome | `STARTED`, `OK`, `FAILED` or `CLOSED`. |
| Summary | A short text. |

Indented lines under a line give the steps. Lines that start with `Detail:` go to the file only, not to the window.

## Reports

| Case | Folder |
|---|---|
| The window | `Documents\ClientHealth`. The dialog lets you choose another folder. |
| The command line, default | `Documents\ClientHealth` |
| The command line under SYSTEM | `%windir%\Logs\WindowsRepair\ClientHealth` |

A report has the name `ClientHealth-<yyyyMMdd-HHmmss>` and the extensions `.csv`, `-matrix.csv`, `.html` and, on the command line, `.json`.

## Files on the target computers

| Path | Written by |
|---|---|
| `%windir%\ClientHealthSetup-<random>`, removed when client setup ends | The copy of the client install source. |
| `%windir%\ccmsetup\Logs\ccmsetup.log` | Client setup, during a client repair. |
| `%windir%\Logs\WindowsRepair\InstallerOrphans` | The repair of Orphaned Windows Installer Files. Only administrators and SYSTEM can write it. |
| `%windir%\Logs\WindowsRepair\MsiRepair-<random>`, removed when the repair ends. It stays when `msiexec` does not end in time. | The copy of the source of Missing Windows Installer Files. |
| `%windir%\ClientHealthSource-<random>`, removed after the run | The copy of the Component Store repair source. |
| A JSON backup next to the log of the script | The repair of Unquoted Program Paths. |
| A backup of `Registry.pol` | The repair of Group Policy Registry.pol. |
| A backup of the WMI repository | The repair of the WMI Repository. |
| A temporary folder in `%windir%\Temp`, removed at the end | The scripts that the tool copies to the computer. |
| `%windir%\CCM\Logs`, or `%windir%\Logs\WindowsRepair` when that folder does not exist | The logs of the repair scripts, on each target computer. |

## Links

- [Settings](settings.md)
- [Repair](../core/repair.md)
