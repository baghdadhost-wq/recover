# Repository instructions

Build Windows x64 with MSVC and the Desktop Windows SDK. Run the portable policy and static checks on the development host. Perform service installation, SCM fault injection, firewall testing, clock changes, and reboot validation only in a disposable Windows VM.

Keep the eight jobs independent and scheduled at two-hour intervals, with no catch-up or automatic SCM retry. Claim a persistent per-component repair slot before changing service state. Only the dedicated restart service may request an orderly Windows reboot, in its armed 03:00 local-time slot.

Keep remote control limited to the explicit service allowlist and preserve administrator-controlled maintenance and uninstall. Keep credentials and private keys out of logs, artifacts, and source control. Obtain explicit authorization before production deployment or publication.
