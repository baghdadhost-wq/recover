# college-recovery v1.0

Windows x64 recovery services and an HTTPS dashboard. Eight independent scheduled jobs monitor individual components at two-hour intervals. The dedicated restart service requests a graceful Windows restart at 03:00 local time. It skips a missed timer and accepts no remote Windows restart command.

## Build and install

Build with MSVC and the x64 Desktop Windows SDK using Build.ps1. Run Package.ps1 to produce the ZIP, then extract the entire ZIP to an administrator-controlled directory on the target machine. Run Setup.exe to install the default loopback deployment, or run Install.ps1 in an elevated 64-bit Windows PowerShell session for custom configuration. Use Setup.exe --disable-daily-restart for test installations. Both launchers honor Windows PowerShell execution policy.

Run Get-SetupInfo.ps1 -ShowToken in a private administrator session. Verify the exported certificate SHA-256 fingerprint via a trusted channel before trusting it on a management client. The dashboard checks the direct peer against the configured source IPv4 list and requires the bearer token for status and service controls. The default deployment accepts loopback traffic.

Set the protected HKLM:\SOFTWARE\college-recovery Maintenance DWORD to 1 to suspend repairs and daily restart requests, and to 0 to resume normal operation. Run Uninstall.exe from the extracted package to remove the product. Remove any separately trusted certificate from management clients afterward.

See README-AR.md for more configuration examples, BUILD-STATUS.md for build status, and TEST-RESULTS.md for observed verification and limitations.
