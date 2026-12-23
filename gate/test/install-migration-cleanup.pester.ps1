#requires -Version 5.1
<#
Локальный запуск 10 сценариев безопасной очистки site-migration в install.ps1 через Pester (без fake1c.exe).
#>

$here = $PSScriptRoot
$ciRoot = Split-Path -Parent $here
$workRoot = Join-Path $env:TEMP ('ci-install-pester-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$utf8Bom = New-Object System.Text.UTF8Encoding($true)
$utf8 = New-Object System.Text.UTF8Encoding($false)
$TimeoutSec = 60

function Check {
    param([bool]$Condition, [string]$Message = 'Проверка не пройдена')
    if (-not $Condition) { throw $Message }
}

function ConvertTo-Psd1Local {
    param($Value)
    if ($null -eq $Value) { return '$null' }
    if ($Value -is [bool]) { if ($Value) { return '$true' } else { return '$false' } }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double]) { return [string]$Value }
    if ($Value -is [array]) { return '@(' + (@($Value | ForEach-Object { ConvertTo-Psd1Local $_ }) -join ', ') + ')' }
    return "'" + ([string]$Value).Replace("'", "''") + "'"
}

function New-Sandbox {
    param([string]$Name, [hashtable]$Config = @{})
    $dir = Join-Path $workRoot $Name
    foreach ($sub in @('bin', 'tools', 'inbox', 'fake')) { New-Item -ItemType Directory -Path (Join-Path $dir $sub) -Force | Out-Null }
    foreach ($script in @('common.ps1', 'meta-ib.ps1', 'run.ps1', 'ui.ps1', 'deploy-pipeline.ps1', 'stats.ps1', 'report.ps1', 'deploy.ps1', 'settings.ps1', 'nightly.ps1', 'unittests.ps1', 'unittests-cli.ps1', 'update.ps1', 'publish.ps1', 'operation-report.ps1', 'github.ps1', 'operations.ps1', 'delivery.ps1', 'delivery-parcel.ps1', 'delivery-worker.ps1', 'delivery-designer.ps1', 'delivery-git.ps1', 'erp-update.ps1', 'cluster-target.ps1', 'canary-users.ps1', 'locks.ps1', 'post-update.ps1', 'timeline.ps1', 'selfcheck-compare.ps1')) {
        $src = Join-Path $ciRoot $script
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            [IO.File]::Copy($src, (Join-Path $dir $script), $true)
        }
    }
    [IO.File]::WriteAllText((Join-Path $dir 'bin\1cv8.exe'), 'fake', $utf8)
    [IO.File]::WriteAllText((Join-Path $dir 'bin\1cv8c.exe'), 'fake', $utf8)
    [IO.File]::WriteAllText((Join-Path $dir 'tools\ВыполнитьПослеОбновления.epf'), 'fake', $utf8)
    [IO.File]::WriteAllText((Join-Path $dir 'tools\Канарейка.epf'), 'fake', $utf8)
    $settings = [ordered]@{
        File = (Join-Path $dir 'erp_temp_test')
        V8Bin = (Join-Path $dir 'bin')
        Extensions = @('Адаптация')
        ForbiddenBases = @('erp_base')
        CanaryUsers = @(@{ Name = '' })
        CanaryWaitSec = 0
        CanaryTimeoutSec = 30
        SelfCheckStartTimeoutSec = 30
        SelfCheckStallMin = 1
        SelfCheckTimeoutMin = 3
        ProcessingTimeoutSec = 30
        TimeoutLoadMin = 2
        TimeoutUpdateMin = 2
        TimeoutCheckMin = 2
        CheckUpdatesOnStartup = $false
    }
    foreach ($key in $Config.Keys) { $settings[$key] = $Config[$key] }
    $lines = @('@{') + @($settings.Keys | ForEach-Object { '    {0} = {1}' -f $_, (ConvertTo-Psd1Local $settings[$_]) }) + @('}')
    [IO.File]::WriteAllLines((Join-Path $dir 'config.psd1'), [string[]]$lines, $utf8Bom)
    New-Item -ItemType Directory -Path (Join-Path $dir 'erp_temp_test') -Force | Out-Null
    return $dir
}

function Find-LocalAnswer {
    param($Question, $Rules, $Used)
    for ($i = 0; $i -lt $Rules.Count; $i++) {
        if ($Used.Contains($i)) { continue }
        $rule = $Rules[$i]
        if ($rule.Kind -ne $Question.kind) { continue }
        if ($rule.ContainsKey('Header') -and ([string]$Question.header) -notmatch $rule.Header) { continue }
        [void]$Used.Add($i)
        $answer = @{}
        if ($rule.ContainsKey('Item')) {
            $items = @($Question.items)
            $answer['index'] = -1
            for ($k = 0; $k -lt $items.Count; $k++) { if ([string]$items[$k] -match $rule.Item) { $answer['index'] = $k; break } }
        }
        if ($rule.ContainsKey('Index')) { $answer['index'] = $rule.Index }
        if ($rule.ContainsKey('Yes')) { $answer['yes'] = [bool]$rule.Yes }
        return $answer
    }
    return $null
}

function Invoke-Script {
    param([string]$Sandbox, [string]$Script = 'run.ps1', [string]$Arguments = '', $Answers = @())
    $channel = Join-Path $Sandbox 'chan'
    New-Item -ItemType Directory -Path $channel -Force | Out-Null
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = 'powershell.exe'
    $info.Arguments = ('-NoProfile -ExecutionPolicy Bypass -File "{0}" {1} -UiChannel "{2}"' -f (Join-Path $Sandbox $Script), $Arguments, $channel)
    $info.WorkingDirectory = $Sandbox
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $info.StandardErrorEncoding = $utf8
    $process = [System.Diagnostics.Process]::Start($info)
    $errorTask = $process.StandardError.ReadToEndAsync()

    $lines = New-Object System.Collections.Generic.List[string]
    $used = New-Object System.Collections.Generic.HashSet[int]
    $rules = @($Answers)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $read = $process.StandardOutput.ReadLineAsync()
        while (-not $read.Wait(50)) {
            if ($watch.Elapsed.TotalSeconds -gt $TimeoutSec) { throw "Таймаут запуска $Script" }
        }
        $line = $read.Result
        if ($null -eq $line) { break }
        $lines.Add($line)
        if (-not $line.StartsWith('@@ui:')) { continue }
        $message = $null
        try { $message = $line.Substring(5) | ConvertFrom-Json } catch { continue }
        if (@('one', 'many', 'confirm', 'text', 'view') -notcontains [string]$message.kind) { continue }
        $answer = if ($message.kind -eq 'view') { @{} } else { Find-LocalAnswer -Question $message -Rules $rules -Used $used }
        if ($null -eq $answer) { $answer = @{ cancel = $true } }
        $answerFile = Join-Path $channel ('a-{0}.json' -f $message.id)
        [IO.File]::WriteAllText($answerFile + '.tmp', (ConvertTo-Json -InputObject $answer -Compress), $utf8)
        Move-Item -LiteralPath ($answerFile + '.tmp') -Destination $answerFile -Force
    }
    $process.WaitForExit(30000) | Out-Null
    $stderr = if ($errorTask.Wait(5000)) { $errorTask.Result } else { '' }
    return [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $lines.ToArray(); Stderr = $stderr }
}

$cases = @(. (Join-Path $here 'install-migration-cleanup.tests.ps1'))

Describe 'install.ps1 legacy site-migration cleanup (10 scenarios)' {
    foreach ($case in $cases) {
        It ("{0}: {1}" -f $case.Name, $case.Text) {
            & $case.Run $case.Name
        }
    }
}

if (Test-Path -LiteralPath $workRoot) {
    Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
}
