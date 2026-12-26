# Permissions

This page lists the rights that each part of the tool needs.

## Summary

| Part | Right |
|---|---|
| Scan of other computers | WinRM access, and an account that is a local administrator on each computer. |
| Scan of this computer | None beyond the rights of the checks. Most checks need local administrator rights. |
| Repair | The same as a scan. |
| Component Store source copied from this computer | Access to the `ADMIN$` share of each target. A dry run needs local administrator rights on this computer to read an image; without them it gives a warning. |
| Group and OU targets | A domain account that can search Active Directory. |
| Reports and logs | Write access to the folders in [Files and logs](files-and-logs.md). |

The tool needs no ConfigMgr console. Without a site, it needs no ConfigMgr role. With an SMS Provider and a site code, the account that runs the tool also needs read access to the site in the SMS Provider, and read access to the Client folder of the site server for a client repair.

## Local administrator rights

The tool opens a WinRM session to each computer. On a computer where the account is not a local administrator, the matrix shows Fail in the **Connection** column. The row says: "The account is not an administrator on this computer. Most checks return NotRun."

## Alternate credential

Tick **Use an Alternate Credential** and select **Set** to use another account. The tool keeps the credential in memory only and writes no password to a file. On the command line, use `-Credential` or `-PromptCredential`.

## Run under SYSTEM

The script can run in a ConfigMgr script, package or task sequence step. With no target, it checks the computer that runs it, with no WinRM. See [Command line](../core/command-line.md).

## WinRM

WinRM must answer on each target. See [Troubleshooting](../troubleshooting.md) and [External references](../external-references.md).

## Links

- [Troubleshooting](../troubleshooting.md)
