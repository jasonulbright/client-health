# Changelog

All notable changes to Client Health are documented in this file.

## [Unreleased]

### Fixed

- Never remove or change the capture lock of another owner.
- Stop a guide capture that loses its lock, and keep other files.
- Clean up without an error when the capture lock file is removed.
- Keep test run output out of the work tree and the guard tests.

## [2026.12.26.0010] - 2026-12-26

## 1 fix

### Fixed

- Tell the user to restart after a site code is saved.

### Changed

- Make the guide text agree with the current window, checks and repairs.

## [2026.12.26.0009] - 2026-12-26

## 6 fixes from lab proofs of the client upgrade, the duplicate client ID and the Intune update source

### Fixed

- Leave the Windows Update source alone when co-management gives the Windows Update policies to Intune. The check read the capabilities from a policy class that does not have them, so it reported a fault and the repair set the WSUS values.
- Run the repairs that can stop the client on a computer with no logged on user. The client gives no list of programs there, and the repair ended with "the client did not say whether it installs software".
- Use the 64-bit registry for the co-management capabilities and the MDM policy when the script runs in a 32-bit PowerShell. The check found no value there, and the repair could set the WSUS values of a client that Intune holds.
- Report both computers of one scan that have the same client ID. The computer whose name the site has for that client ID was Healthy.
- Give the check after a repair on the command line the expected values of the site. The Client Version check said "No wanted version" after an upgrade.
- Split a list of checks such as `-Check A,B` in a dry run with `-WhatIf`.

## [2026.12.24.0008] - 2026-12-24

## 25 security and hardening fixes in repairs, exports and the orphan cleanup

### Changed

- Copy the repair source to an administrator-only folder, check its signature there, and install from the copy.
- Refuse a repair source folder that users can write, or that is a link.
- Set the orphan folder access list to administrators every time, and refuse a link.
- Move orphaned installer files to a folder below the Windows folder by default.
- Check that ccmsetup.exe has a valid Microsoft signature before it runs, and change nothing when it has none.
- Test the alternate credential on one computer before the scan sends it to all, to avoid a lockout.
- Keep number text such as -5 in a CSV cell without a quote.
- Replace the CSV report file in one step, so an interrupted export keeps the old file.
- Do not send a credential again to a computer that refused it.
- Stop a repair command that does not end in its time limit.
- Add the setting LongCommandMinutes to the Component Store repair, for DISM and sfc.
- Stop a remote profile cleanup that runs longer than TimeoutMinutes on one computer.
- End a WinRM connection that does not open in 30 seconds.
- Refuse a wanted update source that is not an http or https address. Add AllowedUpdateHost and RequireHttps.
- Put a quote before CSV text that starts with =, +, - or @.
- Quote the arguments of the STA restart correctly. Write the action log with shared access.
- Wait for the running work before the window closes, so that the install source copies are removed.
- Stop copying the install source to more computers when you cancel.
- Look up each computer once, not once per row, in the matrix and in the repair list.
- Put a quote before formula text in the orphan manifest. Numbers stay numbers.
- Write the orphan manifest through a temporary file, so a stop keeps the old rows.
- Stop the move when the orphan manifest of an earlier run cannot be read.
- Let one run at a time move files to an orphan folder.

### Fixed

- Keep a lone minus or plus sign in a CSV cell without a quote.
- Show only the write error when a CSV export path has an illegal character.

## [2026.12.23.0007] - 2026-12-23

## 8 defects fixed in the scan window and the dry run

### Fixed

- Show the Connection column again, and count a computer that does not answer as a finding.
- Count a computer where the account is not an administrator as a finding.
- Remove the Result column, because the check columns show the result.
- Start a scan when you press Enter.
- Ask for a confirmation before a dry run, as before a repair.
- Check the copied repair source in a dry run, which copies nothing.
- Use the names of -ComputerName when Windows PowerShell 5.1 gets no input.
- Correct the text of the Options dialog and of the Component Store check.

## [2026.12.21.0006] - 2026-12-21

## One window holds the targets, 27 checks and the findings

### Added

- Add a repair source field for the Component Store check.
- Choose an ISO, WIM or ESD file, a folder, or a path on the target.
- Copy the source to each target before the repair, and remove it after.
- Warn when the source image is of another build than the target.

### Changed

- Move the main window to the layout of the proof of concept.
- Tick and clear checks in the list on the main window.
- Remove the Checks view and the sidebar.
- Show the progress in the status line, with a Cancel button.
- Show the run messages in a drawer below the findings.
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
