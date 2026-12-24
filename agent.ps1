#requires -Version 5.1
# Start the trading agent from the base Python that created .venv.
# Running the .venv launcher can lower the process integrity level on Windows
# (notably when the file itself carries a Low integrity label). A lower-integrity
# process silently loses SendInput against an elevated WoW window through UIPI.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location -LiteralPath $Root
$env:PYTHONUTF8 = '1'
$env:PYTHONIOENCODING = 'utf-8'

$BasePy = $null
$Cfg = Join-Path $Root '.venv\pyvenv.cfg'
if (Test-Path -LiteralPath $Cfg -PathType Leaf) {
    $HomeLine = Get-Content -LiteralPath $Cfg | Where-Object { $_ -match '^\s*home\s*=' } | Select-Object -First 1
    if ($HomeLine) {
        $HomeDir = ($HomeLine -split '=', 2)[1].Trim()
        $Candidate = Join-Path $HomeDir 'python.exe'
        if (Test-Path -LiteralPath $Candidate -PathType Leaf) { $BasePy = $Candidate }
    }
}

if ($BasePy) {
    # Let the base interpreter use packages installed into .venv.
    $Site = Join-Path $Root '.venv\Lib\site-packages'
    if ($env:PYTHONPATH) { $env:PYTHONPATH = "$Site;$env:PYTHONPATH" } else { $env:PYTHONPATH = $Site }
    $env:VIRTUAL_ENV = Join-Path $Root '.venv'
    & $BasePy -u (Join-Path $Root 'agent.py') --interact-key SHIFT+F10 @args
} else {
    # Fallback for unusual venv layouts.
    & (Join-Path $Root '.venv\Scripts\python.exe') -u (Join-Path $Root 'agent.py') --interact-key SHIFT+F10 @args
}
exit $LASTEXITCODE
