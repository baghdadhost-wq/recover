#Requires -RunAsAdministrator
# Run only on an isolated Windows VM/runner. No system reboot or third-party repair.
param([switch]$DisposableVM)
$ErrorActionPreference='Stop'
if (!$DisposableVM) { throw 'This suite requires an explicitly selected disposable Windows VM.' }
$root=Split-Path -Parent $PSScriptRoot
$key='HKLM:\SOFTWARE\college-recovery'
$installed=$false;$trusted=$null
try{
 & "$root\Install.ps1" -BindIP 127.0.0.1 -Port 19095 -DisableDailyRestart
 $installed=$true
 Write-Host 'Installation completed. Testing TLS and authentication.'
 $cfg=Get-ItemProperty $key
 $trusted=Import-Certificate -FilePath "$env:ProgramFiles\college-recovery\recovery-public.cer" -CertStoreLocation Cert:\CurrentUser\Root
 [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
 $url='https://127.0.0.1:19095/'
 $headers=@{Authorization="Bearer $($cfg.Token)"}
 $page=Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 15
 if($page.StatusCode -ne 200 -or $page.Content -notmatch 'College Recovery'){throw 'Dashboard not responding'}
 $h=Invoke-RestMethod -Uri ($url+'health') -Headers $headers -TimeoutSec 15
 if($h.reboot_enabled -ne $false){throw 'Remote reboot not disabled'}
 $denied=$false;try{Invoke-RestMethod -Uri ($url+'health') -TimeoutSec 15|Out-Null}catch{if([int]$_.Exception.Response.StatusCode -eq 403){$denied=$true}else{throw}}
 if(!$denied){throw 'Unauthenticated access accepted'}
 foreach($case in @(
    @{Path='health'; Method='Get'; Headers=@{Authorization=('Bearer ' + ('0' * 64))}; Status=403},
    @{Path='health?token=unused'; Method='Get'; Headers=$headers; Status=400},
    @{Path='restart/ssh'; Method='Post'; Headers=$headers; Status=400},
    @{Path='repair/Schedule'; Method='Post'; Headers=$headers; Status=404}
 )) {
   $actual=0
   try { Invoke-RestMethod -Uri ($url+$case.Path) -Method $case.Method -Headers $case.Headers -TimeoutSec 15 | Out-Null }
   catch { if (!$_.Exception.Response) { throw }; $actual=[int]$_.Exception.Response.StatusCode }
   if ($actual -ne $case.Status) { throw "Unexpected HTTP status $actual for $($case.Path)" }
 }
 $denied=$false;try{Invoke-RestMethod -Method Post -Uri ($url+'reboot') -Headers $headers -TimeoutSec 15|Out-Null}catch{if([int]$_.Exception.Response.StatusCode -eq 404){$denied=$true}else{throw}}
 if(!$denied){throw 'Remote reboot endpoint unexpectedly available'}
 $worker="$env:ProgramFiles\college-recovery\college-worker.exe"
 $tasks=@(Get-ScheduledTask -TaskName 'college-recovery-*');if($tasks.Count -ne 8){throw 'Expected 8 independent tasks'}
 foreach($t in $tasks){if($t.Settings.StartWhenAvailable -or $t.Triggers[0].Repetition.Interval -ne 'PT2H'){throw 'Wrong repetition policy'}}
 Write-Host 'TLS, auth and task checks passed. Testing service repair and cooldown.'
 # Deliberately make log path unusable; repair must still succeed.
 Set-ItemProperty $key LogDir "$env:ProgramFiles\college-recovery\nonexistent\logs"
 foreach($case in @(@{svc='college-recovery';job='recovery'},@{svc='college-restart';job='restart-guard'})){
   Stop-Service $case.svc
   & $worker $case.job;if($LASTEXITCODE -ne 0 -or (Get-Service $case.svc).Status -ne 'Running'){throw "Guard repair failed $($case.svc)"}
   Stop-Service $case.svc
   & $worker $case.job;if($LASTEXITCODE -eq 0 -or (Get-Service $case.svc).Status -ne 'Stopped'){throw "Cooldown failed $($case.svc)"}
   Start-Service $case.svc
 }
 Write-Host 'Stopped-service recovery and cooldown passed. Injecting a crash.'
 # Crash only the verified product service process. Check for absence of SCM retries.
 $target=Get-CimInstance Win32_Service -Filter "Name='college-restart'"
 $process=Get-Process -Id $target.ProcessId
 if($process.Path -ine "$env:ProgramFiles\college-recovery\college-restart.exe"){throw 'Unexpected process path'}
 Stop-Process -InputObject $process -Force
 (Get-Service college-restart).WaitForStatus('Stopped',[TimeSpan]::FromSeconds(30))
 Start-Sleep -Seconds 5
 if((Get-Service college-restart).Status -ne 'Stopped'){throw 'Unexpected immediate restart'}
 # Discard the test-created claim so this independent case can exercise recovery.
 Remove-ItemProperty $key 'LastRepair-college-restart'
 & $worker restart-guard
 if($LASTEXITCODE -or (Get-Service college-restart).Status -ne 'Running'){throw 'Crash recovery failed'}

 Write-Host 'Crash recovery passed. Injecting a hang.'
 # Suspend the verified product process to exercise guard recovery from a hang.
 Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class RecoveryVmFault {
    [DllImport("ntdll.dll")]
    public static extern int NtSuspendProcess(IntPtr process);
    [DllImport("ntdll.dll")]
    public static extern int NtResumeProcess(IntPtr process);
}
"@
 $target=Get-CimInstance Win32_Service -Filter "Name='college-restart'"
 $process=Get-Process -Id $target.ProcessId
 if($process.Path -ine "$env:ProgramFiles\college-recovery\college-restart.exe"){throw 'Unexpected process path'}
 Remove-ItemProperty $key 'LastRepair-college-restart'
 $handle=$process.Handle
 if([RecoveryVmFault]::NtSuspendProcess($handle) -ne 0){throw 'Unable to inject suspension'}
 try{
   $h=Invoke-RestMethod -Uri ($url+'health') -Headers $headers -TimeoutSec 15
   if($h.reboot_enabled -ne $false){throw 'Dashboard unavailable while restart service is suspended'}
   & $worker restart-guard
   $repaired=Get-CimInstance Win32_Service -Filter "Name='college-restart'"
   if($LASTEXITCODE -or $repaired.State -ne 'Running' -or $repaired.ProcessId -eq $process.Id){
      throw 'Hang recovery did not produce a healthy replacement process'
   }
 }finally{
   if(!$process.HasExited){[void][RecoveryVmFault]::NtResumeProcess($handle)}
   $process.Dispose()
 }

 Write-Host 'Hang recovery passed. Sampling idle resource usage.'
 $processes=Get-Process college-recovery,college-restart
 $before=@{}
 foreach($process in $processes){$before[$process.Id]=$process.TotalProcessorTime.TotalMilliseconds}
 Start-Sleep -Seconds 10
 foreach($process in $processes){
   $process.Refresh()
   [pscustomobject]@{Name=$process.ProcessName;SampleSeconds=10;CpuMilliseconds=($process.TotalProcessorTime.TotalMilliseconds-$before[$process.Id]);PrivateBytes=$process.PrivateMemorySize64;WorkingSetBytes=$process.WorkingSet64} | ConvertTo-Json -Compress
 }

 Set-ItemProperty $key Maintenance 1
 Stop-Service college-restart
 & $worker restart-guard;if((Get-Service college-restart).Status -ne 'Stopped'){throw 'Maintenance ignored'}
 Write-Host 'PASS: Windows service, HTTPS authentication, dashboard, independent guards, cooldown, failed log path, maintenance, 2h schedule. No OS reboot tested.'
}finally{
 if($trusted){Remove-Item "Cert:\CurrentUser\Root\$($trusted.Thumbprint)" -ErrorAction SilentlyContinue}
 if($installed){
   Write-Host 'Uninstalling test installation.'
   & "$root\Uninstall.ps1"
   if((Test-Path $key) -or (Get-Service college-recovery,college-restart -ErrorAction SilentlyContinue) -or
      (Get-ScheduledTask -TaskName 'college-recovery-*' -ErrorAction SilentlyContinue)){
       throw 'Product artifacts remain after uninstall'
   }
 }
}

