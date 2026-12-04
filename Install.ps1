#Requires -RunAsAdministrator
param(
 [string]$BindIP = '127.0.0.1',
 [ValidateRange(1024,65535)][int]$Port = 9095,
 [string[]]$AllowedRemoteAddress = @(),
 [switch]$AutoRepairRemote,
 [switch]$AutoRestartUnresponsive,
 [ValidateRange(1,65535)][int]$RdpPort = 3391,
 [ValidateRange(1,65535)][int]$SshPort = 22,
 [ValidateRange(1,65535)][int]$AttendancePort = 3000,
 [ValidatePattern('^[A-Za-z0-9_. -]{1,80}$')][string]$AttendanceService,
 [switch]$DisableDailyRestart
)
$ErrorActionPreference = 'Stop'
if (![Environment]::Is64BitProcess) { throw 'Use 64-bit Windows PowerShell.' }
function Assert-IPv4([string]$Address) {
 $ip = $null
 if ($Address -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or ![Net.IPAddress]::TryParse($Address,[ref]$ip) -or $ip.ToString() -ne $Address -or $ip.AddressFamily -ne 'InterNetwork') { throw "Invalid IPv4: $Address" }
}
function Is-Private([string]$Address) { $b = ([Net.IPAddress]::Parse($Address)).GetAddressBytes(); return ($b[0] -eq 10 -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168) -or ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127)) }
Assert-IPv4 $BindIP
if ($BindIP -ne '127.0.0.1') {
 if (!(Is-Private $BindIP)) { throw 'Only private IPv4 bindings are supported.' }
 if (!(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $BindIP -ErrorAction SilentlyContinue)) { throw 'BindIP must be an actual IP of this computer.' }
 if ($AllowedRemoteAddress.Count -gt 32) { throw 'Use at most 32 allowed source addresses.' }
 if (!$AllowedRemoteAddress.Count) { throw 'A verified connector/source IPv4 address is mandatory for a non-loopback binding.' }
 foreach($a in $AllowedRemoteAddress){ Assert-IPv4 $a; if (!(Is-Private $a)) { throw 'Allowed source must be an exact private IPv4.' } }
} elseif ($AllowedRemoteAddress.Count) { throw 'No remote firewall rule is needed for loopback.' }
if($AttendanceService){
 $att=Get-Service -Name $AttendanceService -ErrorAction Stop
 if($att.Name -ine $AttendanceService -or $AttendanceService -in @('TermService','sshd','AnyDesk','college-recovery','college-restart','Schedule','RpcSs','EventLog')){throw 'Specify the exact dedicated attendance Windows service, not a system service.'}
}
$root = Join-Path $env:ProgramFiles 'college-recovery'
$key = 'HKLM:\SOFTWARE\college-recovery'
$fw = 'college-recovery-Private-HTTPS'
$names = @('college-recovery','college-restart')
$jobs = [ordered]@{'recovery'=5;'restart-guard'=15;'rdp'=25;'ssh'=35;'anydesk'=45;'attendance'=55;'network'=65;'system'=75}
$jobNames = @($jobs.Keys | ForEach-Object { 'college-recovery-'+$_ })
if($AutoRestartUnresponsive -and !$AutoRepairRemote){throw 'AutoRestartUnresponsive requires AutoRepairRemote.'}
$ipport = "${BindIP}:$Port"
$prefix = "https://$ipport/"
$exe = Join-Path $root 'college-recovery.exe'
foreach($bin in @('college-recovery.exe','college-restart.exe','college-worker.exe')){if(!(Test-Path (Join-Path $PSScriptRoot ('bin\'+$bin)))){throw 'Run Build.ps1 first.'}}
if ((Test-Path $root) -or (Test-Path $key) -or (Get-Service -Name $names -ErrorAction SilentlyContinue) -or (Get-NetFirewallRule -Name $fw -ErrorAction SilentlyContinue)) { throw 'Existing installation or name conflict. Do not overwrite; inspect first.' }
if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) { throw 'Port is already listening. Select another port.' }
# No public firewall rule, no changes to RDP, SSH, AnyDesk, WARP or attendance configuration.
foreach($jobName in (@($jobNames)+@('college-recovery-daily-restart'))){if(Get-ScheduledTask -TaskName $jobName -TaskPath '\' -ErrorAction SilentlyContinue){throw "Existing scheduled task: $jobName; uninstall the previous version first."}}
$madeTasks=@()
$cert=$null; $bound=$false; $madeRoot=$false; $madeKey=$false; $madeFw=$false; $created=@()
try {
 New-Item -ItemType Directory -Path $root | Out-Null; $madeRoot=$true
 # Protect the parent before creating descendants so the files inherit executable ACLs.
 & icacls.exe $root /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" /Q
 if($LASTEXITCODE -ne 0){throw 'Directory ACL failed.'}
 foreach($bin in @('college-recovery.exe','college-restart.exe','college-worker.exe')){
   Copy-Item -LiteralPath (Join-Path $PSScriptRoot ('bin\'+$bin)) -Destination $root
 }
 $logDir=Join-Path $root 'logs'
 New-Item -ItemType Directory -Path $logDir | Out-Null
 New-Item -Path $key | Out-Null; $madeKey=$true
 # Protect configuration (including token) from non-administrative local accounts.
 $acl=New-Object System.Security.AccessControl.RegistrySecurity
 $acl.SetAccessRuleProtection($true,$false)
 foreach($sidString in @('S-1-5-18','S-1-5-32-544')) {
   $sid=New-Object System.Security.Principal.SecurityIdentifier($sidString)
   $rule=New-Object System.Security.AccessControl.RegistryAccessRule($sid,'FullControl','ContainerInherit','None','Allow')
   $acl.AddAccessRule($rule)
 }
 Set-Acl -Path $key -AclObject $acl
 $rng=[Security.Cryptography.RandomNumberGenerator]::Create(); $bytes=New-Object byte[] 32
 try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
 $token=([BitConverter]::ToString($bytes)).Replace('-','').ToLowerInvariant(); [Array]::Clear($bytes,0,$bytes.Length)
 New-ItemProperty -Path $key -Name Token -PropertyType String -Value $token | Out-Null
 New-ItemProperty -Path $key -Name Prefix -PropertyType String -Value $prefix | Out-Null
 $sources=if($BindIP -eq '127.0.0.1'){'127.0.0.1'}else{$AllowedRemoteAddress -join ','}
 New-ItemProperty -Path $key -Name AllowedSources -PropertyType String -Value $sources | Out-Null
 New-ItemProperty -Path $key -Name IpPort -PropertyType String -Value $ipport | Out-Null
 New-ItemProperty -Path $key -Name Maintenance -PropertyType DWord -Value 0 | Out-Null
 New-ItemProperty -Path $key -Name DailyRestartEnabled -PropertyType DWord -Value ([int](!$DisableDailyRestart)) | Out-Null
 New-ItemProperty -Path $key -Name AutoRepairRemote -PropertyType DWord -Value ([int]$AutoRepairRemote.IsPresent) | Out-Null
 New-ItemProperty -Path $key -Name AutoRestartUnresponsive -PropertyType DWord -Value ([int]$AutoRestartUnresponsive.IsPresent) | Out-Null
 foreach($entry in @{RdpPort=$RdpPort;SshPort=$SshPort;AttendancePort=$AttendancePort}.GetEnumerator()){New-ItemProperty -Path $key -Name $entry.Key -PropertyType DWord -Value $entry.Value | Out-Null}
 if($AttendanceService){New-ItemProperty -Path $key -Name AttendanceService -PropertyType String -Value $AttendanceService | Out-Null}
 New-ItemProperty -Path $key -Name LogDir -PropertyType String -Value $logDir | Out-Null
 New-ItemProperty -Path $key -Name LastRestartDay -PropertyType QWord -Value 0 | Out-Null
 $cert=New-SelfSignedCertificate -Type SSLServerAuthentication -Subject "CN=$BindIP" -TextExtension @("2.5.29.17={text}IPAddress=$BindIP") -CertStoreLocation 'Cert:\LocalMachine\My' -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddYears(1)
 New-ItemProperty -Path $key -Name Thumbprint -PropertyType String -Value $cert.Thumbprint | Out-Null
 Export-Certificate -Cert $cert -FilePath (Join-Path $root 'recovery-public.cer') | Out-Null
 & netsh.exe http add sslcert "ipport=$ipport" "certhash=$($cert.Thumbprint)" 'appid={f6e72cb7-5959-49ae-bbe8-9b608e315851}' 'certstorename=MY'
 if ($LASTEXITCODE -ne 0) { throw 'HTTP.sys certificate binding failed; no pre-existing binding was removed.' }; $bound=$true
 if ($BindIP -ne '127.0.0.1') {
   New-NetFirewallRule -Name $fw -DisplayName 'college-recovery private HTTPS' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -LocalAddress $BindIP -RemoteAddress $AllowedRemoteAddress -Profile Any | Out-Null; $madeFw=$true
 }
 New-Service -Name $names[0] -BinaryPathName ('"'+$exe+'"') -DisplayName 'College Recovery (HTTPS)' -StartupType Automatic | Out-Null; $created+=$names[0]
 $restartExe=Join-Path $root 'college-restart.exe'
 New-Service -Name $names[1] -BinaryPathName ('"'+$restartExe+'"') -DisplayName 'College Daily Restart' -StartupType Automatic | Out-Null; $created+=$names[1]
 # No immediate SCM failure recovery; only the two-hour supervisor may attempt recovery.
 # Newly created services have no configured SCM failure actions. No sc.exe recovery action is added.
 foreach($name in $names) {
   & sc.exe start $name | Out-Host
   if($LASTEXITCODE -ne 0){throw "SCM could not start $name (error $LASTEXITCODE)."}
   (Get-Service $name).WaitForStatus('Running',[TimeSpan]::FromSeconds(30))
 }
 foreach($job in $jobs.GetEnumerator()){
   $taskName='college-recovery-'+$job.Key
   $action=New-ScheduledTaskAction -Execute (Join-Path $root 'college-worker.exe') -Argument $job.Key
   $first=(Get-Date).Date.AddMinutes([int]$job.Value)
   while($first -le (Get-Date)){$first=$first.AddHours(2)}
   $trigger=New-ScheduledTaskTrigger -Once -At $first -RepetitionInterval (New-TimeSpan -Hours 2)
   $settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 3)
   Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest -Description 'Independent check; one repair at most in two hours; no missed-run catch-up.' | Out-Null
   $madeTasks+=$taskName
   $registered=Get-ScheduledTask -TaskName $taskName -TaskPath '\'
   if($registered.Settings.StartWhenAvailable -or $registered.Triggers[0].Repetition.Interval -ne 'PT2H'){throw "Unexpected scheduled-task settings: $taskName"}
 }
 Write-Host "Installed: $prefix"; Write-Host 'Copy the public certificate securely and compare its SHA256 fingerprint:'
 Get-FileHash (Join-Path $root 'recovery-public.cer') -Algorithm SHA256
 Write-Host 'Run Get-SetupInfo.ps1 -ShowToken in a private admin session to retrieve the secret. Test before relying on recovery.'
} catch {
 foreach($t in $madeTasks){Unregister-ScheduledTask -TaskName $t -TaskPath '\' -Confirm:$false -ErrorAction SilentlyContinue}
 Write-Warning 'Installation failed. Attempting rollback of newly created components only.'
 foreach($name in $created) { & sc.exe queryex $name | Out-Host }
 if($madeRoot) {
   & icacls.exe $root | Out-Host
   if(Test-Path -LiteralPath $exe) { & icacls.exe $exe | Out-Host }
 }
 $since=(Get-Date).AddMinutes(-2)
 foreach($log in 'System','Application'){
   Get-WinEvent -FilterHashtable @{LogName=$log;StartTime=$since} -MaxEvents 50 -ErrorAction SilentlyContinue |
     Where-Object {$_.Message -match 'college-recovery|college-restart|College Recovery|College Daily Restart'} |
     Select-Object -First 5 TimeCreated,Id,ProviderName,Message | Format-List | Out-Host
 }
 foreach($n in @('college-restart','college-recovery')){ if($created -contains $n){ Stop-Service $n -ErrorAction SilentlyContinue; & sc.exe delete $n | Out-Null } }
 if($madeFw){Remove-NetFirewallRule -Name $fw -ErrorAction SilentlyContinue}
 if($bound){& netsh.exe http delete sslcert "ipport=$ipport" | Out-Null}
 if($cert){Remove-Item "Cert:\LocalMachine\My\$($cert.Thumbprint)" -ErrorAction SilentlyContinue}
 if($madeKey){Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue}
 if($madeRoot){Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue}
 throw
}

