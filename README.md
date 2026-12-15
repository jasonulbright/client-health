# Client Health

Checks and repairs the Configuration Manager client on one computer or on many computers, over WinRM. The window shows one row for each computer and one column for each check. A repair runs only when **Enable Actions** is on, after a confirmation, and each one goes to an action log.

## Requirements

- Windows 10 / 11 or Server 2016+
- PowerShell 5.1 (PowerShell 7 also works)
- .NET Framework 4.7.2+
- WinRM access to the computers. The account needs local administrator rights on them.

The window connects with the Windows account that runs it. It stores no password.

## License

MIT. See [LICENSE](LICENSE).
