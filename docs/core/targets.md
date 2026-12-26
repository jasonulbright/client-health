# Targets

The **Targets** group in the left panel chooses the computers that a scan checks.

## What it does

The radio buttons set where the names come from. The box under each button holds the names, the path, the group or the OU. When you select a box, the tool selects its button. The tool turns the entry into a list of computer names when you select **Scan (No Change)**.

## When to use it

Use it before each scan. Change the target type when the names come from another source.

## Requirements

- For a group or an OU: a domain account that can search Active Directory. The tool uses the ActiveDirectory module when it is present, and ADSI when it is not.
- For a list file: a TXT or CSV file that your account can open.

## Steps

### Choose the target type

1. In **Targets**, select a type.

   ![The target types](../images/targets-type-list.png)

2. Enter the value in the box. The tooltip of the box says what the type needs.

### Check computers by name

1. Select **Computer Names or FQDNs**.
2. Enter one or more names, separated by a comma, a space or a new line.
3. Select **Scan (No Change)**.

![Two computer names entered](../images/targets-computer-names.png)

If the box is empty, the tool shows this message and starts no scan.

![The message when no name is entered](../images/targets-no-names.png)

### Use an alternate credential

1. In **Credential**, tick **Use an Alternate Credential**.
2. Select **Set**, and enter the user name and the password of the account. The group shows the user name. Without one it shows "Current Account".
3. Select **Scan (No Change)** or **Repair Ticked Computers**.

The tool keeps the credential in memory only. It writes no password to a file. When you clear the box, the tool forgets the credential. If you tick the box and give no credential, the tool shows a message.

A wrong password on many computers can lock the account. With an alternate credential and more than one computer, the scan first tests the credential on one computer. It tries at most three computers when a computer does not answer. It stops at a refused logon, or when two computers answer "access denied". It does not try a computer that refused the credential again, until you set the credential again.

## Options and settings of this page

| Target | Entry in the box | Notes |
|---|---|---|
| This Computer | None. | Runs the checks on this computer with no WinRM. |
| Computer Names or FQDNs | Names, separated by a comma, a space or a new line. | A single name of this computer also runs with no WinRM. |
| List File (TXT or CSV) | The path of a TXT or CSV file. Select **Browse** to choose it. | A TXT file has one name in each line. A line that starts with `#` is a comment. A CSV file needs a column named DNSHostName, FQDN, ComputerName, Name, Computer or HostName. |
| AD Group (Nested Groups Included) | The name or the distinguished name of the group. | **Include Disabled Computer Accounts** adds the disabled accounts. |
| OU (Distinguished Name) | The distinguished name of the OU, for example `OU=Workstations,DC=contoso,DC=com`. | **Include Child OUs** is on by default. **Include Disabled Computer Accounts** adds the disabled accounts. |

The **Domain Controller or Domain (Optional)** box sets the domain or the domain controller for the group and OU lookups. Leave it empty to use the domain of this computer. The tool saves the value.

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
| Select Set Credential to give the alternate credential, or clear the box. | **Use an Alternate Credential** is ticked with no credential. | Select **Set**, or clear the box. |
| The target source returned no computer. Check the target. | The group, the OU or the file holds no computer. | Check the entry and the **Domain Controller** box. |

## Links

- [Computers](computers.md)
- [Permissions](../reference/permissions.md)
