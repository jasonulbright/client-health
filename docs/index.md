# Client Health documentation

Client Health checks the ConfigMgr client, and the Windows parts that it needs, on one computer or on many computers. It has 27 checks. A scan runs 26 of them by default. It reaches other computers over WinRM and shows the result as a matrix: one row for each computer and one column for each ticked check. The scan only reads. A repair changes a computer only when **Enable Actions** is on, after a confirmation. This page links every page of the documentation.

## Start

- [Getting started](getting-started.md): install, check the first computers, review the result.

## Core

- [Targets](core/targets.md): the target types, the names, a list file, a group, an OU and the alternate credential.
- [Computers](core/computers.md): the window, the scan, the matrix, the filter, the log drawer and the result of a computer that does not answer.
- [Checks](core/checks.md): choose the checks, set the number of computers at the same time, reload the check files, set the repair source.
- [Repair](core/repair.md): Enable Actions, the dry run, the confirmation, the result notice and the action log.
- [Export](core/export.md): Export Report, with the CSV files and the HTML report.
- [Options dialog](core/options.md): the site connection, the expected client values and About.
- [Command line](core/command-line.md): `Invoke-ClientHealth.ps1`, its parameters, its exit codes and the SYSTEM use.

## Reference

- [Checks](reference/checks.md): the 27 checks with what each looks for, its repair and its settings.
- [Status values](reference/status-values.md): the statuses, the matrix text and the exit codes.
- [Settings](reference/settings.md): every setting with its default and where it is stored.
- [Files and logs](reference/files-and-logs.md): every folder and file that the tool writes, and the fields of the action log.
- [Permissions](reference/permissions.md): the rights that each part needs.
- [Error messages](reference/error-messages.md): message, cause and fix.

## External references

- [External references](external-references.md): Microsoft Learn pages for the parts that the checks cover.

## Troubleshooting

- [Troubleshooting](troubleshooting.md): the most common problems with cause and fix.

## Retake the captures

The images in `docs/images` come from one command. Run it on a computer with PowerShell remoting to a lab workstation. The lab workstation needs an interactive session of the lab account. The account needs administrator rights on the lab workstation and on the second computer that the capture scans. The command copies the tool there, runs the steps in that session through a scheduled task, and copies the images back. It replaces only the images that are already in `docs/images`. To also add a new image, add `-AddNew`. It stops and replaces no image when a step fails, when an image of the guide is missing, or when the run does not finish in `-Minutes` minutes (default 20). One capture runs at a time on a lab workstation: the command takes the lock file `C:\guide\capture.lock` and waits while another capture holds it (`-LockWaitMinutes`, default 90). It never renames, removes or changes the lock of another owner, whatever its age. Remove a lock that was left behind by hand, only when you know that the run ended. It works in its own folder `C:\guide\client-health` and its own scheduled task. At the end, it removes the scheduled task, its folder and the lock. It never removes `C:\guide`.

```powershell
.\tools\guide-capture\Invoke-GuideCapture.ps1 -CredentialScript <credential script> -Target <lab workstation> -LogonUser <domain\account> -SmsProvider <SMS Provider> -SiteCode <site code> -Device <workstation> -SecondDevice <server>
```

The credential script sets `$LabCredential`. Keep it outside the repository. `-Device` and `-SecondDevice` are the two computers that the capture scans. `-UnreachableDevice` names a computer that does not exist, for the image of a computer that does not answer. The default is `no-such-device`. The steps are in `tools/guide-capture/steps-guide.ps1`.

The capture only scans and does dry runs. It turns on **Enable Actions** for the images of the repair, but it chooses **Dry Run** or **Cancel** in the confirmation. It never chooses **Run**, so it repairs no computer.

Every image that `README.md` shows is a file of `docs/images`. A README image that is only a copy of a capture image goes in `tools/guide-capture/readme-images.json` (README path to `docs/images` file). After a capture, run `tools/guide-capture/Sync-ReadmeImages.ps1` to copy the images over the README copies. `Tests/Readme.Images.Guard.Tests.ps1` checks that every README image is current.

The capture maximizes the main window on the 1080p session of the lab account (the design size) and takes the images in both themes. It is also the check run: it samples the text color of blue buttons from the screen, and it prints one verdict line, `Capture verdict: PASS. Images produced N, probe samples M, warnings W, errors 0.` A full run writes `tools/guide-capture/produced-images.json`. `Tests/GuideImages.Guard.Tests.ps1` fails for a guide image that no capture run produced.

The window log shows the account of each repair line. The steps scroll the log to its first lines before an image, so that no image shows the account.

To retake a few images, add `-Section` with the names of the sections that make them, and `-Image` with the image names (without `.png`). Only the named sections run, and only the named images are copied. A section uses the state that the sections before it leave, so name every section that the images need, in the order of the steps file. The sections are `first run`, `options`, `scan`, `checks`, `export`, `actions`, `light` and `offline`. The script stops before it connects when a section name is wrong.
