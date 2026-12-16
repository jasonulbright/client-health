# Checks

This page lists the 21 checks. For each check it says what the check looks for, when it reports a problem, what the repair does, and the settings with their defaults.

The id is the name that you give to `-Check`, `-RepairCheck` and `-CheckParameter` on the command line. The column title is the heading in the matrix. A setting changes only through `-CheckParameter` on the command line, or when you edit the check file. See [Settings](settings.md).

## Check files

A check is a file in the `Checks` folder of the tool. The file name starts with a number that sets the order of the columns. There are three file types.

| File | Use |
|---|---|
| `<name>.check.ps1` | A definition with a Test script block and a Repair script block. |
| `<name>.psd1` | A definition that names a script, with its check parameters and repair parameters. |
| `<name>.ps1` | A script that follows the common repair script contract. The tool reads it to make the definition. |

## Summary

| Id | Check | Column title | Repair |
|---|---|---|---|
| ConfigMgrClient | ConfigMgr client service | `Client service` | Yes |
| CcmCache | ConfigMgr client cache | `Client cache` | Yes |
| PolicyPlatform | Microsoft Policy Platform | `MPP` | Yes |
| SiteAssignment | Site assignment | `Site` | Manual |
| ProvisioningMode | Provisioning mode | `Provisioning` | Yes |
| PendingReboot | Pending restart | `Pending restart` | Manual |
| InventoryAge | Inventory age | `Inventory` | Yes |
| ClientServices | Client services | `Services` | Yes |
| AdminShare | Administrative shares | `Admin share` | Manual |
| TimeSync | Time synchronization | `Time sync` | Yes |
| SecureChannel | Domain secure channel | `Domain secure channel` | Yes |
| DnsRegistration | DNS registration | `DNS` | Manual |
| WmiRepository | WMI repository | `WMI repo` | Yes |
| RegistryPol | Group Policy Registry.pol | `Registry.pol` | Yes |
| ComponentStore | Component store (DISM and SFC) | `Component store` | Yes |
| MsvcRuntime | Visual C++ runtimes | `MSVC runtimes` | Manual |
| UnquotedPath | Unquoted program paths (CWE-428) | `Unquoted paths` | Yes |
| DiskSpace | Low disk space | `Disk space` | Manual |
| OrphanedInstaller | Orphaned Windows Installer files | `Orphaned installers` | Yes |
| UserProfile | Stale and orphaned user profiles | `Stale profiles` | Yes |
| WindowsUpdateReset | Windows Update components reset | `Update reset` | Yes, on demand |

"Manual" means the tool has no repair. The Fix line of the finding says what to do by hand.

## ConfigMgr client service

- Id: `ConfigMgrClient`.
- Looks for: the SMS Agent Host service (`CcmExec`) is installed, starts automatically, and runs.
- Reports a problem when: the service does not start automatically, or does not run.
- Not run when: the service is not installed.
- Repair: sets the start type to Automatic and starts the service.
- Settings: none.

## ConfigMgr client cache

- Id: `CcmCache`.
- Looks for: the content in the client cache, through the cache API of the ConfigMgr client.
- Reports a problem when: the content that can be removed is larger than `MaxNonPersistentMB`, the free part of the client cache size is below `MinFreePercent` percent, or the number of items that can be removed is above `MaxItemCount`.
- Repair: deletes the cache items that are not marked "Persist content in the client cache", through the cache API. Items that are in use stay. Microsoft says not to delete files from the cache folder by hand. The repair uses the supported method. See [External references](../external-references.md).
- Settings: `MaxNonPersistentMB` (default 20480), `MinFreePercent` (default 10), `MaxItemCount` (default 0, which turns the limit off).

## Microsoft Policy Platform

- Id: `PolicyPlatform`.
- Looks for: the product registration and version, the cached installer, the install folder, the services, the WMI namespace `root\Microsoft\PolicyPlatform` and its classes. The ConfigMgr client needs the Microsoft Policy Platform for compliance settings.
- Reports a problem when: a part is missing or broken.
- Repair: repairs the product with Windows Installer, then compiles `ExtendedStatus.mof`. When the computer has no repair source, the finding says so. The Fix line then says to repair or reinstall the ConfigMgr client.
- Settings: `SampleClassCount` (default 5), the number of classes that the check tests.

## Site assignment

- Id: `SiteAssignment`.
- Looks for: the assigned site code and the current management point of the client.
- Reports a problem when: the client has no assigned site code, has no current management point, or the assigned site differs from the site of the `SMS_Authority` class.
- Repair: none. The Fix line names the logs and the steps to check, for example `LocationServices.log`, `ClientIDManagerStartup.log`, the boundary group and `SetAssignedSite`.
- Settings: none.

## Provisioning mode

- Id: `ProvisioningMode`.
- Looks for: a client that stays in provisioning mode. The client does not process policy in this mode. See [External references](../external-references.md).
- Reports a problem when: the client is in provisioning mode for more than `MinHours`.
- Repair: calls `SetClientProvisioningMode` with `$false` on `SMS_Client`. It does not change the registry value alone, because that does not take the client out of provisioning mode.
- Settings: `MinHours` (default 4), `RegistryPath` (default `HKLM:\SOFTWARE\Microsoft\CCM\CcmExec`).

## Pending restart

- Id: `PendingReboot`. Script: `Get-PendingRebootStatus.ps1`.
- Looks for: the signs of a pending restart. They are the Component Based Servicing flags, the Windows Update RebootRequired key, PendingFileRenameOperations, UpdateExeVolatile, a pending computer rename, a pending domain join, and the ConfigMgr method DetermineIfRebootPending.
- Reports a problem when: one sign is set. The result is Restart.
- Repair: none. The Fix line says to restart the computer in a maintenance window.
- Settings: none.

## Inventory age

- Id: `InventoryAge`.
- Looks for: the date of the last hardware inventory report of the client (`InventoryActionStatus` in `root\ccm\InvAgt`).
- Reports a problem when: the last report is older than `MaxDays`, or the client has none.
- Repair: triggers the hardware inventory schedule with `TriggerSchedule`.
- Settings: `MaxDays` (default 7). Zero checks nothing.

## Client services

- Id: `ClientServices`.
- Looks for: the Windows services that the ConfigMgr client needs.
- Reports a problem when: a service is missing, is disabled, has the wrong start type, or is stopped though it starts automatically. The check accepts a delayed-start service that is not yet running shortly after a start of the computer.
- Repair: sets the start type and starts the service. It cannot repair a service that is missing.
- Settings: `AutomaticServices` (default `winmgmt,RpcSs,LanmanServer`), `AutomaticOrManualServices` (default `BITS,wuauserv`).

## Administrative shares

- Id: `AdminShare`.
- Looks for: the shares `ADMIN$` and the share of the system drive. The ConfigMgr client push and many tools need them.
- Reports a problem when: a share is missing. The finding names the registry values `AutoShareServer` and `AutoShareWks` as the cause when they are 0.
- Repair: none. The Fix line names the registry values, the Group Policy setting, a restart, `net share`, and a malware scan. See [External references](../external-references.md).
- Settings: `Shares` (default `ADMIN$,SYSTEMDRIVE`).

## Time synchronization

- Id: `TimeSync`. Script: `Repair-TimeSync.ps1`. The check runs the script in report-only mode.
- Looks for: the time source, the offset against a reference, and the Group Policy settings of the Windows Time service.
- Reports a problem when: the offset is larger than `MaxOffsetSeconds`, or the source or the policy is not right.
- Repair: sets the time source by the role of the computer, restarts the Windows Time service and does a resync. A domain member uses the domain hierarchy (`/syncfromflags:domhier`). A computer that holds the PDC emulator role is changed only when you give `-NtpServer`. A workgroup computer uses manual peers.
- Settings: `MaxOffsetSeconds` (default 2), and the script parameter `NtpServer`.

## Domain secure channel

- Id: `SecureChannel`. Script: `Repair-DomainSecureChannel.ps1`.
- Looks for: the secure channel between the computer and its domain, with `nltest /sc_query`, `Test-ComputerSecureChannel` and `nltest /sc_verify`.
- Reports a problem when: a test fails.
- Repair: `nltest /sc_reset`. A restart can be needed after a repair of the secure channel. See [External references](../external-references.md).
- Settings: none.

## DNS registration

- Id: `DnsRegistration`.
- Looks for: the A record of the computer in DNS.
- Reports a problem when: DNS has no A record for the computer, or the name resolves to an address that the computer does not own.
- Not run when: the computer has no DNS domain, no IPv4 address, or no `Resolve-DnsName`.
- Repair: none. The Fix line says to run `ipconfig /registerdns` (static address) or `ipconfig /renew` (DHCP), to flush the DNS cache, and to look for a stale record.
- Settings: `DnsServer` and `DnsName` (both default empty, which uses the DNS servers and the name of the computer).

## WMI repository

- Id: `WmiRepository`. Script: `Repair-WmiRepository.ps1`.
- Looks for: the consistency of the WMI repository, with `winmgmt /verifyrepository` and test queries (`Win32_OperatingSystem`, `StdRegProv`, `SMS_Client`).
- Reports a problem when: the verification or a query fails.
- Repair: makes a backup, then salvages the repository. Microsoft says not to delete the repository as a first step. See [External references](../external-references.md). The script also has the switches `RecompileMofs`, `AllowReset` and `RepairConfigMgrClient`. The check does not set them.
- Settings: none in the check.

## Group Policy Registry.pol

- Id: `RegistryPol`.
- Looks for: a corrupt `Registry.pol` file. The check reads the file, tests each entry, and looks for the event 1096.
- Reports a problem when: the file or an entry is corrupt.
- Repair: backs up the file, deletes it, runs `gpupdate /force`, and starts the ConfigMgr policy and scan cycles. It restores the backup when the new file is corrupt. A rebuild loses the settings of the local Group Policy that are not in a domain policy.
- Settings: none.

## Component store (DISM and SFC)

- Id: `ComponentStore`.
- Looks for: corruption in the Windows component store, with `DISM /CheckHealth`. The check runs in `-WhatIf` mode.
- Reports a problem when: the store is flagged as corrupt or repairable.
- Repair: `DISM /RestoreHealth`, then `sfc /scannow`. Give a repair source with `-CheckParameter`. A restart can be needed (exit code 3010). See [External references](../external-references.md).
- Settings: the source, through `-CheckParameter`.

## Visual C++ runtimes

- Id: `MsvcRuntime`.
- Looks for: the Microsoft Visual C++ runtimes. The check finds several versions of one major version, a version in Programs and Features that differs from the version of the MSI, a broken MSI registration, a missing cached package, and a runtime DLL that is missing or different.
- Reports a problem when: it finds one of these.
- Repair: none. The Fix line says what to do.
- Settings: `IncludeDebug` (default false), `CheckFiles` (default true).

## Unquoted program paths (CWE-428)

- Id: `UnquotedPath`. Script: `Find-UnquotedExecutablePath.ps1`.
- Looks for: program paths that have spaces and no quotes (CWE-428), and program paths to files that do not exist. The script looks in services, scheduled tasks, uninstall strings, shell commands, Run keys and Active Setup. When a user can write a file that Windows would run in place of the intended file, that user gets the rights of the process. For a service, these are often the rights of LocalSystem.
- Reports a problem when: it finds such a path. The finding gives the count by severity (Critical, High, Medium, Low, Info).
- Repair: adds quotes around the program path only when the path names an existing file, and only for registry values. It writes each old and new value to a JSON backup first.
- Settings: none in the check.

## Low disk space

- Id: `DiskSpace`.
- Looks for: the free space on the drives.
- Reports a problem when: the free space is below `MinFreeGB` or the free percent is below `MinFreePercent`.
- Not run when: both settings are 0.
- Repair: none. The Fix line names the steps to free space, for example Disk Cleanup, Storage Sense, the client cache, stale user profiles and orphaned installer files.
- Settings: `MinFreeGB` (default 40), `MinFreePercent` (default 20), `Drives` (default `System`). A value of 0 turns that limit off.

## Orphaned Windows Installer files

- Id: `OrphanedInstaller`. Script: `Find-OrphanedInstallerFiles.ps1`.
- Looks for: `.msi` and `.msp` files in `%windir%\Installer` that no installed product or MSP package uses. Windows Installer needs the files that are in use for repair, update and uninstall.
- Reports a problem when: it finds orphans. The finding gives the count and the size.
- Repair: moves the orphans to `C:\WindowsRepair\InstallerOrphans` with a CSV manifest. It deletes nothing. It does not move files while an installation runs.
- Settings: `MinimumAgeDays` (default 7, in the script). A file that changed in the last days is not an orphan.

## Stale and orphaned user profiles

- Id: `UserProfile`. Script: `Invoke-UserProfileCleanupRemote.ps1`.
- Looks for: user profiles with no use for `Days` days, and profile folders that no account owns.
- Reports a problem when: it finds such profiles. The check uses `Days` = 90.
- Repair: removes the profiles and the orphans (`Remove` = true, `Days` = 90). This deletes user data. A dry run does not remove them. Run a dry run first.
- Settings: `Days` (default 90). Change it with `-CheckParameter`.

## Windows Update components reset

- Id: `WindowsUpdateReset`. On demand: the check is not ticked by default. When you tick it, a scan shows the plan and the status is Available.
- Repair: resets BITS and Windows Update, renames `catroot2` and `SoftwareDistribution`, then starts an update scan. Start it with `-RepairCheck WindowsUpdateReset` on the command line.
- Settings: none.
