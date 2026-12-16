# Error messages

This page lists the messages of the window with their cause and fix. The window shows a fixed text. The reason of a failure goes to the log file. Select **Open Log File** to see it.

## Targets

| Message (title) | Cause | Fix |
|---|---|---|
| Enter one or more computer names. (Targets) | The target type is Computer Names and the box is empty. | Enter at least one name. |
| Select a list file that exists. | The list file path is empty or the file is missing. | Select **Browse** and choose the file. |
| Enter the name or the distinguished name of the AD group. | The AD Group box is empty. | Enter the group. |
| Enter the distinguished name of the OU, for example OU=Workstations,DC=contoso,DC=com. | The OU box is empty. | Enter the distinguished name of the OU. |
| Select Set Credential to give the alternate credential, or clear the box. | **Alternate Credential** is ticked and no credential is set. | Select **Set Credential**, or clear the box. |
| The target source returned no computer. Check the target. | The file, the group or the OU holds no computer. | Check the entry and the **Domain Controller** box. |

## Checks

| Message (title) | Cause | Fix |
|---|---|---|
| Tick one or more checks in the Checks panel. (Checks) | No check is ticked. | Tick at least one check on the Checks view. |

## Scan and repair

| Message (title) | Cause | Fix |
|---|---|---|
| The run stopped. The log file has the reason. (Scan, Repair Failed) | The work failed before it ended. | Select **Open Log File** and look at the last lines. |
| WinRM did not answer. The log file has the reason. (a matrix row) | The computer did not answer over WinRM. | See [Troubleshooting](../troubleshooting.md). |
| The account is not an administrator on this computer. Most checks return NotRun. (a matrix row) | The account has no local administrator rights. | Use an account with these rights. |
| The action log could not be written. The log file has the reason. | The tool cannot write `ClientHealth-actions.log`. | Make the folder writable. See [Files and logs](files-and-logs.md). |

## Export and options

| Message (title) | Cause | Fix |
|---|---|---|
| The report was not written. Check the folder and the file name. The log file has the reason. (Export) | The tool cannot write the file. | Choose a folder that your account can write to. |
| The site code has three letters or digits. (Client Health) | The site code is not valid. | Enter three letters or digits. |
| The SMS Provider is a computer name or a fully qualified domain name. (Client Health) | The SMS Provider is not valid. | Enter a name. |
| The client version has four numbers, for example 5.00.9999.1000. (Client Health) | The client version is not valid. | Enter four numbers, or clear the field. |
| The wanted client site has three letters or digits. (Client Health) | The wanted client site is not valid. | Enter three letters or digits, or clear the field. |
| The log file cannot be opened with the default program of Windows. (log) | No program opens `.log` files. | Open the file in a text editor. |

## Links

- [Troubleshooting](../troubleshooting.md)
- [Files and logs](files-and-logs.md)
