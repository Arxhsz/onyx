# The window of the installer. install.ps1 does the work and writes down how far it is; this shows it.
param([switch]$Update, [string]$Picture)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework

$parts = @(
    @('python', 'Python 3.11', 'Runs the server of Onyx'), @('node', 'Node.js', 'Runs Codex and the browser'), @('files', 'Onyx', 'The server and its pages'),
    @('packages', 'Helper programs', 'Speech, pictures and documents'), @('codex', 'Codex', 'Lets the AI work with files and programs'),
    @('browser', 'Browser helper', 'Lets the AI use web pages'), @('models', 'Models and passcode', 'You choose them next, in your browser'))
[xml]$look = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Install Onyx" Width="540" Height="640"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen" Background="#000000" FontFamily="Segoe UI Variable Text, Segoe UI" Foreground="#ECECEC">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="18" Padding="22,9"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="#8E8E93"/><Setter TargetName="b" Property="BorderThickness" Value="2"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
      <Setter Property="FontSize" Value="14"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="10,0,0,0"/>
    </Style>
  </Window.Resources>
  <DockPanel Margin="32,26,32,24">
    <TextBlock x:Name="title" DockPanel.Dock="Top" FontSize="28" FontWeight="Bold"/>
    <TextBlock x:Name="words" DockPanel.Dock="Top" FontSize="14" Foreground="#8E8E93" TextWrapping="Wrap" Margin="0,8,0,14"/>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Height="38">
      <Button x:Name="again" Background="#1C1C1E" Foreground="#ECECEC" Visibility="Collapsed"/>
      <Button x:Name="go" Background="#F4F4F4" Foreground="#000000" Visibility="Collapsed" IsDefault="True"/>
    </StackPanel>
    <StackPanel x:Name="list"/>
  </DockPanel>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $look))
$title, $words, $list, $go, $again = 'title', 'words', 'list', 'go', 'again' | ForEach-Object { $window.FindName($_) }
$icon = Join-Path $PSScriptRoot 'server\onyx.ico'
if (Test-Path $icon) { $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$icon) }

$colors = New-Object Windows.Media.BrushConverter
$rows = @{}
foreach ($p in $parts) {
    $row = New-Object Windows.Controls.DockPanel -Property @{ Height = 50 }
    $mark = New-Object Windows.Controls.Border -Property @{ Width = 22; Height = 22; CornerRadius = 11; BorderThickness = 1.5; Margin = '0,0,16,0'; VerticalAlignment = 'Center' }
    $sign = New-Object Windows.Controls.TextBlock -Property @{ FontSize = 12; FontWeight = 'Bold'; HorizontalAlignment = 'Center'; VerticalAlignment = 'Center'; Foreground = $colors.ConvertFromString('#000000') }
    $mark.Child = $sign
    $text = New-Object Windows.Controls.StackPanel -Property @{ VerticalAlignment = 'Center' }
    [void]$text.Children.Add((New-Object Windows.Controls.TextBlock -Property @{ Text = $p[1]; FontSize = 14.5; FontWeight = 'SemiBold' }))
    $quiet = New-Object Windows.Controls.TextBlock -Property @{ Text = $p[2]; FontSize = 12.5; Foreground = $colors.ConvertFromString('#8E8E93') }
    [void]$text.Children.Add($quiet); [void]$row.Children.Add($mark); [void]$row.Children.Add($text); [void]$list.Children.Add($row)
    $rows[$p[0]] = @{ Mark = $mark; Sign = $sign; Quiet = $quiet; About = $p[2] }
}
function Draw($how) {
    foreach ($name in $rows.Keys) {
        $r = $rows[$name]; $now = $how[$name]; $full = $now -in 'done', 'skip'
        $r.Mark.Background = $colors.ConvertFromString($(if ($full) { '#F4F4F4' } else { '#00000000' }))
        $r.Mark.BorderBrush = $colors.ConvertFromString($(if ($full -or $now -eq 'now') { '#F4F4F4' } else { '#3A3A3D' }))
        $r.Sign.Text = $(if ($full) { [string][char]0x2713 } else { '' })
        $r.Quiet.Text = $(if ($now -eq 'now') { 'Working on it' + '.' * (1 + $script:beat % 3) } elseif ($now -eq 'skip') { if ($name -eq 'models') { 'Chosen already' } else { 'Already here' } } else { $r.About })
    }
}
function Buttons($main, $second) { foreach ($x in @($go, $main), @($again, $second)) { $x[0].Content = $x[1]; $x[0].Visibility = $(if ($x[1]) { 'Visible' } else { 'Collapsed' }) } }
function Tell($head, $about, $bad) { $title.Text = $head; $words.Text = $about; $words.Foreground = $colors.ConvertFromString($(if ($bad) { '#FF7A6E' } else { '#8E8E93' })) }

$file = Join-Path ([IO.Path]::GetTempPath()) "onyx-install-$PID.txt"
$script:page = ''; $script:beat = 0; $script:job = $null; $script:asked = $null
function Work($page, $with) {
    $script:page = $page; $script:beat = 0; $script:asked = $null
    [IO.File]::WriteAllText($file, '')
    if ($script:job) { $script:job.Shell.Dispose() }
    $shell = [PowerShell]::Create()
    [void]$shell.AddCommand((Join-Path $PSScriptRoot 'install.ps1')).AddParameter('Progress', $file)
    foreach ($w in $with) { [void]$shell.AddParameter($w) }
    $script:job = @{ Shell = $shell; Run = $shell.BeginInvoke() }
    Buttons $null $null
    if ($page -eq 'look') { Tell 'Onyx' 'Looking at what is here already...' }
    elseif ($Update) { Tell 'Updating Onyx' 'It waits until your open chats are done. Then Onyx opens again by itself.' }
    else { Tell 'Installing Onyx' 'This takes a few minutes. If you close this window, open it again later: finished parts are skipped.' }
}
function Install { Work 'work' $(if ($Update) { 'Yes', 'Wait' } else { 'Yes' }) }
function Fail($problem) { $script:page = 'fail'; Tell 'That did not work' $problem $true; Buttons 'Try again' $null }
function Show-Onyx { Start-Process (Join-Path $script:root 'tools-venv\Scripts\pythonw.exe') "`"$(Join-Path $script:root 'switch.py')`" --start --open" -WorkingDirectory $script:root }
function Status {   # without waiting: a window that stands still looks broken
    if (-not $script:asked) { $script:asked = (New-Object Net.WebClient).DownloadStringTaskAsync('http://127.0.0.1:8787/status'); return $null }
    if (-not $script:asked.IsCompleted) { return $null }
    $done = $script:asked; $script:asked = $null
    if ($done.Status -eq 'RanToCompletion') { return ($done.Result | ConvertFrom-Json).power }
}

$go.Add_Click({ if ($script:page -in 'welcome', 'fail') { Install } else { $window.Close() } })
$again.Add_Click({ Show-Onyx })
$timer = New-Object Windows.Threading.DispatcherTimer -Property @{ Interval = [TimeSpan]::FromMilliseconds(400) }
$timer.Add_Tick({
    try {
        $script:beat++
        if ($script:page -in 'look', 'work') {
            $over = $script:job.Run.IsCompleted   # first this, then its last words
            $how = @{}; $problem = $null; $end = $false; $busy = $false
            foreach ($line in [IO.File]::ReadAllLines($file)) {
                $what, $name = $line -split '\|', 2
                switch ($what) { 'fail' { $problem = $name } 'end' { $end = $true } 'busy' { $busy = $true } default { if ($name) { $how[$name] = $what } } }
            }
            Draw $how
            if ($problem) { Fail $problem }
            elseif ($over -and $end -and $script:page -eq 'look') {
                $script:page = 'welcome'
                if ($busy) { Fail 'The installation is running already in another window.' }
                elseif ($Update) { Install }
                else { Tell 'Install Onyx' 'What is missing gets installed, under the terms of its makers. That is up to 500 MB. The models come after that.'; Buttons 'Install' $null }
            }
            elseif ($over -and $end) {
                $script:root = "$(Get-Content "$HOME\.codex\onyx-root.txt")".Trim()
                $script:page = 'start'; $script:beat = 0
                Tell 'Onyx is installed' 'Starting it...'
            }
            elseif ($over) { Fail "The installation ended too early. $($script:job.Shell.Streams.Error | Select-Object -Last 1)" }
        }
        elseif ($script:page -eq 'start') {
            $now = Status
            if ($now) {
                $script:page = 'ready'
                if ($now -eq 'setup') { Tell 'Onyx is installed' 'Your browser shows the rest: models, passcode and your other devices. If it did not open, press "Open the page".'; Buttons 'Close' 'Open the page' }
                else { Tell 'Onyx is installed' 'It is loading its model. You find Onyx in the start menu.'; Buttons 'Close' 'Open Onyx' }
                if ($Update) { Show-Onyx; $window.Close() }
            }
            elseif ($script:beat -gt 150) {   # a minute
                $log = Join-Path $script:root 'setup.log'
                Fail "Everything is installed, but Onyx does not start. $(if (Test-Path $log) { Get-Content $log -Tail 1 }) If your virus scanner reported something, look there first."
            }
        }
    } catch { Fail $_.Exception.Message }
    if ($Picture -and $script:page -ne 'look') {   # for the tests: what the window looks like
        $window.UpdateLayout()
        $all = $window.Content; $image = New-Object Windows.Media.Imaging.RenderTargetBitmap 540, 640, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
        $image.Render($all); $png = New-Object Windows.Media.Imaging.PngBitmapEncoder; $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($image))
        $to = [IO.File]::Create($Picture); $png.Save($to); $to.Close(); $window.Close()
    }
})
Work 'look' @('Look')
$timer.Start()
[void]$window.ShowDialog()
$timer.Stop()
if ($script:job -and -not $script:job.Run.IsCompleted) { $script:job.Shell.Stop() }
Remove-Item $file -ErrorAction SilentlyContinue
