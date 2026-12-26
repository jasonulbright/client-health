# Checks

This page lists the 27 checks. For each check it says what the check looks for, when it reports a problem, what the repair does, and the settings with their defaults.

The id is the name that you give to `-Check`, `-RepairCheck` and `-CheckParameter` on the command line. The column title is the heading in the matrix. A setting changes through `-CheckParameter` on the command line, or when you edit the check file. The window sets only the repair source of the Component Store. The expected values of the client checks also come from Options or from the site. See [Settings](settings.md).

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
| ConfigMgrClient | ConfigMgr Client | `Client` | Yes |
| CcmCache | ConfigMgr Client Cache | `Client Cache` | Yes |
| PolicyPlatform | Microsoft Policy Platform | `MPP` | Yes |
| SiteAssignment | Site Assignment | `Site` | Yes, for a wrong site code |
| ProvisioningMode | Provisioning Mode | `Provisioning` | Yes |
| PendingReboot | Pending Restart | `Pending Restart` | Manual |
| InventoryAge | Inventory Age | `Inventory` | Yes |
| ClientServices | Client Services | `Services` | Yes |
| AdminShare | Administrative Shares | `Admin Share` | Manual |
| ClientVersion | Client Version | `Client Version` | Yes |
| ClientDatabase | Client Database | `Client Database` | Yes |
| ClientIdentity | Client Identity | `Identity` | Yes |
| TimeSync | Time Synchronization | `Time Sync` | Yes |
| SecureChannel | Domain Secure Channel | `Domain Secure Channel` | Yes |
| DnsRegistration | DNS Registration | `DNS` | Manual |
| WmiRepository | WMI Repository | `WMI Repo` | Yes |
| BitsJobs | Stuck BITS Jobs | `BITS Jobs` | Yes |
| UpdateSource | Windows Update Source | `Update Source` | Yes |
| RegistryPol | Group Policy Registry.pol | `Registry.pol` | Yes |
| ComponentStore | Component Store (DISM and SFC) | `Component Store` | Yes |
| MsvcRuntime | Visual C++ Runtimes | `MSVC Runtimes` | Manual |
| UnquotedPath | Unquoted Program Paths (CWE-428) | `Unquoted Paths` | Yes |
| DiskSpace | Low Disk Space | `Disk Space` | Manual |
| OrphanedInstaller | Orphaned Windows Installer Files | `Orphaned Installers` | Yes |
| MissingInstallerFiles | Missing Windows Installer Files | `Installer Cache` | Yes |
| UserProfile | Stale and Orphaned User Profiles | `Stale Profiles` | Yes |
| WindowsUpdateReset | Windows Update Components Reset | `Update Reset` | Yes, on demand |

"Manual" means the tool has no repair. The Fix line of the finding says what to do by hand.

## ConfigMgr Client

- Id: `ConfigMgrClient`.
- Looks for: the SMS Agent Host service (`CcmExec`) is installed, starts automatically and runs, and the class `SMS_Client` in `root\ccm` answers.
- Reports a problem when: the client is not installed, the service does not start automatically or does not run, or the class does not answer.
- Repair: sets the start type to Automatic and starts the service. A missing or broken client is installed with `ccmsetup.exe` (with `/forceinstall` for a broken client). Before `ccmsetup.exe` runs over a client, the repair stops `CcmExec`, and ends its process when it does not stop in 180 seconds. This also applies to the repairs of Client Version and Client Database.
- Settings: `InstallSource` and `ManagementPoint` (from Options or the site), `WantedSiteCode` (from Options), `SetupTimeoutMinutes` (default 45).
- A query that gets no answer is repeated for 2 minutes before the client is called broken. A client that is starting is not installed again.
- A reinstall keeps the assigned site of the client. Without one, it uses the wanted client site, then the site of the last installation, then automatic site assignment.

A reinstall or an upgrade keeps the documented parameters and properties of the last installation, for example `/UsePKICert`, `CCMHOSTNAME` and `SMSCACHESIZE`. When the last installation has a setting that cannot be kept, for example `/regtoken`, a `/config` file other than the one that client push makes or an unknown property, nothing is changed and the result is Repair failed.

The repairs of Client, Site Assignment, Client Version, Client Database and Client Identity can stop `CcmExec`. They change nothing while a task sequence or a software installation runs on the computer. The result is then Repair failed.

Each repair of the checks Client, Site Assignment, Client Version, Client Database, Client Identity, Stuck BITS Jobs, Windows Update Source and Missing Windows Installer Files first runs the scan of that check again. It repairs only when the scan finds a fault that has a repair.

Before `ccmsetup.exe` runs, the repair checks that the file has a valid Microsoft signature. Without it, nothing changes.

For an installation, the tool copies the install source from this computer to a new folder `%windir%\ClientHealthSetup-<random>` on the computer, then removes the copy. Only administrators and SYSTEM can write there. When the copy fails, the computer gets no repair. With a management point, only `ccmsetup.exe` is copied and the computer downloads the other files from the management point.

## ConfigMgr Client Cache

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

## Site Assignment

- Id: `SiteAssignment`.
- Looks for: the assigned site code and the current management point of the client.
- Reports a problem when: the client has no assigned site code, has no current management point, is assigned to another site than the wanted client site, or the assigned site differs from the site of the `SMS_Authority` class.
- Repair: for a wrong site code only: assigns the client with the `SetAssignedSite` method and restarts `CcmExec`. For the other findings, the Fix line names the logs and the steps to check.
- Settings: `WantedSiteCode` (from Options or `-WantedSiteCode`). Without it, no site is wanted. The site code of the SMS Provider does not change the assignment of a client.

## Provisioning Mode

- Id: `ProvisioningMode`.
- Looks for: a client that stays in provisioning mode. The client does not process policy in this mode. See [External references](../external-references.md).
- Reports a problem when: the client is in provisioning mode for more than `MinHours`.
- Repair: calls `SetClientProvisioningMode` with `$false` on `SMS_Client`. It does not change the registry value alone, because that does not take the client out of provisioning mode.
- Settings: `MinHours` (default 4), `RegistryPath` (default `HKLM:\SOFTWARE\Microsoft\CCM\CcmExec`).

## Pending Restart

- Id: `PendingReboot`. Script: `Get-PendingRebootStatus.ps1`.
- Looks for: the signs of a pending restart. They are the Component Based Servicing flags, the Windows Update RebootRequired key, PendingFileRenameOperations, UpdateExeVolatile, a pending computer rename, a pending domain join, and the ConfigMgr method DetermineIfRebootPending.
- Reports a problem when: one sign is set. The result is Restart.
- Repair: none. The Fix line says to restart the computer in a maintenance window.
- Settings: none.

## Inventory Age

- Id: `InventoryAge`.
- Looks for: the date of the last hardware inventory report of the client (`InventoryActionStatus` in `root\ccm\InvAgt`).
- Reports a problem when: the last report is older than `MaxDays`, or the client has none.
- Repair: triggers the hardware inventory schedule with `TriggerSchedule`.
- Settings: `MaxDays` (default 7). Zero checks nothing.

## Client Services

- Id: `ClientServices`.
- Looks for: the Windows services that the ConfigMgr client needs.
- Reports a problem when: a service is missing, is disabled, has the wrong start type, or is stopped though it starts automatically. The check accepts a delayed-start service that is not yet running shortly after a start of the computer.
- Repair: sets the start type and starts the service. It cannot repair a service that is missing.
- Settings: `AutomaticServices` (default `winmgmt,RpcSs,LanmanServer`), `AutomaticOrManualServices` (default `BITS,wuauserv`).

## Administrative Shares

- Id: `AdminShare`.
- Looks for: the shares `ADMIN$` and the share of the system drive. The ConfigMgr client push and many tools need them.
- Reports a problem when: a share is missing. The finding names the registry values `AutoShareServer` and `AutoShareWks` as the cause when they are 0.
- Repair: none. The Fix line names the registry values, the Group Policy setting, a restart, `net share`, and a malware scan. See [External references](../external-references.md).
- Settings: `Shares` (default `ADMIN$,SYSTEMDRIVE`).

## Client Version

- Id: `ClientVersion`.
- Looks for: the version of the client.
- Reports a problem when: the version is older than the wanted version.
- Not run when: the client does not answer, or no wanted version is known.
- Repair: upgrades the client with `ccmsetup.exe`.
- Settings: `ClientVersion`, `InstallSource`, `ManagementPoint` (from Options or the site), `WantedSiteCode` (from Options), `SetupTimeoutMinutes` (default 45).

## Client Database

- Id: `ClientDatabase`.
- Looks for: the database files of the client (`.sdf`), SQL CE errors in `CcmSqlCE.log`, and the database check in `CcmEvalReport.xml`.
- Reports a problem when: a database file is missing or empty, the log has errors, or the database check did not pass.
- Repair: installs the client again with `ccmsetup.exe /forceinstall`. It does this only when a database file is missing or empty, or when a current ccmeval report says that the database check failed. Log errors alone are reported without a repair.
- Settings: `ErrorDays` (default 7), and the settings of the installation.

## Client Identity

- Id: `ClientIdentity`.
- Looks for: the client ID, `SMSCFG.ini` and the certificates of the SMS store. It compares the client IDs of the computers of one scan. With an SMS Provider and a site code, it also reads the records of the site.
- Reports a problem when: the computer has no client ID, SMS certificates or `SMSCFG.ini`, another computer of the scan has the same client ID, or the site has the client ID for another computer, more than one record, or an obsolete record.
- When two computers of one scan have the same client ID, both report it. The site has one record for that ID, with the name of one of the two. That computer gets no repair, because only one of the two must get a new identity.
- Has a repair only when the client has no client ID or SMS certificates, or when the site names another computer for the client ID and that computer answers with the same ID. Records of the site are not proof, so they are reported without a repair. When the client does not answer, the result is Error.
- Repair: stops `CcmExec`, deletes `SMSCFG.ini` and the certificates of the SMS store, and starts `CcmExec`. The client gets a new identity. The site can keep the old record.
- Settings: `SmsProvider`, `SiteCode`.

## Time Synchronization

- Id: `TimeSync`. Script: `Repair-TimeSync.ps1`. The check runs the script in report-only mode.
- Looks for: the time source, the offset against a reference, and the Group Policy settings of the Windows Time service.
- Reports a problem when: the offset is larger than `MaxOffsetSeconds`, or the source or the policy is not right.
- Repair: sets the time source by the role of the computer, restarts the Windows Time service and does a resync. A domain member uses the domain hierarchy (`/syncfromflags:domhier`). A computer that holds the PDC emulator role is changed only when you give `-NtpServer`. A workgroup computer uses manual peers.
- Settings: `MaxOffsetSeconds` (default 2), and the script parameter `NtpServer`.

## Domain Secure Channel

- Id: `SecureChannel`. Script: `Repair-DomainSecureChannel.ps1`.
- Looks for: the secure channel between the computer and its domain, with `nltest /sc_query`, `Test-ComputerSecureChannel` and `nltest /sc_verify`.
- Reports a problem when: a test fails.
- Repair: `nltest /sc_reset`. A restart can be needed after a repair of the secure channel. See [External references](../external-references.md).
- Settings: none.

## DNS Registration

- Id: `DnsRegistration`.
- Looks for: the A record of the computer in DNS.
- Reports a problem when: DNS has no A record for the computer, or the name resolves to an address that the computer does not own.
- Not run when: the computer has no DNS domain, no IPv4 address, or no `Resolve-DnsName`.
- Repair: none. The Fix line says to run `ipconfig /registerdns` (static address) or `ipconfig /renew` (DHCP), to flush the DNS cache, and to look for a stale record.
- Settings: `DnsServer` and `DnsName` (both default empty, which uses the DNS servers and the name of the computer).

## WMI Repository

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

## Component Store (DISM and SFC)

- Id: `ComponentStore`.
- Looks for: corruption in the Windows component store, with `DISM /CheckHealth`. The check runs in `-WhatIf` mode.
- Reports a problem when: the store is flagged as corrupt or repairable.
- Repair: `DISM /RestoreHealth`, then `sfc /scannow`. Give a repair source in the window (see [Checks](../core/checks.md)) or with `-CheckParameter`. A restart can be needed (exit code 3010). See [External references](../external-references.md).
- Settings: `Source` (empty: Windows Update) and `LongCommandMinutes` (default 120), the most minutes that DISM and sfc can run on a target.

## Stuck BITS Jobs

- Id: `BitsJobs`.
- Looks for: BITS jobs of all accounts in the Error or TransientError state.
- Reports a problem when: such a job did not change for `MinAgeHours` hours.
- Repair: cancels these jobs.
- Settings: `MinAgeHours` (default 24).

## Windows Update Source

- Id: `UpdateSource`.
- Looks for: the policy values `WUServer`, `WUStatusServer`, `UseWUServer` and the scan source values. It first asks which authority holds the Windows Update policies.
- Reports a problem when: the values differ from the software update point of the client, or the scan source policy is not complete.
- Not run when: the client does not manage software updates and `UpdateServer` is empty.
- Repair: sets the values, restarts Windows Update, starts a scan and refreshes Group Policy. When a Group Policy sets the wrong values again, the result is Repair failed. Change that Group Policy.
- Settings: `UpdateServer`, `AllowedUpdateHost` (host name patterns, default none) and `RequireHttps` (default false).
- Not run when co-management gives the Windows Update policies to Intune, or an MDM authority sets Windows Update policy. For co-management, the check reads the capabilities in effect from the registry value `CoManagementFlags` in `HKLM\SOFTWARE\Microsoft\CCM`. Bit 16 set means that Intune holds the Windows Update policies. It reads the 64-bit registry, also from a 32-bit PowerShell.
- Not run when the wanted source is not an `http` or `https` address, has a user name, a query or a fragment, or does not agree with `AllowedUpdateHost` or `RequireHttps`.
- With no wanted server, a finding has no repair.

## Visual C++ Runtimes

- Id: `MsvcRuntime`.
- Looks for: the Microsoft Visual C++ runtimes. The check finds several versions of one major version, a version in Programs and Features that differs from the version of the MSI, a broken MSI registration, a missing cached package, and a runtime DLL that is missing or different.
- Reports a problem when: it finds one of these.
- Repair: none. The Fix line says what to do.
- Settings: `IncludeDebug` (default false), `CheckFiles` (default true).

## Unquoted Program Paths (CWE-428)

- Id: `UnquotedPath`. Script: `Find-UnquotedExecutablePath.ps1`.
- Looks for: program paths that have spaces and no quotes (CWE-428), and program paths to files that do not exist. The script looks in services, scheduled tasks, uninstall strings, shell commands, Run keys and Active Setup. When a user can write a file that Windows would run in place of the intended file, that user gets the rights of the process. For a service, these are often the rights of LocalSystem.
- Reports a problem when: it finds such a path. The finding gives the count by severity (Critical, High, Medium, Low, Info).
- Repair: adds quotes around the program path only when the path names an existing file, and only for registry values. It writes each old and new value to a JSON backup first.
- Settings: none in the check.

## Low Disk Space

- Id: `DiskSpace`.
- Looks for: the free space on the drives.
- Reports a problem when: the free space is below `MinFreeGB` or the free percent is below `MinFreePercent`.
- Not run when: both settings are 0.
- Repair: none. The Fix line names the steps to free space, for example Disk Cleanup, Storage Sense, the client cache, stale user profiles and orphaned installer files.
- Settings: `MinFreeGB` (default 40), `MinFreePercent` (default 20), `Drives` (default `System`). A value of 0 turns that limit off.

## Orphaned Windows Installer Files

- Id: `OrphanedInstaller`. Script: `Find-OrphanedInstallerFiles.ps1`.
- Looks for: `.msi` and `.msp` files in `%windir%\Installer` that no installed product or MSP package uses. Windows Installer needs the files that are in use for repair, update and uninstall.
- Reports a problem when: it finds orphans. The finding gives the count and the size.
- Repair: moves the orphans to `%windir%\Logs\WindowsRepair\InstallerOrphans` with a CSV manifest. Only administrators and SYSTEM can write the folder. The repair refuses a folder that is a link. It deletes nothing. It does not move files while an installation runs.
- Settings: `MinimumAgeDays` (default 7, in the script). A file that changed in the last days is not an orphan.

## Missing Windows Installer Files

- Id: `MissingInstallerFiles`.
- Looks for: products and .msp packages whose cached file in `%windir%\Installer` is missing.
- Reports a problem when: a cached package is missing.
- Repair: finds an `.msi` with the same product code and version in the recorded install source, the client cache or `PackageSource`. It uses a folder only when administrators, SYSTEM or TrustedInstaller own it, no other account can write it, and it is not a link. It copies the files to a folder that only administrators can write, checks the signature of the copy, and reinstalls the product from the copy with `REINSTALL=ALL REINSTALLMODE=vomus`. A missing .msp file is not repaired.
- Settings: `PackageSource`, folders on the computer (default none), `MaxCopyMegabytes` (default 2048) and `AllowUnsignedMsi` (default false).
- The repair waits for each installation for `MsiTimeoutMinutes` (default 30). After a timeout it stops and reports. It does not end `msiexec`.

## Stale and Orphaned User Profiles

- Id: `UserProfile`. Script: `Invoke-UserProfileCleanupRemote.ps1`.
- Looks for: user profiles with no use for `Days` days, and profile folders that no account owns.
- Reports a problem when: it finds such profiles. The check uses `Days` = 90.
- Repair: removes the profiles and the orphans (`Remove` = true, `Days` = 90). This deletes user data. A dry run does not remove them. Run a dry run first.
- Settings: `Days` (default 90) and `TimeoutMinutes` (default 60), the most minutes for one remote computer. Change them with `-CheckParameter`.

## Windows Update Components Reset

- Id: `WindowsUpdateReset`. On demand: the check is not ticked by default. When you tick it, a scan shows the plan and the status is Available.
- Repair: resets BITS and Windows Update, renames `catroot2` and `SoftwareDistribution`, then starts an update scan. Start it with `-RepairCheck WindowsUpdateReset` on the command line.
- Settings: none.
