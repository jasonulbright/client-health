# Settings

This page lists every setting with its default and where the tool stores it.

## Window settings

| Setting | Default | Where | Stored |
|---|---|---|---|
| Dark theme | On | **Dark Theme** switch, left panel | At each change |
| Computers at the Same Time (`ThrottleLimit`) | 32 | **Checks**, left panel | At each scan |
| Domain Controller or Domain (`Server`) | Empty | **Targets**, left panel | At each scan |
| Site code (`SiteCode`) | Empty | Options dialog | When you select OK |
| SMS Provider (`SMSProvider`) | Empty | Options dialog | When you select OK |
| Client Install Source (`InstallSource`) | Empty | Options dialog | When you select OK |
| Client Version (`ClientVersion`) | Empty | Options dialog | When you select OK |
| Wanted Client Site (`WantedSiteCode`) | Empty | Options dialog | When you select OK |
| Enable Actions | Off | Action row | Never. It is off at each start. |
| Window size and position | Maximized | The window | When you close the tool |

The window stores the first eight settings in `ClientHealth.prefs.json` and the window size and position in `ClientHealth.windowstate.json`. The ticks of the checks and the repair source are not saved. With a site chosen in the AppPackager Suite Launcher, the site code and the SMS Provider go to the settings of that site. Without a site, the environment variables `SUITE_CM_SITECODE` and `SUITE_CM_PROVIDER` fill an empty site code or SMS Provider.

## Check settings

The check settings are in [Reference: checks](checks.md). Only the repair source of the Component Store check is in the window. Change the others in one of two ways.

- On the command line, with `-CheckParameter`, keyed by check id:

  ```powershell
  .\Invoke-ClientHealth.ps1 -ComputerName PC01 -CheckParameter @{ DiskSpace = @{ MinFreeGB = 20 } }
  ```

- In the check file in the `Checks` folder.

| Check id | Setting | Default |
|---|---|---|
| CcmCache | MaxNonPersistentMB | 20480 |
| CcmCache | MinFreePercent | 10 |
| CcmCache | MaxItemCount | 0 (off) |
| PolicyPlatform | SampleClassCount | 5 |
| ProvisioningMode | MinHours | 4 |
| ProvisioningMode | RegistryPath | HKLM:\SOFTWARE\Microsoft\CCM\CcmExec |
| InventoryAge | MaxDays | 7 (0 checks nothing) |
| ClientServices | AutomaticServices | winmgmt,RpcSs,LanmanServer |
| ClientServices | AutomaticOrManualServices | BITS,wuauserv |
| AdminShare | Shares | ADMIN$,SYSTEMDRIVE |
| TimeSync | MaxOffsetSeconds | 2 |
| MsvcRuntime | IncludeDebug | false |
| MsvcRuntime | CheckFiles | true |
| DiskSpace | MinFreeGB | 40 (0 is off) |
| DiskSpace | MinFreePercent | 20 (0 is off) |
| DiskSpace | Drives | System |
| UserProfile | Days | 90 |
| ConfigMgrClient, ClientVersion, ClientDatabase | InstallSource, ManagementPoint | Empty: from Options or the site |
| ConfigMgrClient, ClientVersion, ClientDatabase | WantedSiteCode | Empty: from Options |
| ConfigMgrClient, ClientVersion, ClientDatabase | SetupTimeoutMinutes | 45 |
| SiteAssignment | WantedSiteCode | Empty: from Options |
| ClientVersion | ClientVersion | Empty: from Options or the site |
| ClientDatabase | ErrorDays | 7 |
| ClientIdentity | SmsProvider, SiteCode | Empty: from Options |
| BitsJobs | MinAgeHours | 24 |
| UpdateSource | UpdateServer | Empty |
| UpdateSource | AllowedUpdateHost | None: every host |
| UpdateSource | RequireHttps | false |
| ComponentStore | Source | Empty: Windows Update |
| ComponentStore | LongCommandMinutes | 120 |
| UserProfile | TimeoutMinutes (one remote computer) | 60 |
| MissingInstallerFiles | PackageSource | None |
| MissingInstallerFiles | MsiTimeoutMinutes | 30 |
| MissingInstallerFiles | MaxCopyMegabytes | 2048 |
| MissingInstallerFiles | AllowUnsignedMsi | false |

## Environment variables

| Variable | Use |
|---|---|
| SUITE_CM_SITECODE | Fills the site code when it is empty and no site is chosen. |
| SUITE_CM_PROVIDER | Fills the SMS Provider when it is empty and no site is chosen. |

## Links

- [Files and logs](files-and-logs.md)
- [Options dialog](../core/options.md)
