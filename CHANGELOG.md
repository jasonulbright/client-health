# Changelog

All notable changes to Client Health are documented in this file.

## [Unreleased]

### Added

- Install a missing or broken ConfigMgr client with ccmsetup.exe.
- Add the checks Client Version, Client Database, Client Identity, Stuck BITS Jobs, Windows Update Source and Missing Windows Installer Files, each with a repair.
- Repair a wrong site code, when you set the wanted client site in the Options field Wanted Client Site or with -WantedSiteCode.
- Run the scan of a check again before each of these repairs, and repair only a fault that it finds.
- Keep the settings of the last client installation, and change nothing when one cannot be kept or when a task sequence or an installation runs.
- Get the expected client version, management point and install source from the site. Add the Options fields Client Install Source and Client Version, and the command line parameters -SmsProvider, -SiteCode, -InstallSource, -ManagementPoint and -ClientVersion.

### Fixed

- Write every check name and column title in Title Case.
- Wrap the Description and Repair text of the Checks grid, and use the full width of the window.
- Write the correct singular or plural after a count, for example "1 computer".
- Name the Windows Update column "Update reset". It was "WSUS Cache".
- Name the check "Orphaned Windows Installer files" correctly in the Low disk space text.
- Show one label before a manual fix.
- Make the confirmation window wider, so that the command sfc /scannow does not break across lines.
- Update the guide images, and describe the Options fields and their messages correctly.

## [2026.12.15.0003] - 2026-12-15

## The app starts again, and a guide with images

### Fixed

- Load the shared library at start. In 2026.12.15.0001 and 2026.12.15.0002, `start-clienthealth.ps1` stopped with an error and the window did not open.
- Say that a dry run is running, not a repair, when you close the window during a dry run.
- Describe the filter correctly in its tooltip.

### Added

- Add the guide with images in both themes, and a new README.

## [2026.12.15.0002] - 2026-12-15

## Six new checks for the client

### Added

- Check that the services that the client needs exist, are not disabled and run (Client Services). The repair sets the documented start type and starts the service.
- Check that the administrative shares exist (Admin Share).
- Check that the client is not stuck in provisioning mode (Provisioning Mode). The repair ends the provisioning mode.
- Check that the client has a site code and a management point (Site Assignment).
- Check that the last hardware inventory is not too old (Inventory Age). The repair starts a hardware inventory cycle.
- Check that the DNS name of the computer resolves to an address that the computer owns (DNS Registration).

### Changed

- Update the shared library copy to the version of the suite.

## [2026.12.15.0001] - 2026-12-15

## First release: Client Health with a window

### Added

- Check the Configuration Manager client on one computer or on many computers over WinRM, and repair what a check finds.
- Show the results in a window with a Computers view and a Checks view, a light and a dark theme, and an Options dialog.
- Run 15 checks of the client, Windows and the disk, among them the client service, WMI, Windows Update, Group Policy, the time, the secure channel, a pending restart and the free disk space.
- Run a dry run before a repair. Turn on Enable actions to repair.
- Write each action to an action log with an action ID.
- Run the checks from the command line with Invoke-ClientHealth.ps1.
