# Checks

The **Checks** group in the left panel chooses the checks that a scan runs. It also sets how many computers the tool handles at the same time, and the repair source of the Component Store check.

## What it does

The list shows every check in the `Checks` folder of the tool. A scan runs the checks that have a tick. The matrix has one column for each ticked check.

## When to use it

Use it to run only some checks, for example only **Low Disk Space**, or to run a check that is off by default.

## Requirements

None. The list shows before the first scan.

## Steps

### Choose the checks

1. In **Checks**, tick or clear the box of each check. Select **All** to tick every check. Select **None** to clear every tick.
2. Point at a check to read what it finds and what its repair does.
3. Select **Scan (No Change)**.

![The checks of the window](../images/checks-view.png)

If no check is ticked, **Scan (No Change)** shows a message and does nothing.

### Set the number of computers at the same time

1. Enter a number from 1 to 256 in **Computers at the Same Time**. The default is 32.
2. Select **Scan (No Change)**. The tool saves the number.

An entry that is not a number from 1 to 256 becomes 32.

### Add or remove a check

1. Add a check file to the `Checks` folder, or remove one.
2. Select **Reload Folder**. The tool loads the folder again. A check that was in the list keeps its tick. A new check has a tick when it is on by default.

The file types are in [Reference: checks](../reference/checks.md).

### Set a repair source for the Component Store

Without a source, DISM uses Windows Update. To use another source:

1. In **Component Store Repair Source**, enter the path of an ISO, WIM or ESD file, or of a folder.
2. For a path on the targets, use a drive letter, for example `D:\sources\install.wim`. A network share does not work, because the remote session cannot pass the credential to the share.
3. For a source on this computer, tick **Copy From This Computer First**. **Browse File** and **Browse Folder** choose the source and set this tick.

With the tick, a repair copies the source to a folder `ClientHealthSource-<random>` below the Windows folder of each target, and removes the copy after the run. A dry run copies nothing. This computer reads the source instead, and compares the edition and the build of its images with each target. A build that differs gives a warning.

### Use the light theme

![The checks in the light theme](../images/checks-light.png)

## Options and settings of this page

| Control | Content |
|---|---|
| The tick of a check | Adds the check to a scan. |
| The tooltip of a check | What the check looks for, and its repair. "Manual:" and a text means that the tool has no repair and the text says what to do. |
| **All**, **None**, **Reload Folder** | Tick all, clear all, load the check files again. |
| **Computers at the Same Time** | 1 to 256. |
| **Component Store Repair Source** | Empty: DISM uses Windows Update. |

The other check settings, for example the number of days for the inventory age, are not in the window. See [Reference: settings](../reference/settings.md).

## Limits

- The window runs the ticked checks. It does not change the settings of a check. Use the command line parameter `-CheckParameter` for that. See [Command line](command-line.md).
- The check **Windows Update Components Reset** is on demand. It is not ticked by default. When you tick it, a scan shows only the plan. See [Repair](repair.md).

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| Tick one or more checks in the Checks list. | No check is ticked. | Tick at least one check. |

## Links

- [Computers](computers.md)
- [Reference: checks](../reference/checks.md)
