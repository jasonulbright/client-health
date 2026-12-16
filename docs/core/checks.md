# Checks

The Checks view chooses the checks that a scan runs, and sets how many computers the tool handles at the same time.

## What it does

The grid lists every check in the `Checks` folder of the tool. A scan runs the checks that have a tick in the **Run** column. The grid also shows what each check looks for and what its repair does.

## When to use it

Use it to run only some checks, for example only **Low disk space**, or to run a check that is off by default.

## Requirements

None. The list shows even before the first scan.

## Steps

### Choose the checks

1. Select **Checks** in the sidebar.
2. Tick or clear the box in the **Run** column for each check. Select **All** to tick every check. Select **None** to clear every tick.
3. Go back to **Computers** and select **Scan**.

![The Checks view](../images/checks-view.png)

If no check is ticked, **Scan** shows a message and does nothing.

### Set the number of computers at the same time

1. Enter a number from 1 to 256 in **Computers at the same time**. The default is 32.
2. Select **Scan**. The tool saves the number.

An entry that is not a number from 1 to 256 becomes 32.

### Add or remove a check

1. Add a check file to the `Checks` folder, or remove one.
2. Select **Reload**. The tool loads the folder again. A new check runs only after you select **Reload** and tick it.

The file types are in [Reference: checks](../reference/checks.md).

### Use the light theme

![The Checks view in the light theme](../images/checks-light.png)

## Options and settings of this page

| Column | Content |
|---|---|
| Run | The tick that adds the check to a scan. |
| Check | The name of the check. |
| Description | What the check looks for. For a check that is off by default, the text "On demand: not ticked by default." is added. For a check that cannot run here, "Not available:" and the reason are added. |
| Repair | What the repair does. "Manual:" and a text means the tool has no repair and the text says what to do. "No repair." means neither a repair nor a manual step. |

The check settings, for example the number of days for the inventory age, are not in the window. See [Reference: settings](../reference/settings.md).

## Limits

- The window runs the ticked checks. It does not change the setting of a check. Use the command line parameter `-CheckParameter` for that. See [Command line](command-line.md).
- The check **Windows Update components reset** is on demand. It is not ticked by default. When you tick it, a scan shows only the plan. See [Repair](repair.md).

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| Tick one or more checks in the Checks panel. | No check is ticked. | Tick at least one check. |

## Links

- [Computers](computers.md)
- [Reference: checks](../reference/checks.md)
