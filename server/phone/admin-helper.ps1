# Runs commands with administrator rights for Onyx. Windows starts it as a task; it stands in a folder that only administrators can change.
# It does only what Onyx's server has signed, writes every command into log.txt, and ends when nothing is left to do.
param([string]$Jobs)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot; $out = Join-Path $here 'out'
$utf8 = New-Object Text.UTF8Encoding $false
$sign = New-Object Security.Cryptography.HMACSHA256 (, [Convert]::FromBase64String([IO.File]::ReadAllText("$here\key.txt").Trim()))
Get-ChildItem $out -File | Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-1) } | Remove-Item -Force
$idle = 0
while ($idle -lt 20) {
    $file = Get-ChildItem $Jobs -Filter *.json -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -First 1
    if (-not $file) { $idle++; Start-Sleep -Milliseconds 100; continue }
    $idle = 0
    $job = $null
    try { $job = [IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json } catch { }
    Remove-Item -LiteralPath $file.FullName -Force
    if (-not $job -or $job.id -notmatch '^[0-9a-f]{32}$') { continue }
    $said = "$($job.id)|$($job.at)|$($job.limit)|$($job.folder)|$($job.command)"
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ([Convert]::ToBase64String($sign.ComputeHash($utf8.GetBytes($said))) -cne $job.sign -or [Math]::Abs($now - [long]$job.at) -gt 120 -or (Test-Path "$out\$($job.id).*")) { continue }
    $words = $utf8.GetString([Convert]::FromBase64String($job.command)); $folder = $utf8.GetString([Convert]::FromBase64String($job.folder))
    [IO.File]::AppendAllText("$here\log.txt", "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $words`r`n", $utf8)
    $code = -1; $end = ''
    try {
        $whole = "`$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; Set-Location -LiteralPath ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$($job.folder)')));`n" + $words + "`nif (`$LASTEXITCODE) { exit `$LASTEXITCODE }"
        [IO.File]::WriteAllText("$out\$($job.id).ps1", $whole, (New-Object Text.UTF8Encoding $true))
        $run = Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -WindowStyle Hidden -PassThru -RedirectStandardOutput "$out\$($job.id).txt" -RedirectStandardError "$out\$($job.id).err" `
            -ArgumentList '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$out\$($job.id).ps1`""
        $null = $run.Handle; $until = (Get-Date).AddSeconds([int]$job.limit)
        while (-not $run.WaitForExit(200)) {
            if (Test-Path "$Jobs\$($job.id).stop") { $end = 'stopped' } elseif ((Get-Date) -gt $until) { $end = 'time' }
            if ($end) { & "$env:SystemRoot\System32\taskkill.exe" /T /F /PID $run.Id | Out-Null; break }
        }
        if (-not $end) { $run.WaitForExit(); $code = $run.ExitCode }
    } catch { [IO.File]::WriteAllText("$out\$($job.id).err", "$_", $utf8) }
    Remove-Item "$Jobs\$($job.id).stop", "$out\$($job.id).ps1" -Force -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText("$out\$($job.id).new", (@{ code = $code; end = $end } | ConvertTo-Json -Compress), $utf8)
    Move-Item "$out\$($job.id).new" "$out\$($job.id).done"
}
