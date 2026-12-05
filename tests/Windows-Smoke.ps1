#Requires -RunAsAdministrator
# Run only on an isolated Windows VM/runner. No system reboot or third-party repair.
param([switch]$DisposableVM)
$ErrorActionPreference='Stop'
if (!$DisposableVM) { throw 'This suite requires an explicitly selected disposable Windows VM.' }
$root=Split-Path -Parent $PSScriptRoot
$key='HKLM:\SOFTWARE\college-recovery'
$installed=$false
$pem=Join-Path ([IO.Path]::GetTempPath()) ('recovery-smoke-' + [guid]::NewGuid() + '.pem')
function Invoke-RecoveryRequest {
 param([string]$Path='', [string]$Method='GET', [string]$Token)
 $arguments=@('--silent','--show-error','--noproxy','*','--proto','=https','--max-time','15',
     '--connect-timeout','5','--cacert',$pem,'--request',$Method,'--write-out','\n%{http_code}')
 if($Method -eq 'POST'){$arguments+=@('--header','Content-Length: 0')}
 if($Token){$arguments+=@('--header',"Authorization: Bearer $Token")}
 $lines=@(& curl.exe @arguments ("https://127.0.0.1:19095/"+$Path))
 if($LASTEXITCODE -ne 0){throw "HTTPS request failed (curl exit $LASTEXITCODE) for /$Path"}
 if(!$lines.Count){throw 'curl produced no response'}
 [pscustomobject]@{
    Status=[int]$lines[-1]
    Body=($lines | Select-Object -SkipLast 1) -join [Environment]::NewLine
 }
}
try{
 & "$root\Install.ps1" -BindIP 127.0.0.1 -Port 19095 -DisableDailyRestart
 $installed=$true
 Write-Host 'Installation completed. Testing TLS and authentication.'
 $cfg=Get-ItemProperty $key
 $certificate=[IO.File]::ReadAllBytes("$env:ProgramFiles\college-recovery\recovery-public.cer")
 $base64=[Convert]::ToBase64String($certificate,[Base64FormattingOptions]::InsertLineBreaks)
 @('-----BEGIN CERTIFICATE-----',$base64,'-----END CERTIFICATE-----') |
    Set-Content -LiteralPath $pem -Encoding ascii
 $page=Invoke-RecoveryRequest
 if($page.Status -ne 200 -or $page.Body -notmatch 'College Recovery'){throw 'Dashboard not responding'}
 $health=Invoke-RecoveryRequest -Path 'health' -Token $cfg.Token
 $h=$health.Body | ConvertFrom-Json
 if($health.Status -ne 200 -or $h.reboot_enabled -ne $false){throw 'Health route contract failed'}
 foreach($case in @(
    @{Path='health'; Method='Get'; Token=''; Status=403},
    @{Path='health'; Method='Get'; Token=('0' * 64); Status=403},
    @{Path='health?token=unused'; Method='Get'; Token=$cfg.Token; Status=400},
    @{Path='restart/ssh'; Method='Post'; Token=$cfg.Token; Status=400},
    @{Path='repair/Schedule'; Method='Post'; Token=$cfg.Token; Status=404},
    @{Path='reboot'; Method='Post'; Token=$cfg.Token; Status=404}
 )) {
   $response=Invoke-RecoveryRequest -Path $case.Path -Method $case.Method.ToUpperInvariant() -Token $case.Token
   if ($response.Status -ne $case.Status) { throw "Unexpected HTTP status $($response.Status) for $($case.Path)" }
 }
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
   $duringHang=Invoke-RecoveryRequest -Path 'health' -Token $cfg.Token
   if($duringHang.Status -ne 200 -or ($duringHang.Body | ConvertFrom-Json).reboot_enabled -ne $false){throw 'Dashboard unavailable while restart service is suspended'}
   $guard=Start-Process -FilePath $worker -ArgumentList 'restart-guard' -NoNewWindow -PassThru
   try{
     if(!$guard.WaitForExit(150000)){
       Stop-Process -InputObject $guard -Force -ErrorAction SilentlyContinue
       throw 'Hang recovery exceeded the 150-second test budget.'
     }
     $repaired=Get-CimInstance Win32_Service -Filter "Name='college-restart'"
     if($guard.ExitCode -ne 0 -or $repaired.State -ne 'Running' -or $repaired.ProcessId -eq $process.Id){
        throw 'Hang recovery did not produce a healthy replacement process'
     }
   }finally{ $guard.Dispose() }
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
 if(Test-Path -LiteralPath $pem){Remove-Item -LiteralPath $pem -Force}
 if($installed){
   Write-Host 'Uninstalling test installation.'
   & "$root\Uninstall.ps1"
   if((Test-Path $key) -or (Get-Service college-recovery,college-restart -ErrorAction SilentlyContinue) -or
      (Get-ScheduledTask -TaskName 'college-recovery-*' -ErrorAction SilentlyContinue)){
       throw 'Product artifacts remain after uninstall'
   }
 }
}

