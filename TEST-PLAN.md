# Verification plan

See TEST-RESULTS.md for completed checks and their scope.

## Build and disposable VM smoke

1. Parse PS1 files. Run Build.ps1, tests/static-check.py, and tests/dashboard-test.js. Run Package.ps1 and verify ZIP integrity and the file hashes.
2. In an elevated x64 PowerShell inside a disposable Windows VM, run tests/Windows-Smoke.ps1 -DisposableVM. It disables the daily restart, binds HTTPS to loopback, installs and trusts a lab TLS certificate, exercises authenticated and rejected requests, and checks eight independent two-hour triggers. It tests unusable logs, durable cooldown across worker invocations, crashes, hangs, maintenance, idle process resource usage, and uninstall.
3. Test the extracted ZIP via Setup.exe --disable-daily-restart and Uninstall.exe. Verify no orphaned firewall rules, SSL bindings, registry values, scheduled tasks, services, or installed binaries remain. Check installation rollback after a deliberately conflicting HTTPS setup.
4. With a private VM-only network, test trusted TLS from allowed and denied peers. Use lab services and synthetic local endpoints for RDP, SSH, and attendance. Verify the auth and confirmation requirements, concurrent requests for the same component, and failed repair claims. Confirm separate workers keep operating when any single service hangs.

## Reboot and scheduling tests in a checkpointed VM

1. Start the dedicated service before 03:00 with daily restart enabled. Capture Windows System Event 1074 and subsequent boot time. Confirm normal shutdown behavior with no forced application closure.
2. Start after 03:00 or suspend the VM across the scheduled slot. Record that the service waits for its next eligible occurrence. Repeat with a deliberate forward and backward clock change and across a date change.
3. Reboot the VM inside a claimed component's cooldown and invoke its monitor again. Correlate the registry QWORD, actual SCM state, task history, and logs. Confirm exactly one attempt before the two-hour expiry.
4. Run a representative 24-hour sample covering idle, active HTTPS and probes, log rotation, and scheduled tasks. Capture CPU, memory, disk growth, and network traffic with workload and test window.
