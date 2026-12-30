# Puts Onyx on this Windows PC and opens the setup page, where you choose your models and make your passcode.
# It asks before it installs Python or Node.js. Run it again at any time to update: your chats, models and settings stay.
param([string]$To = "$HOME\Onyx", [switch]$Yes, [switch]$NoStart)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Say($words) { Write-Host "`n$words" -ForegroundColor White }
function Run($what, [scriptblock]$how) { & $how; if ($LASTEXITCODE) { throw "$what did not work (code $LASTEXITCODE). Nothing of yours was changed. You can run the installer again." } }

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

try {
    if (-not [Environment]::Is64BitOperatingSystem -or [Environment]::OSVersion.Version.Build -lt 19041) { throw 'Onyx needs a 64-bit Windows 10 (2004 or newer) or Windows 11.' }
    $from = Join-Path $PSScriptRoot 'server'
    if (-not (Test-Path "$from\phone\setup_app.py")) { throw 'The folder "server" is missing. Unpack the whole download first.' }

    $missing = @()
    if (-not (Find-Python)) { $missing += @{ Name = 'Python 3.11'; Id = 'Python.Python.3.11' } }
    if (-not (Find-Node)) { $missing += @{ Name = 'Node.js'; Id = 'OpenJS.NodeJS.LTS' } }
    Say "Onyx goes into $To"
    if ($missing) { Write-Host "This is missing and gets installed from Microsoft's winget, under the terms of its makers: $(($missing | ForEach-Object { $_.Name }) -join ', ')" }
    Write-Host 'It also downloads about 500 MB of helper programs. The models come later, and you choose them yourself.'
    if (-not $Yes -and (Read-Host 'Go on? [Y/n]') -match '^\s*n') { return }

    foreach ($one in $missing) {
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "Please install $($one.Name) yourself first, then run this again." }
        Say "Installing $($one.Name)"
        Run $one.Name { winget install --id $one.Id --exact --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity }
    }
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $python = Find-Python; $node = Find-Node
    if (-not $python -or -not $node) { throw 'Python or Node.js is there only after a restart. Restart the PC, then run this again.' }
    $env:Path = "$(Split-Path $node);$env:Path"

    Say 'Copying Onyx'
    if (Test-Path "$To\switch.py") {  # an update: the running one ends first, by its own button
        $busy = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like "*$To\switch.py*" -or $_.CommandLine -like "*$To\phone\phone_app.py*" }
        if ($busy) { throw 'Onyx is running. Shut it down in its settings, close "Onyx" in the task manager if it is still there, then run this again.' }
    }
    New-Item -ItemType Directory -Force $To | Out-Null
    robocopy $from $To /E /NFL /NDL /NJH /NJS /NP | Out-Null   # adds and replaces, never removes
    if ($LASTEXITCODE -ge 8) { throw "Copying to $To did not work." }
    $global:LASTEXITCODE = 0

    Say 'Setting up the helper programs (a few minutes)'
    if (-not (Test-Path "$To\tools-venv\Scripts\python.exe")) { Run 'Python' { & $python -m venv "$To\tools-venv" } }
    Run 'The Python packages' { & "$To\tools-venv\Scripts\python.exe" -m pip install --disable-pip-version-check --quiet --only-binary=:all: -r "$To\requirements.txt" }
    $npm = Join-Path (Split-Path $node) 'npm.cmd'
    Run 'Codex' { & $npm ci --prefix "$To\codex" --no-fund --no-audit --loglevel=error }
    Run 'The browser helper' { & $npm ci --prefix "$To\browser" --no-fund --no-audit --loglevel=error }

    New-Item -ItemType Directory -Force "$HOME\.codex" | Out-Null
    [IO.File]::WriteAllText("$HOME\.codex\onyx-root.txt", $To)   # the Windows app finds the server here
    $shell = New-Object -ComObject WScript.Shell
    $menu = [Environment]::GetFolderPath('Programs')
    $link = $shell.CreateShortcut("$menu\Onyx server.lnk")
    $link.TargetPath = "$To\tools-venv\Scripts\pythonw.exe"; $link.Arguments = "`"$To\switch.py`" --start"; $link.WorkingDirectory = $To; $link.Description = 'Starts Onyx on this PC'; $link.Save()
    $app = Join-Path $PSScriptRoot 'Onyx.exe'
    if (Test-Path $app) {
        New-Item -ItemType Directory -Force "$To\app" | Out-Null
        Copy-Item $app "$To\app\Onyx.exe" -Force
        $link = $shell.CreateShortcut("$menu\Onyx.lnk")
        $link.TargetPath = "$To\app\Onyx.exe"; $link.WorkingDirectory = "$To\app"; $link.Save()
    }

    if (Test-Path "$To\onyx.json") {
        Say 'Onyx is up to date.'
        if (-not $NoStart) { Start-Process "$To\tools-venv\Scripts\pythonw.exe" "`"$To\switch.py`" --start" -WorkingDirectory $To; Start-Process 'http://127.0.0.1:8787' }
    } elseif ($NoStart) { Say 'Onyx is installed. Start the setup with:'; Write-Host "$To\tools-venv\Scripts\python.exe $To\phone\setup_app.py" }
    else {
        Say 'Installed. Now choose your models.'
        Run 'The setup' { & "$To\tools-venv\Scripts\python.exe" "$To\phone\setup_app.py" }
    }
} catch {
    Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
