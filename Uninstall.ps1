#Requires -RunAsAdministrator
$ErrorActionPreference='Stop'
if (![Environment]::Is64BitProcess) { throw 'Use 64-bit Windows PowerShell.' }
$key='HKLM:\SOFTWARE\college-recovery';if(!(Test-Path $key)){throw 'No installation registry entry found; inspect manually.'}
$c=Get-ItemProperty $key
$root=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'college-recovery'
if(Test-Path -LiteralPath $root){
 $item=Get-Item -LiteralPath $root -Force
 if($item.FullName -ine $root -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Unexpected product directory.'}
}
Set-ItemProperty -Path $key -Name Maintenance -Value 1
foreach($j in @('recovery','restart-guard','rdp','ssh','anydesk','attendance','network','system')){ $t='college-recovery-'+$j; if(Get-ScheduledTask -TaskName $t -TaskPath '\' -ErrorAction SilentlyContinue){Disable-ScheduledTask -TaskName $t -TaskPath '\' | Out-Null; Stop-ScheduledTask -TaskName $t -TaskPath '\' -ErrorAction SilentlyContinue; Unregister-ScheduledTask -TaskName $t -TaskPath '\' -Confirm:$false}}
foreach($n in @('college-restart','college-recovery')){
 $s=Get-Service $n -ErrorAction SilentlyContinue
 if($s){Stop-Service $n; $s.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(45)); & sc.exe delete $n; if($LASTEXITCODE -ne 0){throw "Cannot delete $n"}}
}
Remove-NetFirewallRule -Name 'college-recovery-Private-HTTPS' -ErrorAction SilentlyContinue
& netsh.exe http delete sslcert "ipport=$($c.IpPort)"; if($LASTEXITCODE -ne 0){throw 'Check HTTPS binding manually before proceeding.'}
Remove-Item "Cert:\LocalMachine\My\$($c.Thumbprint)" -ErrorAction SilentlyContinue
if(Test-Path -LiteralPath $root){Remove-Item -LiteralPath $root -Recurse -Force}
Remove-Item $key -Recurse -Force
Write-Host 'Removed recovery components. Remove the trusted public certificate from client stores separately.'
