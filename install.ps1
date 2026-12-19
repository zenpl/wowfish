#requires -Version 5.1
<#
.SYNOPSIS
  在 Windows 上安装 wowfish 交易端（ForeverQuant + ForeverQuantData 插件 + 电脑端 agent）。

.DESCRIPTION
  只用 Windows 自带 PowerShell 5.1 和 Python 3.11+。会创建 .venv、装 numpy、找到
  WoW 的 Interface\AddOns、复制两个插件（程序与数据分开），并把本机插件目录写入
  forever-quant\local.toml。不会安装 Windows 服务，也不会启动游戏。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install.ps1
  powershell -ExecutionPolicy Bypass -File .\install.ps1 -WowAddons "H:\网络游戏\魔兽世界无限\World of Warcraft\_forever_\Interface\AddOns"
  powershell -ExecutionPolicy Bypass -File .\install.ps1 -Python "C:\Path\To\python.exe"
#>
[CmdletBinding()]
param(
    [string]$WowAddons = $env:WOW_ADDONS,
    [string]$Python = $env:WOWFISH_PYTHON,
    [switch]$NoDeps
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location -LiteralPath $Root

function Say([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Warn([string]$Message) { Write-Host "注意：$Message" -ForegroundColor Yellow }

function Test-PythonExe([string]$Exe) {
    if ([string]::IsNullOrWhiteSpace($Exe) -or -not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $false }
    try {
        & $Exe -c "import sys; raise SystemExit(0 if sys.version_info[:2] >= (3, 11) else 1)" 2>$null | Out-Null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

# ---- 1. 找到 Python 3.11+ 并建虚拟环境 ----
$PyExe = $null
$candidates = New-Object System.Collections.Generic.List[string]
if ($Python) { $candidates.Add($Python) }
$localPrograms = Join-Path $env:LOCALAPPDATA 'Programs\Python'
foreach ($version in 'Python314', 'Python313', 'Python312', 'Python311') {
    $candidates.Add((Join-Path (Join-Path $localPrograms $version) 'python.exe'))
    $candidates.Add((Join-Path $env:ProgramFiles (Join-Path $version 'python.exe')))
}
$candidates.Add((Join-Path $env:ProgramFiles 'Python312\python.exe'))
$candidates.Add('C:\Python312\python.exe')
foreach ($name in 'python.exe', 'python3.exe') {
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { $candidates.Add($cmd.Source) }
}
# 有些机器只装了 py launcher（py.exe），它不在上面的候选里。
$pyLauncher = Get-Command py.exe -ErrorAction SilentlyContinue
if ($pyLauncher -and $pyLauncher.Source) {
    foreach ($version in '3.14', '3.13', '3.12', '3.11') {
        try {
            $found = & $pyLauncher.Source "-$version" -c "import sys; print(sys.executable)" 2>$null
            if ($LASTEXITCODE -eq 0 -and $found) { $candidates.Add(([string]$found).Trim()) }
        } catch { }
    }
}
foreach ($candidate in $candidates) {
    if (Test-PythonExe $candidate) { $PyExe = $candidate; break }
}
if (-not $PyExe) {
    throw "找不到 Python 3.11 以上。请先安装 Python 3.12（勾选 Add python.exe to PATH），或运行时加 -Python 'C:\...\python.exe'。"
}

$Venv = Join-Path $Root '.venv'
$VenvPy = Join-Path $Venv 'Scripts\python.exe'
if (-not (Test-Path -LiteralPath $VenvPy -PathType Leaf)) {
    Say "用 $(& $PyExe --version 2>&1) 创建虚拟环境 .venv"
    & $PyExe -m venv $Venv
    if ($LASTEXITCODE -ne 0) { throw '创建虚拟环境失败（Debian/商店版 Python 可能没有 venv/ensurepip）。' }
} else {
    Say "复用已有的虚拟环境 .venv"
}
if (-not (Test-PythonExe $VenvPy)) { throw '.venv 里的 Python 不可用或是旧版本，请删除 .venv 后重跑。' }

if (-not $NoDeps) {
    Say '安装 Windows 交易端依赖（numpy）'
    & $VenvPy -m pip install --disable-pip-version-check --quiet --requirement (Join-Path $Root 'requirements-windows.txt')
    if ($LASTEXITCODE -ne 0) { throw 'pip 安装依赖失败。' }
}

# ---- 2. 找游戏插件目录 ----
function Add-AddonCandidate([System.Collections.Generic.List[string]]$List, [string]$InstallRoot) {
    if ([string]::IsNullOrWhiteSpace($InstallRoot)) { return }
    $rootPath = $InstallRoot.Trim().Trim('"').TrimEnd('\')
    foreach ($flavor in '_forever_', '_classic_era_', '_classic_', '_retail_') {
        $List.Add((Join-Path $rootPath (Join-Path $flavor 'Interface\AddOns')))
    }
}

function Find-AddonDirs {
    $foundCandidates = New-Object System.Collections.Generic.List[string]
    if ($WowAddons) { $foundCandidates.Add($WowAddons) }
    $keys = @(
        'HKLM:\SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft',
        'HKLM:\SOFTWARE\Blizzard Entertainment\World of Warcraft',
        'HKCU:\SOFTWARE\Blizzard Entertainment\World of Warcraft'
    )
    foreach ($key in $keys) {
        try {
            $item = Get-ItemProperty -LiteralPath $key -Name InstallPath -ErrorAction Stop
            Add-AddonCandidate $foundCandidates ([string]$item.InstallPath)
        } catch { }
    }
    $bases = New-Object System.Collections.Generic.List[string]
    $bases.Add((Join-Path $env:ProgramFiles 'World of Warcraft'))
    $bases.Add((Join-Path ${env:ProgramFiles(x86)} 'World of Warcraft'))
    foreach ($drive in Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue) {
        if ($drive.Root) {
            $bases.Add((Join-Path $drive.Root 'World of Warcraft'))
            $bases.Add((Join-Path $drive.Root 'Games\World of Warcraft'))
        }
    }
    foreach ($base in $bases) { Add-AddonCandidate $foundCandidates $base }
    foreach ($candidate in $foundCandidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Container)) { return $candidate }
    }
    return $null
}

$Addons = Find-AddonDirs
if (-not $Addons) {
    Warn '没找到游戏的 Interface\AddOns。请用 -WowAddons 手动指定，例如：'
    Warn '  .\install.ps1 -WowAddons "H:\...\World of Warcraft\_forever_\Interface\AddOns"'
} else {
    Say "插件目录：$Addons"
    $src = Join-Path $Root 'forever-quant\addon\ForeverQuant'
    $dst = Join-Path $Addons 'ForeverQuant'
    if (-not (Test-Path -LiteralPath $dst -PathType Container)) {
        New-Item -ItemType Directory -Path $dst -Force | Out-Null
    }
    # 不用符号链接：Windows 普通用户默认没有创建符号链接的权限，而且游戏常在另一个盘。
    # 2026-12 上游把推荐数据拆到 ForeverQuantData；旧版留在程序插件目录里的文件会误加载，清掉它们。
    foreach ($legacy in 'Recommendations.lua', 'Recommendations.default.lua') {
        $old = Join-Path $dst $legacy
        if (Test-Path -LiteralPath $old -PathType Leaf) { Remove-Item -LiteralPath $old -Force }
    }
    foreach ($name in 'ForeverQuant.toc', 'Scan.lua', 'Core.lua') {
        $from = Join-Path $src $name
        $to = Join-Path $dst $name
        if ((Test-Path -LiteralPath $to) -and ((Resolve-Path -LiteralPath $from).Path -ieq (Resolve-Path -LiteralPath $to).Path)) { continue }
        Copy-Item -LiteralPath $from -Destination $to -Force
    }
    Say "已安装程序插件：$dst"

    # 数据插件只放本机生成的 Recommendations.lua；仓库里带的是示例，首次安装先占位。
    $dataSrc = Join-Path $Root 'forever-quant\addon\ForeverQuantData'
    $rec = Join-Path $dataSrc 'Recommendations.lua'
    $defaultRec = Join-Path $dataSrc 'Recommendations.default.lua'
    if (-not (Test-Path -LiteralPath $rec)) { Copy-Item -LiteralPath $defaultRec -Destination $rec }
    $dataDst = Join-Path $Addons 'ForeverQuantData'
    if (-not (Test-Path -LiteralPath $dataDst -PathType Container)) {
        New-Item -ItemType Directory -Path $dataDst -Force | Out-Null
    }
    foreach ($name in 'ForeverQuantData.toc', 'Recommendations.lua') {
        $from = Join-Path $dataSrc $name
        $to = Join-Path $dataDst $name
        if ((Test-Path -LiteralPath $to) -and ((Resolve-Path -LiteralPath $from).Path -ieq (Resolve-Path -LiteralPath $to).Path)) { continue }
        Copy-Item -LiteralPath $from -Destination $to -Force
    }
    Say "已安装数据插件：$dataDst"

    # local.toml 由 Python 的 tomllib 读取；用正斜杠避免反斜杠转义，UTF-8 不带 BOM。
    $tomlPath = $Addons.Replace('\', '/').Replace('"', '\"')
    $localText = "# 本机设置，由 install.ps1 生成；不进仓库`n[addon]`naddons_dir = `"$tomlPath`"`n"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText((Join-Path $Root 'forever-quant\local.toml'), $localText, $utf8NoBom)
}

foreach ($dir in 'logs', 'forever-quant\data') {
    New-Item -ItemType Directory -Path (Join-Path $Root $dir) -Force | Out-Null
}

Write-Host ''
Say 'Windows 交易端安装完成。'
Write-Host '启动电脑端（保持这个窗口开着，Ctrl+C 停止）：'
Write-Host "    $(Join-Path $Root 'agent.cmd')"
Write-Host ''
Write-Host '游戏内一次性设置：'
Write-Host '  1. 新装或新增 ForeverQuantData 后必须完整重登一次（/reload 不会重新扫描新插件），然后输入 /fq 打开面板'
Write-Host '  2. 打开拍卖行点「扫描整个拍卖行」，扫完 /reload 一次；电脑端会自动分析并写回插件'
Write-Host '  3. 面板标题出现「电脑端程序：已连上」后，按需要开启「自动扫货 / 自动买入 / 自动上架」'
Write-Host ''
Write-Host '注意：Windows 版只移植交易功能，不包含听声钓鱼；请勿开启「自动钓鱼」。'
Write-Host '自动买入/上架会在游戏前台时替你按键并花真实金币，请先读 README-Windows.md。'
