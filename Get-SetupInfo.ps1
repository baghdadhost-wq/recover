#Requires -RunAsAdministrator
param([switch]$ShowToken)
$ErrorActionPreference='Stop'
$key='HKLM:\SOFTWARE\college-recovery'; $c=Get-ItemProperty $key
Get-Service college-recovery,college-restart
Get-ScheduledTask -TaskName 'college-recovery-*' | Select-Object TaskName,State
[pscustomobject]@{URL=$c.Prefix;DailyRestartEnabled=[bool]$c.DailyRestartEnabled;Maintenance=[bool]$c.Maintenance;AutoRepairRemote=[bool]$c.AutoRepairRemote;AutoRestartUnresponsive=[bool]$c.AutoRestartUnresponsive;CertThumbprint=$c.Thumbprint}
Get-FileHash "$env:ProgramFiles\college-recovery\recovery-public.cer" -Algorithm SHA256
if($ShowToken){ Write-Warning 'Secret follows. Do not record, share or paste into a chat.'; Write-Host $c.Token }
