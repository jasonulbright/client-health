# Command line

`Invoke-ClientHealth.ps1` runs the same checks and repairs as the window, from a console, a script, or a ConfigMgr script or package.

## What it does

The script runs the checks in check mode on the computers that you name, writes a report and returns one row for each computer and check. It repairs only when you add `-Repair` or `-Grid`. After a repair it runs the checks again on the repaired computers, so the report shows the state after the repair.

## When to use it

Use it to check many computers on a schedule, to use the result in another script, or to check the computer that runs it under SYSTEM.

## Requirements

- Windows PowerShell 5.1 or PowerShell 7.
- WinRM access and local administrator rights on the target computers.

## Steps

### Check computers

```powershell
.\Invoke-ClientHealth.ps1 -ComputerName PC01,pc02.contoso.com
```

You can name the computers in a list file, a group or an OU. You can give more than one source. The tool adds the names together.

```powershell
.\Invoke-ClientHealth.ps1 -ComputerListPath .\computers.txt
.\Invoke-ClientHealth.ps1 -ADGroup 'Pilot Devices' -PromptCredential
.\Invoke-ClientHealth.ps1 -SearchBase 'OU=Workstations,DC=contoso,DC=com' -SearchScope OneLevel
```

### Choose the checks

```powershell
.\Invoke-ClientHealth.ps1 -ListChecks
.\Invoke-ClientHealth.ps1 -ComputerName PC01 -Check DiskSpace,PendingReboot
.\Invoke-ClientHealth.ps1 -ComputerName PC01 -CheckParameter @{ UserProfile = @{ Days = 180 } }
```

### Repair

```powershell
.\Invoke-ClientHealth.ps1 -ComputerName PC01 -Repair -RepairCheck CcmCache -WhatIf
.\Invoke-ClientHealth.ps1 -ComputerName PC01 -Repair -RepairCheck CcmCache
```

`-WhatIf` is the dry run. Without `-WhatIf`, the script asks for a confirmation for each check. `-Confirm:$false` skips the question. A run with no console, for example under SYSTEM, asks no question. `-Grid` shows the rows in Out-GridView so that you select the rows to repair.

### Check this computer under SYSTEM

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\Invoke-ClientHealth.ps1
```

With no target, the script checks the computer that runs it, with no WinRM. The report goes to `%windir%\Logs\WindowsRepair\ClientHealth`. The exit code is the most severe result.

### Open the window

`-Gui` opens the window with the targets of the command.

## Options and settings of this page

| Parameter | Use |
|---|---|
| `-ComputerName` | Names, FQDNs or IP addresses. Takes pipeline input. The aliases are Name, DNSHostName and CN. |
| `-ComputerListPath` | A TXT file (one name in each line, `#` starts a comment) or a CSV file with a DNSHostName, FQDN, ComputerName, Name, Computer or HostName column. |
| `-ADGroup` | A group name, sAMAccountName or distinguished name. Nested groups are included. |
| `-SearchBase`, `-SearchScope` | An OU. `Subtree` (default) includes the child OUs. `OneLevel` does not. |
| `-Server` | The domain or the domain controller for the AD search. |
| `-IncludeDisabled` | Adds disabled computer accounts. |
| `-ADMethod` | `Auto` (default), `Module` or `Adsi`. |
| `-Credential`, `-PromptCredential` | An alternate credential for WinRM and the AD search. |
| `-Check` | Check ids. Wildcards are allowed. `All` adds the on-demand checks. |
| `-IncludeOnDemand` | Also runs the on-demand checks. |
| `-ListChecks` | Lists the checks and stops. |
| `-CheckParameter` | A hashtable, keyed by check id, with settings for a check. |
| `-SmsProvider`, `-SiteCode` | The SMS Provider and the site code. The client checks then read the client version, the management point and the install source from the site. |
| `-WantedSiteCode` | The site that the clients must have. Without it, no client is assigned to another site. |
| `-InstallSource`, `-ManagementPoint`, `-ClientVersion` | Expected values that replace the values of the site. |
| `-ThrottleLimit` | Computers at the same time, 1 to 256. The default is 32. |
| `-Repair`, `-RepairCheck` | Repair the rows that have an automatic repair, or only the checks that `-RepairCheck` names. A row of an on-demand check needs its exact id in `-RepairCheck`. |
| `-Grid` | Choose the rows to repair in Out-GridView. |
| `-ReportPath`, `-ReportFormat`, `-NoReport` | The report. The formats are Csv, Html and Json. The default is Csv and Html. |
| `-PassThru` | Writes the rows to the pipeline. |
| `-WhatIf`, `-Confirm` | The dry run and the confirmation. The confirm impact is High. |

### Exit codes

| Code | Meaning |
|---|---|
| 0 | Healthy |
| 1 | Issue found |
| 2 | Error |
| 3 | Not run |
| 4 | Unreachable |
| 3010 | Restart required |

With more than one row, the exit code is the most severe code, in this order: 2, 4, 3, 1, 3010, 0. An on-demand row has the exit code 0. The script returns 3 and writes a warning when a target source returns no computer, or when no check is selected.

With `-Credential` and more than one computer, the script tests the credential on one computer first and stops at a refused logon. See [Targets](targets.md).

## Limits

- The command line has no Enable Actions switch. `-Repair` is the switch.
- The command line does not write an action log. Use the window for the action log.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Exit code 3 and a warning | The group, the OU or the file returned no computer, or no check matched. | Check the entry and run `-ListChecks`. |
| Exit code 4 | WinRM did not answer on a computer. | See [Troubleshooting](../troubleshooting.md). |

## Links

- [Reference: status values](../reference/status-values.md)
- [Reference: checks](../reference/checks.md)
