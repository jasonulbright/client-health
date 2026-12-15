# Changelog

All notable changes to Client Health are documented in this file.

## [Unreleased]

## [2026.12.15.0001] - 2026-12-15

## First release: Client Health with a window

### Added

- Check the Configuration Manager client on one computer or on many computers over WinRM, and repair what a check finds.
- Show the results in a window with a Computers view and a Checks view, a light and a dark theme, and an Options dialog.
- Run 15 checks of the client, Windows and the disk, among them the client service, WMI, Windows Update, Group Policy, the time, the secure channel, a pending restart and the free disk space.
- Run a dry run before a repair. Turn on Enable actions to repair.
- Write each action to an action log with an action ID.
- Run the checks from the command line with Invoke-ClientHealth.ps1.
