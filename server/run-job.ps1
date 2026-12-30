# Runs one saved prompt through local Codex with nobody watching.
# Anything that needs approval is refused. Only web search is pre-approved; browser and desk tools are off.
# Usage: run-job.ps1 -Name news
#        reads  codex-workspace\jobs\news.txt
#        writes codex-workspace\jobs\logs\news-<time>.log
param([Parameter(Mandatory)][ValidatePattern('^[\w-]+$')][string]$Name)
$root = $PSScriptRoot
$work = "$HOME\codex-workspace"
$prompt = Get-Content "$work\jobs\$Name.txt" -Raw -ErrorAction Stop

function Test-Up($port) { (curl.exe -s -m 5 "http://127.0.0.1:$port/health") -eq '{"status":"ok"}' }
if (-not (Test-Up 8081)) { Start-Process "$root\tools-venv\Scripts\pythonw.exe" "`"$root\switch.py`" --start" }
$deadline = (Get-Date).AddMinutes(10)
while (-not (Test-Up 8084)) {
    if ((Get-Date) -gt $deadline) { throw 'The model did not start.' }
    Start-Sleep 5
}

New-Item -ItemType Directory -Force "$work\jobs\logs" | Out-Null
$log = "$work\jobs\logs\$Name-$(Get-Date -Format yyyyMMdd-HHmmss).log"
# The prompt goes in on stdin ("-") because Windows PowerShell mangles quotes inside arguments
$OutputEncoding = New-Object Text.UTF8Encoding $false
$prompt | & "$root\codex\node_modules\.bin\codex.cmd" exec --profile local --skip-git-repo-check -C $work `
    -c 'mcp_servers.web.tools.web_search.approval_mode=\"approve\"' `
    -c 'mcp_servers.browser.enabled=false' `
    -c 'mcp_servers.desk.enabled=false' `
    - 2>&1 | ForEach-Object { "$_" } | Set-Content $log -Encoding utf8
"Log: $log"
