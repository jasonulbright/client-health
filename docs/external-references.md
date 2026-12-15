# External references

These Microsoft pages describe the parts of Configuration Manager and Windows that Client Health checks and repairs.

## ConfigMgr client

- [Configure the content cache for Configuration Manager clients](https://learn.microsoft.com/intune/configmgr/core/clients/manage/configure-client-cache): the client cache, its size and why you do not delete files from the cache folder by hand. Used by the check ConfigMgr client cache.
- [About client settings in Configuration Manager](https://learn.microsoft.com/intune/configmgr/core/clients/deploy/about-client-settings): the client cache settings and the hardware inventory settings.
- [Provisioning mode](https://learn.microsoft.com/intune/configmgr/osd/understand/provisioning-mode): what provisioning mode is, the timeout, and `SetClientProvisioningMode`. Used by the check Provisioning Mode.
- [Prerequisites for deploying clients to Windows computers](https://learn.microsoft.com/intune/configmgr/core/clients/deploy/prerequisites-for-deploying-clients-to-windows-computers): the Microsoft Policy Platform and the Visual C++ runtime that the client installs.
- [TriggerSchedule method in class SMS_Client](https://learn.microsoft.com/intune/configmgr/develop/reference/core/clients/client-classes/triggerschedule-method-in-class-sms_client): the schedule ids, for example hardware inventory. Used by the repair of Inventory Age.
- [InventoryActionStatus client WMI class](https://learn.microsoft.com/intune/configmgr/develop/reference/core/clients/client-classes/inventoryactionstatus-client-wmi-class): the date of the last inventory report. Used by the check Inventory Age.
- [SMS_Client client WMI class](https://learn.microsoft.com/intune/configmgr/develop/reference/core/clients/client-classes/sms_client-client-wmi-class): the methods of the client, for example `GetAssignedSite` and `SetAssignedSite`.

## Windows

- [Repair a Windows image](https://learn.microsoft.com/windows-hardware/manufacture/desktop/repair-a-windows-image): `DISM /CheckHealth` and `DISM /RestoreHealth`. Used by the check Component store.
- [winmgmt](https://learn.microsoft.com/windows/win32/wmisdk/winmgmt): `/verifyrepository` and `/salvagerepository`. Used by the check WMI repository.
- [Windows Time service tools and settings](https://learn.microsoft.com/windows-server/networking/windows-time-service/windows-time-service-tools-and-settings): `w32tm` and `/syncfromflags`. Used by the check Time synchronization.
- [Test-ComputerSecureChannel](https://learn.microsoft.com/powershell/module/microsoft.powershell.management/test-computersecurechannel?view=powershell-5.1): the test and the repair of the secure channel. Used by the check Domain secure channel.
- [Active Directory has a newer password value than the client device](https://learn.microsoft.com/troubleshoot/windows-server/windows-security/active-directory-has-newer-password-value-than-client-device): `nltest /sc_reset`.
- [Overview of problems that may occur when administrative shares are missing](https://learn.microsoft.com/troubleshoot/windows-server/networking/problems-administrative-shares-missing): the `AutoShareServer` and `AutoShareWks` values. Used by the check Administrative Shares.
- [gpupdate](https://learn.microsoft.com/windows-server/administration/windows-commands/gpupdate): `/force`. Used by the repair of Group Policy Registry.pol.

## PowerShell remoting

- [about_Remote_Troubleshooting](https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_remote_troubleshooting): how to turn on remoting on one computer or on many, and the common errors.
