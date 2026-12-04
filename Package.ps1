param([switch]$LaunchersOnly)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use 64-bit Windows PowerShell.' }
Push-Location $PSScriptRoot
try {
    $compiler = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (!(Test-Path -LiteralPath $compiler)) { throw 'The .NET Framework x64 C# compiler is missing.' }
    New-Item -ItemType Directory -Path bin -Force | Out-Null
    foreach ($name in @('Setup', 'Uninstall')) {
        $defines = if ($name -eq 'Uninstall') { '/define:UNINSTALL' } else { '/define:SETUP' }
        & $compiler /nologo /warnaserror /platform:x64 /optimize+ $defines "/out:bin\$name.exe" /win32manifest:src\package-launcher.manifest src\package-launcher.cs
        if ($LASTEXITCODE -ne 0) { throw "Launcher compilation failed for $name" }
    }
    if ($LaunchersOnly) { return }

    $services = @('college-recovery', 'college-restart', 'college-worker')
    foreach ($name in $services) {
        if (!(Test-Path -LiteralPath ".\bin\$name.exe" -PathType Leaf)) { throw "Run Build.ps1 first. Missing $name.exe." }
        $version = & ".\bin\$name.exe" --version
        if ($LASTEXITCODE -ne 0 -or $version -ne "$name 1.0.0") { throw "Run Build.ps1 first. Invalid or missing binary $name" }
    }
    $zip = Join-Path $PSScriptRoot 'dist\college-recovery-Windows-x64.zip'
    New-Item -ItemType Directory -Path dist -Force | Out-Null
    $stage = Join-Path (Split-Path $zip) ('package-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path (Join-Path $stage 'bin') | Out-Null
    try {
        foreach ($name in $services) { Copy-Item -LiteralPath "bin\$name.exe" -Destination "$stage\bin" }
        Copy-Item -LiteralPath bin\Setup.exe, bin\Uninstall.exe, Install.ps1, Uninstall.ps1, Get-SetupInfo.ps1, Recovery-Client.ps1, README.md, README-AR.md -Destination $stage
        Get-ChildItem -LiteralPath $stage -Recurse -File | Sort-Object FullName | ForEach-Object {
            $relative = $_.FullName.Substring($stage.Length + 1).Replace('\','/')
            "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)  $relative"
        } | Set-Content -LiteralPath (Join-Path $stage 'SHA256.txt') -Encoding ASCII
        Compress-Archive -Path "$stage\*" -DestinationPath $zip -Force
        Get-FileHash -LiteralPath $zip -Algorithm SHA256
    } finally {
        $resolved = (Resolve-Path -LiteralPath $stage).Path
        if ($resolved -eq $stage -and (Split-Path $resolved) -eq (Split-Path $zip)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
} finally { Pop-Location }

