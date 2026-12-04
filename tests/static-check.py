from pathlib import Path
p=Path(__file__).resolve().parents[1]
read=lambda f:(p/f).read_text(encoding='utf-8-sig')
install=read('Install.ps1');worker=read('src/worker.cpp');restart=read('src/restart.cpp');main=read('src/recovery.cpp');common=read('src/common.h');client=read('Recovery-Client.ps1')
jobs=['recovery','restart-guard','rdp','ssh','anydesk','attendance','network','system']
for j in jobs:
    assert f"'{j}'=" in install and f'a==L"{j}"' in worker,j
assert 'New-TimeSpan -Hours 2' in install and 'IgnoreNew' in install and 'ExecutionTimeLimit' in install
assert 'StartWhenAvailable' in install and 'sc.exe failure ' not in install
assert 'InitiateSystemShutdownExW' in restart and 'InitiateSystemShutdown' not in main+worker+common
assert 'L"/reboot"' not in main and "'reboot'" not in client
assert 'LastRestartDay' in restart and 'restart_window' in restart
assert 'cr::dispatchLog' in main and 'cr::dispatchLog' in restart
assert 'write64(field.c_str(), t)' in common
assert 'sourceAllowed(r)' in main and 'AllowedSources' in install
for b in ['college-recovery','college-restart','college-worker']:
    assert b+'.exe' in install
assert (p/'.github/workflows/build-windows.yml').is_file()
print('PASS static package consistency checks (not Windows execution)')
