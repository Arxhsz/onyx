# Puts Onyx on this Windows PC and opens the setup page, where you choose your models and make your passcode.
# Run it again at any time, to update or when it was closed too early: what is finished is skipped, and your chats, models and settings stay.
# "Install Onyx.exe" shows a window and runs this file; "Install Onyx.cmd" runs it as text.
param([string]$To, [switch]$Yes, [switch]$NoStart, [switch]$Look, [switch]$Wait, [string]$Progress)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Say($words) { Write-Host "`n$words" -ForegroundColor White }
function Note($what, $words) { if ($Progress) { [IO.File]::AppendAllText($Progress, "$what|$words`n") } }  # what the window shows
function Run($what, [scriptblock]$how) { & $how | Out-Host; if ($LASTEXITCODE) { throw "$what did not work (code $LASTEXITCODE). Check the internet connection and try again: what is finished stays." } }

function Find-Python {
    foreach ($place in "$env:LOCALAPPDATA\Programs\Python\Python311\python.exe", "$env:ProgramFiles\Python311\python.exe") { if (Test-Path $place) { return $place } }
    if (Get-Command py -ErrorAction SilentlyContinue) {
        $found = cmd /c 'py -3.11 -c "import sys; print(sys.executable)" 2>nul'
        if ($found -and (Test-Path $found)) { return $found }
    }
}
function Find-Node {
    foreach ($place in (Get-Command node -ErrorAction SilentlyContinue).Source, "$env:ProgramFiles\nodejs\node.exe") {
        if ($place -and (Test-Path $place) -and [int]((& $place --version) -replace '^v(\d+)\..*', '$1') -ge 22) { return $place }
    }
}

if (-not $To) {  # an Onyx that was put somewhere else stays there
    $To = "$(Get-Content "$HOME\.codex\onyx-root.txt" -ErrorAction SilentlyContinue)".Trim()
    if (-not $To -or -not (Test-Path "$To\switch.py")) { $To = "$HOME\Onyx" }
}
$from = Join-Path $PSScriptRoot 'server'
$venv = "$To\tools-venv"
# each part, the list it is made from, and the mark it leaves when it is whole
$parts = [ordered]@{
    packages = @("$from\requirements.txt", "$venv\onyx-done.txt")
    codex    = @("$from\codex\package-lock.json", "$To\codex\node_modules\onyx-done.txt")
    browser  = @("$from\browser\package-lock.json", "$To\browser\node_modules\onyx-done.txt")
}
function Print($file) {  # the same for every kind of line ending
    $text = [Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText($file).Replace("`r", ''))
    [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($text)).Replace('-', '')
}
function Whole($part) { $list, $mark = $parts[$part]; (Test-Path $mark) -and ((Get-Content $mark -Raw).Trim() -eq (Print $list)) }
function Part($part, $what, [scriptblock]$how) {
    if (Whole $part) { Note skip $part; return }
    Note now $part
    Run $what $how
    [IO.File]::WriteAllText($parts[$part][1], (Print $parts[$part][0]))
    Note done $part
}

$lock = New-Object Threading.Mutex($false, 'Onyx installation')
$mine = $false
try {
    if (-not [Environment]::Is64BitOperatingSystem -or [Environment]::OSVersion.Version.Build -lt 19041) { throw 'Onyx needs a 64-bit Windows 10 (2004 or newer) or Windows 11.' }
    if (-not (Test-Path "$from\phone\setup_app.py")) { throw 'The folder "server" is missing. Unpack the whole download first.' }
    try { $mine = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $mine = $true }
    $python = Find-Python; $node = Find-Node

    if ($Look) {  # only says what is there already
        if (-not $mine) { Note busy '' }
        if ($python) { Note skip python }
        if ($node) { Note skip node }
        foreach ($part in $parts.Keys) { if (Whole $part) { Note skip $part } }
        if ((Test-Path "$To\onyx.json") -and (Select-String '"kinds"' "$To\onyx.json" -SimpleMatch -Quiet)) { Note skip models }
        Note end ''
        return
    }
    if (-not $mine) { Say 'The installation is running already.'; return }
    if ($Progress) { [IO.File]::WriteAllText($Progress, '') }

    $missing = @()
    if (-not $python) { $missing += @{ Name = 'Python 3.11'; Id = 'Python.Python.3.11'; Part = 'python' } } else { Note skip python }
    if (-not $node) { $missing += @{ Name = 'Node.js'; Id = 'OpenJS.NodeJS.LTS'; Part = 'node' } } else { Note skip node }
    Say "Onyx goes into $To"
    if ($missing) { Write-Host "This is missing and gets installed from Microsoft's winget, under the terms of its makers: $(($missing | ForEach-Object { $_.Name }) -join ', ')" }
    Write-Host 'It also downloads about 500 MB of helper programs, as far as they are not here yet. The models come later, and you choose them yourself.'
    if (-not $Yes -and (Read-Host 'Go on? [Y/n]') -match '^\s*n') { return }

    # From here on a closed window loses nothing: the entry in the start menu goes on with the installation, until it starts Onyx itself.
    $shell = New-Object -ComObject WScript.Shell
    $menu = [Environment]::GetFolderPath('Programs')
    $window = Join-Path $PSScriptRoot 'Install Onyx.exe'
    if (-not (Test-Path "$menu\Onyx server.lnk")) {
        $link = $shell.CreateShortcut("$menu\Onyx server.lnk")
        if (Test-Path $window) { $link.TargetPath = $window }
        else { $link.TargetPath = 'powershell.exe'; $link.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Yes -To `"$To`"" }
        $link.WorkingDirectory = $PSScriptRoot; $link.Description = 'Goes on with the installation of Onyx'; $link.Save()
    }
    Write-Host 'If this window gets closed, open "Onyx server" in the start menu. It goes on from there.'

    foreach ($one in $missing) {
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "Please install $($one.Name) yourself first, then try again." }
        Say "Installing $($one.Name)"
        Note now $one.Part
        Run $one.Name { winget install --id $one.Id --exact --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity }
        Note done $one.Part
    }
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $python = Find-Python; $node = Find-Node
    if (-not $python -or -not $node) { throw 'Python or Node.js is there only after a restart. Restart the PC, then open this again.' }
    $env:Path = "$(Split-Path $node);$env:Path"

    Say 'Copying Onyx'
    Note now files
    $busy = Get-CimInstance Win32_Process | Where-Object { $line = "$($_.CommandLine)"; 'switch.py', 'codex_proxy.py', 'phone\phone_app.py', 'phone\setup_app.py', 'model-chat.cmd', 'model-coding.cmd', 'engines\' | Where-Object { $line.IndexOf("$To\$_", [StringComparison]::OrdinalIgnoreCase) -ge 0 } }
    if ($busy) {  # what only waits, or can go on later, is ended here; open chats are not cut off
        $free = 'off', 'setup', 'starting'
        $state = try { (Invoke-RestMethod 'http://127.0.0.1:8787/status' -TimeoutSec 5).power } catch { 'off' }
        for ($n = 0; $Wait -and $n -lt 1800 -and $state -notin $free; $n++) {  # an update from the app, which has asked Onyx to end when its chats are done
            Start-Sleep 1
            $state = try { (Invoke-RestMethod 'http://127.0.0.1:8787/status' -TimeoutSec 5).power } catch { $state }
        }
        if ($state -notin $free) { throw 'Onyx is running. Shut it down in its settings, then try again.' }
        $busy | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    New-Item -ItemType Directory -Force $To | Out-Null
    robocopy $from $To /E /NFL /NDL /NJH /NJS /NP | Out-Null   # adds and replaces, never removes
    if ($LASTEXITCODE -ge 8) { throw "Copying to $To did not work." }
    $global:LASTEXITCODE = 0
    $app = $window, (Join-Path $PSScriptRoot 'Onyx.exe') | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($app) {
        New-Item -ItemType Directory -Force "$To\app" | Out-Null
        Remove-Item "$To\app\*.old" -Force -ErrorAction SilentlyContinue
        if (Test-Path "$To\app\Onyx.exe") { Move-Item "$To\app\Onyx.exe" "$To\app\Onyx $(Get-Date -Format yyyyMMddHHmmss).old" }  # works while it is open, too
        Copy-Item $app "$To\app\Onyx.exe"
    }
    Note done files

    Say 'Setting up the helper programs (a few minutes)'
    $pip = $false  # an environment that was cut off while it was made has no pip, and is made again
    if (Test-Path "$venv\Scripts\python.exe") { $pip = [bool]((cmd /c "`"$venv\Scripts\python.exe`" -m pip --version 2>nul") -match '^pip ') }
    if (-not $pip) { Note now packages; Run 'Python' { & $python -m venv --clear $venv } }
    Part packages 'The Python packages' { & "$venv\Scripts\python.exe" -m pip install --disable-pip-version-check --quiet --only-binary=:all: -r "$To\requirements.txt" }
    $npm = Join-Path (Split-Path $node) 'npm.cmd'
    Part codex 'Codex' { & $npm ci --prefix "$To\codex" --no-fund --no-audit --loglevel=error }
    Part browser 'The browser helper' { & $npm ci --prefix "$To\browser" --no-fund --no-audit --loglevel=error }

    New-Item -ItemType Directory -Force "$HOME\.codex" | Out-Null
    [IO.File]::WriteAllText("$HOME\.codex\onyx-root.txt", $To)   # the Windows app finds the server here
    $link = $shell.CreateShortcut("$menu\Onyx server.lnk")
    $link.TargetPath = "$venv\Scripts\pythonw.exe"; $link.Arguments = "`"$To\switch.py`" --start"; $link.WorkingDirectory = $To; $link.Description = 'Starts Onyx on this PC'; $link.Save()
    if ($app) {
        $link = $shell.CreateShortcut("$menu\Onyx.lnk")
        $link.TargetPath = "$To\app\Onyx.exe"; $link.WorkingDirectory = "$To\app"; $link.Save()
    }

    if (-not $NoStart) {
        # without a window of its own: switch.py starts Onyx, or goes on with the setup when that is not finished yet
        Start-Process "$venv\Scripts\pythonw.exe" "`"$To\switch.py`" --start" -WorkingDirectory $To
        Say 'Onyx is installed. If something is left to choose, your browser shows it. You can close this window.'
    } else { Say 'Onyx is installed. Start it with "Onyx server" in the start menu.' }
    Note end ''
} catch {
    Note fail ("$($_.Exception.Message)" -replace '\s+', ' ')
    Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red
    exit 1
} finally { if ($mine) { $lock.ReleaseMutex() } }
