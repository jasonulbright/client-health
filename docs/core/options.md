# Options dialog

The Options dialog sets the optional site code and the SMS Provider, and shows the version of the tool.

## What it does

The Connection page holds two optional values. The tool shows them in the footer of the window. The About page shows the version, the author and the license.

## When to use it

Use it to record the site and the SMS Provider that you work with. The tool does not need them to check computers.

## Requirements

None.

## Steps

### Set the site code and the SMS Provider

1. Select **Options** in the sidebar.
2. On the **Connection** page, enter the SMS Provider as a computer name or a fully qualified domain name, for example `cm01.contoso.com`.
3. Enter the site code, three letters or digits, for example `ABC`.
4. Select **OK**. The footer shows the site code and the SMS Provider. Select the footer to open the dialog again.

![The Connection page of the Options dialog](../images/options-connection.png)

The dialog in the light theme:

![The Options dialog in the light theme](../images/options-light.png)

If a value is not valid, the tool shows a message and keeps the dialog open.

![The message for a site code that is not valid](../images/options-bad-site-code.png)

### See the version

Select **About** in the list of pages.

![The About page](../images/options-about.png)

## Options and settings of this page

| Field | Rule | Default |
|---|---|---|
| SMS Provider (FQDN) | A computer name or a fully qualified domain name. Optional. | Empty |
| Site Code | Three letters or digits. Optional. | Empty |

When you choose a site in the AppPackager Suite Launcher, the site code is read only. Change the site in the launcher, then restart the tool.

The tool connects to the computers with the Windows account that runs it, or with the alternate credential. It stores no password. It does not look up a site. The account needs local administrator rights on each computer that it checks. Only a repair makes changes.

## Limits

- The site code and the SMS Provider do not change what the checks do. The checks run on the computers, not on the site.
- The footer shows the values only. The tool does not test them.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| The site code has three letters or digits. | The site code has another length or other characters. | Enter three letters or digits. |
| The SMS Provider is a computer name or a fully qualified domain name. | The entry has characters that a name cannot have. | Enter a name, for example `cm01.contoso.com`. |

## Links

- [Settings](../reference/settings.md)
- [Permissions](../reference/permissions.md)
