# Changelog

All notable changes to Client Health are documented in this file.

## [Unreleased]

### Added

- Set a repair source for the Component Store check on the main window. Choose an ISO, WIM or ESD file, or a folder, or type a path on the target.
- Copy a source from this computer to each target before the repair, and remove the copy after the run.
- Show a warning when the source image is of another build than the target.

### Changed

- Use the layout of the proof of concept window for the main window: Targets, Credential and Checks on the left, and the actions, the filter, the matrix and the findings on the right.
- Tick and clear checks in the list on the main window. The Checks view and the sidebar are removed.
- Show the progress in the status line, with a Cancel button in the action row.
- Show the messages of the run in a drawer below the findings.
- Check the repair source in the dry run of the Component Store check.

## [2026.12.19.0005] - 2026-12-19

## Labels and report headings use Title Case

### Changed

- Write labels, titles and report headings in Title Case.
- Update the guide images.
- Update the shared library.

## [2026.12.15.0004] - 2026-12-15

## Scan with 27 checks, six of them new

### Added

- Install a missing or broken ConfigMgr client.
- Find an old client version, and upgrade the client.
- Find a damaged client database, and reinstall the client.
- Find a bad or duplicate client identity, and make a new one.
- Find stuck BITS jobs, and cancel them.
- Find a wrong Windows Update source, and correct it.
- Find missing Windows Installer cache files, and repair the products.
- Assign a client with a wrong site code to the wanted site.
- Add the Options fields Client Install Source, Client Version and Wanted Client Site.
- Read the client version, management point and install source from the site.
- Add command line parameters for the site and the expected client values.

### Changed

- Scan again before a client repair, and repair only found faults.
- Keep the settings of the last client installation during a reinstall.
- Stop a client repair while a task sequence or installation runs.
- Update the guide and its images.

### Fixed

- Write check names and column titles in Title Case.
- Wrap long text in the Checks view, and use the full width.
- Write the correct singular or plural after a count.
- Name the Windows Update column "Update Reset" instead of "WSUS Cache".
- Name the orphaned installer files check correctly in the disk space finding.
- Show one label before a manual fix.
- Keep each command on one line in the confirmation window.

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
