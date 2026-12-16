# Targets

The Targets row of the Computers view chooses the computers that a scan checks.

## What it does

The Targets list sets where the names come from. The box next to it holds the names, the path, the group or the OU. The tool turns the entry into a list of computer names when you select **Scan**.

## When to use it

Use it before each scan. Change the target type when the names come from another source.

## Requirements

- For a group or an OU: a domain account that can search Active Directory. The tool uses the ActiveDirectory module when it is present, and ADSI when it is not.
- For a list file: a TXT or CSV file that your account can open.

## Steps

### Choose the target type

1. Open the **Targets** list on the Computers view.
2. Select a type.

   ![The list of target types](../images/targets-type-list.png)

3. Enter the value in the box. The tooltip of the box says what the type needs.

### Check computers by name

1. Select **Computer Names**.
2. Enter one or more names, separated by a comma or a space.
3. Select **Scan**.

![Two computer names entered](../images/targets-computer-names.png)

If the box is empty, the tool shows this message and starts no scan.

![The message when no name is entered](../images/targets-no-names.png)

### Use an alternate credential

1. Tick **Alternate Credential**.
2. Select **Set Credential**, and enter the user name and the password of the account.
3. Select **Scan** or **Repair**.

The tool keeps the credential in memory only. It writes no password to a file. If you tick the box and give no credential, the tool shows a message. Select **Set Credential**, or clear the box.

## Options and settings of this page

| Target type | Entry in the box | Notes |
|---|---|---|
| This Computer | None. The box is off. | Runs the checks on this computer with no WinRM. |
| Computer Names | Names, separated by a comma or a space. | A single name of this computer also runs with no WinRM. |
| List File | The path of a TXT or CSV file. Select **Browse** to choose it. | A TXT file has one name in each line. A line that starts with `#` is a comment. A CSV file needs a column named DNSHostName, FQDN, ComputerName, Name, Computer or HostName. |
| AD Group | The name or the distinguished name of the group. | **Include Disabled Computer Accounts** adds the disabled accounts. |
| OU | The distinguished name of the OU, for example `OU=Workstations,DC=contoso,DC=com`. | **Include Child OUs** is on by default. **Include Disabled Computer Accounts** adds the disabled accounts. |

The **Domain Controller** box sets the domain or the domain controller for the group and OU lookups. Leave it empty to use the domain of this computer. The tool saves the value.

## Limits

- A group or an OU returns the computer accounts in it. It does not check that the computers are on.
- The tool removes a name that appears twice.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| Enter one or more computer names. | The box is empty. | Enter at least one name. |
| Select a list file that exists. | The path is empty or the file is missing. | Select **Browse** and choose the file. |
| Enter the name or the distinguished name of the AD group. | The AD Group box is empty. | Enter the group. |
| Enter the distinguished name of the OU, for example OU=Workstations,DC=contoso,DC=com. | The OU box is empty. | Enter the distinguished name. |
| Select Set Credential to give the alternate credential, or clear the box. | **Alternate Credential** is ticked with no credential. | Select **Set Credential**, or clear the box. |
| The target source returned no computer. Check the target. | The group, the OU or the file holds no computer. | Check the entry and the **Domain Controller** box. |

## Links

- [Computers](computers.md)
- [Permissions](../reference/permissions.md)
