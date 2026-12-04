# Run with 64-bit Windows PowerShell and Visual Studio C++ Build Tools installed.
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell.' }
Push-Location $PSScriptRoot
try {
  $sdk = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10'
  if (!(Get-ChildItem "$sdk\Include\*\um\Windows.h" -ErrorAction SilentlyContinue) -or
      !(Get-ChildItem "$sdk\Lib\*\um\x64\kernel32.lib" -ErrorAction SilentlyContinue)) {
    throw 'Windows SDK headers or x64 libraries are missing. Install the Windows SDK Desktop C++ components.'
  }
  if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (!(Test-Path $vswhere)) { throw 'Install Visual Studio Build Tools with Desktop development with C++ and Windows SDK first.' }
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (!$vs) {
      $vs = & $vswhere -all -products '*' -property installationPath |
        Where-Object { Test-Path -LiteralPath (Join-Path $_ 'VC\Auxiliary\Build\vcvars64.bat') } |
        Select-Object -First 1
    }
    if (!$vs) { throw 'C++ Build Tools not found.' }
    $vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
    $lines = & cmd.exe /d /c "`"$vcvars`" >nul && set"
    if ($LASTEXITCODE -ne 0) { throw 'vcvars64 failed.' }
    foreach ($line in $lines) { if ($line -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1],$Matches[2],'Process') } }
  }
  New-Item -ItemType Directory -Path bin -Force | Out-Null
  foreach($target in @(@{name='college-recovery';src='recovery'},@{name='college-restart';src='restart'},@{name='college-worker';src='worker'})){
    $name=$target.name; $src=$target.src
    & cl.exe /nologo /std:c++17 /EHsc /W4 /WX /O2 /MT /DUNICODE /D_UNICODE /guard:cf /GS "/Fe:bin\$name.exe" "/Fo:bin\$src.obj" "src\$src.cpp" /link /DYNAMICBASE /NXCOMPAT /guard:cf /MACHINE:X64
    if ($LASTEXITCODE -ne 0 -or !(Test-Path "bin\$name.exe")) { throw "Compilation failed: $name" }
    $version = & ".\bin\$name.exe" --version
    if ($LASTEXITCODE -ne 0 -or $version -ne "$name 1.0.0") { throw "Binary version check failed: $name" }
    Write-Host $version
  }
  & cl.exe /nologo /std:c++17 /EHsc /W4 /WX /O2 /MT /Fe:bin\policy-test.exe /Fo:bin\policy-test.obj tests\policy-test.cpp
  if($LASTEXITCODE -ne 0){throw 'Policy test compile failed.'}
  & '.\bin\policy-test.exe'; if($LASTEXITCODE -ne 0){throw 'Policy test failed.'}
  Get-FileHash bin\college-*.exe -Algorithm SHA256
} finally { Pop-Location }
