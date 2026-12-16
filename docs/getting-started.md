# Getting started

This page shows how to install Client Health, check the first computers, and review the result.

## What it does

Client Health checks the ConfigMgr client on one computer or on many computers. It runs the checks over WinRM and shows one row for each computer and one column for each check. The scan only reads. A repair changes a computer only when you turn on **Enable Actions** and confirm. See [Repair](core/repair.md).

## When to use it

Use this page on a new installation, or to check the first computers.

## Requirements

- Windows 10, Windows 11 or Windows Server 2016 or later.
- Windows PowerShell 5.1. PowerShell 7 also works.
- .NET Framework 4.7.2 or later.
- WinRM access from this computer to each computer that you check.
- A Windows account that is a local administrator on each computer that you check. Without these rights, most checks return Not run. See [Permissions](reference/permissions.md).

The tool needs no ConfigMgr console. A connection to a site is optional. See [Options](core/options.md). The window connects with the Windows account that runs it, or with an alternate credential. It stores no password.

## Steps

### Install

1. Download the release zip from the Releases page of the project.
2. Extract the zip to a folder that your account can write to. The tool writes its settings and logs beside the script.
3. Open Windows PowerShell and go to the folder.
4. Run `.\start-clienthealth.ps1`.

The window opens on the Computers view. The target type is **This Computer**.

![The Computers view at the first start](images/start-first-run.png)

### Check the first computers

1. In the **Targets** list, select **Computer Names**. See [Targets](core/targets.md) for the other types.

   ![The list of target types](images/targets-type-list.png)

2. Enter one or more computer names in the box. Separate the names with a comma or a space.
3. Select **Scan**. The tool tests the connection to each computer and then runs the checks that are ticked on the Checks view.

   ![The names entered, before the scan](images/targets-computer-names.png)

4. Wait for the scan to end. A progress bar shows the work. Select **Cancel** to stop before the next check.

   ![The scan while it runs](images/scan-running.png)

If you select **Scan** with no name, the tool shows a message and does nothing.

![The message when no name is entered](images/targets-no-names.png)

### Review the result

The matrix has one row for each computer. The **Result** column shows the worst result of the row. Each check has a column. Select a row to see the findings and the fix in the box under the matrix. See [Computers](core/computers.md).

![The matrix after a scan](images/computers-matrix.png)

### Set the connection (optional)

Select **Options** in the sidebar to enter a site code, an SMS Provider and the expected client values. All are optional. The tool shows the site code and the SMS Provider in the footer. See [Options dialog](core/options.md).

## Options and settings of this page

| Setting | Default | Where |
|---|---|---|
| Target type | This Computer | Computers view |
| Computers at the Same Time | 32 | Checks view |
| Theme | Dark | Sidebar |

## Limits

- The scan checks the computers that answer over WinRM. A computer that does not answer gets one row with the result Offline.
- A computer that is off, or that blocks WinRM, cannot be checked.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| Enter one or more computer names. | The target type is Computer Names and the box is empty. | Enter at least one name. |
| WinRM did not answer. The log file has the reason. | The computer is off, or WinRM is not on. | See [Troubleshooting](troubleshooting.md). |

## Links

- [Targets](core/targets.md)
- [Computers](core/computers.md)
- [Troubleshooting](troubleshooting.md)
