param([string]$BaseUrl='https://127.0.0.1:9095/',[ValidateSet('health','repair/rdp','repair/ssh','repair/anydesk','restart/rdp','restart/ssh','restart/anydesk')][string]$Action='health')
$ErrorActionPreference='Stop'
$u=[Uri]$BaseUrl
if(!$u.IsAbsoluteUri -or $u.Scheme -ne 'https' -or $u.UserInfo -or $u.Query -or $u.Fragment -or $u.AbsolutePath -ne '/'){throw 'A bare, trusted HTTPS origin is required.'}
$secure=Read-Host 'Recovery token (64 hex characters)' -AsSecureString
$ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try{
 $token=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
 if($token -cnotmatch '^[0-9a-f]{64}$'){throw 'Invalid token format.'}
 $h=@{Authorization="Bearer $token"}
 if($Action.StartsWith('restart/')){if((Read-Host "Type RESTART to confirm $Action on $($u.Host)") -cne 'RESTART'){return};$h['X-Recovery-Confirm']='RESTART'}
 $method=if($Action -eq 'health'){'GET'}else{'POST'}
 # Never bypass TLS validation; no redirects (do not forward secret to another origin).
 [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
 Invoke-RestMethod -Uri ([Uri]::new($u,$Action)) -Method $method -Headers $h -TimeoutSec 75 -MaximumRedirection 0 | ConvertTo-Json -Depth 5
}finally{[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr);$secure.Dispose();Remove-Variable token,h -ErrorAction SilentlyContinue}
