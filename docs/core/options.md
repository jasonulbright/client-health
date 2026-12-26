# Options dialog

The Options dialog sets the optional site values and the expected client values, and shows the version of the tool.

## What it does

The Connection page holds five optional values: the SMS Provider, the site code, the client install source, the client version and the wanted client site. The tool shows the site code and the SMS Provider in the footer of the window. The About page shows the version, the author and the license.

## When to use it

Use it to give the client checks their expected values. Without these values, the tool still checks the computers, but the client version check returns Not run.

## Requirements

None.

## Steps

### Set the site code and the SMS Provider

1. Select **Options** at the bottom of the left panel.
2. On the **Connection** page, enter the SMS Provider as a computer name or a fully qualified domain name, for example `cm01.contoso.com`.
3. Enter the site code, three letters or digits, for example `ABC`.
4. Optional: enter **Client Install Source** and **Client Version**. Leave them empty to use the values of the site. Enter **Wanted Client Site** only when the clients must be on that site.
5. Select **OK**. The footer shows the site code and the SMS Provider. Select the footer to open the dialog again.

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
| Client Install Source | A folder that has `ccmsetup.exe`. Optional. | Empty: the Client folder of the site server |
| Client Version | Four numbers with dots. Optional. | Empty: the client version of the site |
| Wanted Client Site | Three letters or digits. Optional. | Empty: each client keeps its assigned site |

When you choose a site in the AppPackager Suite Launcher, the site code is read only. Change the site in the launcher, then restart the tool.

The tool connects to the computers with the Windows account that runs it, or with the alternate credential of the left panel. It stores no password. With an SMS Provider and a site code, it reads the management point, the install source and the client version from the site. The account needs local administrator rights on each computer that it checks. Only a repair makes changes.

## Limits

- **Wanted Client Site** changes the result of the **Site Assignment** check: a client that is assigned to another site is a finding. The **Site Code** does not change the assignment of a client.
- The footer shows the values only. The tool does not test them.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| The site code has three letters or digits. | The site code has another length or other characters. | Enter three letters or digits. |
| The client version has four numbers, for example 5.00.9999.1000. | The entry is not a version. | Enter four numbers, or clear the field. |
| The wanted client site has three letters or digits. | The entry has another length or other characters. | Enter three letters or digits, or clear the field. |
| The SMS Provider is a computer name or a fully qualified domain name. | The entry has characters that a name cannot have. | Enter a name, for example `cm01.contoso.com`. |

## Links

- [Settings](../reference/settings.md)
- [Permissions](../reference/permissions.md)
