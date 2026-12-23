#requires -Version 5.1
function Invoke-TestModalProbe {
    param([string]$Name, $Log, $Operation = $null)
    . (Join-Path $ciRoot 'common.ps1')
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return }
    $dir = Join-Path $workRoot $Name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $scriptPath = Join-Path $dir ($Name + '-modal.ps1')
    $modalCode = @'
Add-Type -AssemblyName System.Windows.Forms
[void][System.Windows.Forms.MessageBox]::Show('BUSINESS-MODAL-540', 'PII-MODAL-837')
'@
    [IO.File]::WriteAllText($scriptPath, $modalCode, $utf8Bom)
    $script:GateShowWindows = $false
    $modalProc = $null
    $bystander = $null
    try {
        $bystander = Start-GateProcess -FilePath 'powershell.exe' -ArgumentLine '-NoProfile -Command "Start-Sleep -Seconds 30"' -Console
        $modalProc = Start-GateProcess -FilePath 'powershell.exe' -ArgumentLine ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $scriptPath)
        $null = $modalProc.Handle
        $found = $null
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while ($watch.Elapsed.TotalSeconds -lt 10) {
            $found = Get-GateModalBlocker -Process $modalProc
            if ($null -ne $found) { break }
            Start-Sleep -Milliseconds 150
        }
        Check ($null -ne $found) 'Модальный диалог на скрытом рабочем столе не распознан'
        if ($null -ne $found) {
            Check ($found.Summary -ceq 'modal-dialog/blocked') 'Требуется стабильный код диагностики'
            $probe = Get-GateModalBlocker -ProcessId $modalProc.Id
            Check ($probe.Signature -ceq $found.Signature) 'Проверка по PID потеряла окно'
            Check (($probe | ConvertTo-Json -Compress) -notmatch 'PII-MODAL|BUSINESS-MODAL') 'Текст диалога в объекте обнаружения'
            . (Join-Path $ciRoot 'ui.ps1')
            . (Join-Path $ciRoot 'operations.ps1')
            function Write-RunLog { param($Line) $Log.Add([string]$Line) }
            if ($null -eq $Operation) {
                $Operation = [pscustomobject]@{Dir=$dir; Name='run'; Next=0; LastTitle=''; FinalStatus=''}
            }
            $script:UiOperation = $Operation
            $result = @(Wait-UiProcess -Process $modalProc -TimeoutSec 6 -ModalWarnSec 1 -Title 'Самопроверка PRIVATE-STEP' 3>&1)
            $warning = @($result | Where-Object { $_ -is [Management.Automation.WarningRecord] })
            Check ($result[-1] -eq $false) 'Ожидался таймаут'
            $events = @(Get-ChildItem -LiteralPath $Operation.Dir -Filter '*-warn.json' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) })
            if ($events.Count -eq 1) {
                $eventData = $events[0] | ConvertFrom-Json
                Check ($eventData.PSObject.Properties['diagnostic'] -and $eventData.diagnostic.kind -ceq 'modal-dialog' -and $eventData.diagnostic.code -ceq 'blocked') 'Фильтр события потерял причину ожидания'
            }
            Check ($warning.Count -eq 1 -and $Log.Count -eq 1 -and $events.Count -eq 1) 'Ожидалось одно предупреждение в каждом канале'
            Check ($script:UiLastModalBlocker -ceq 'modal-dialog/blocked') 'Таймаут потерял код блокировки'
            $lines = @($warning) + $Log.ToArray() + $events + @($script:UiLastModalBlocker)
            Check (($lines -join ' ') -notmatch 'PII-MODAL|BUSINESS-MODAL|PRIVATE-STEP') 'В журнал, предупреждение или событие попали закрытые данные'
            Check (($Log -join ' ') -match 'modal-dialog/blocked') 'В журнале нет причины ожидания'
        }
        Stop-GateProcessTree -Process $modalProc -WaitMs 3000
        Check $modalProc.HasExited 'Зависшее дерево с модальным окном не остановлено'
        Check (-not $bystander.HasExited) 'Остановка дерева гейта затронула сторонний процесс'
    }
    finally {
        if ($null -ne $modalProc) { Stop-GateProcessTree -Process $modalProc -WaitMs 3000; $modalProc.Dispose() }
        if ($null -ne $bystander) { Stop-GateProcessTree -Process $bystander -WaitMs 3000; $bystander.Dispose() }
        $script:UiOperation = $null
        Close-GateBackgroundDesktop
    }
}

@(
    @{
        Name = 'bg-hidden-desktop-no-focus-steal'
        Text = 'GUI-процесс на скрытом рабочем столе не забирает фокус переднего окна, возвращает точный ExitCode и не оставляет хвостов.'
        Run = {
            param($Name)
            . (Join-Path $ciRoot 'common.ps1')
            if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return }
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BgFocusProbe {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
}
'@ -ErrorAction SilentlyContinue
            $dir = Join-Path $workRoot $Name
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $scriptPath = Join-Path $dir ($Name + '-gui.ps1')
            $readyPath = Join-Path $dir ($Name + '.ready')
            $guiCode = @'
Add-Type -AssemblyName System.Windows.Forms
$form = New-Object System.Windows.Forms.Form
$form.Text = 'HiddenFocusProbe'
$form.Width = 260
$form.Height = 140
$form.ShowInTaskbar = $true
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 900
$timer.Add_Tick({ $timer.Stop(); $form.Close() })
$form.Add_Shown({
    $form.Activate()
    [IO.File]::WriteAllText('__READY__', 'shown')
    $timer.Start()
})
[void]$form.ShowDialog()
exit 17
'@.Replace('__READY__', $readyPath.Replace("'", "''"))
            [IO.File]::WriteAllText($scriptPath, $guiCode, $utf8Bom)
            $script:GateShowWindows = $false
            $child = $null
            $focusStolen = $false
            try {
                $child = Start-GateProcess -FilePath 'powershell.exe' -ArgumentLine ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $scriptPath)
                $null = $child.Handle
                $watch = [Diagnostics.Stopwatch]::StartNew()
                while (-not $child.HasExited -and $watch.Elapsed.TotalSeconds -lt 15) {
                    $fg = [BgFocusProbe]::GetForegroundWindow()
                    if ($fg -ne [IntPtr]::Zero) {
                        [uint32]$fgPid = 0
                        $null = [BgFocusProbe]::GetWindowThreadProcessId($fg, [ref]$fgPid)
                        if ([int]$fgPid -eq $child.Id) { $focusStolen = $true }
                    }
                    Start-Sleep -Milliseconds 40
                }
                Check (-not $focusStolen) 'Дочернее GUI-окно перехватило фокус переднего окна'
                Check (Test-Path -LiteralPath $readyPath) 'GUI-окно на скрытом рабочем столе не показалось'
                Check $child.HasExited 'Дочерний GUI-процесс не завершился'
                $child.WaitForExit()
                Check ($child.ExitCode -eq 17) ("Неверный код выхода: ожидалось 17, получено {0}" -f $child.ExitCode)
            }
            finally {
                if ($null -ne $child) { Stop-GateProcessTree -Process $child -WaitMs 3000; $child.Dispose() }
                Close-GateBackgroundDesktop
            }
        }
    }
    @{
        Name = 'bg-modal-blocker-and-tree-kill'
        Text = 'Модальный диалог на скрытом рабочем столе распознаётся, таймаут снимает только своё дерево процессов и не трогает чужой процесс.'
        Run = {
            param($Name)
            $log = New-Object 'System.Collections.Generic.List[string]'
            Invoke-TestModalProbe $Name $log
        }
    }
    @{
        Name = 'bg-show-windows-mode'
        Text = 'Диагностический режим ShowWindows отключает создание скрытого рабочего стола.'
        Run = {
            param($Name)
            . (Join-Path $ciRoot 'common.ps1')
            $prevEnv = $env:CI_SHOW_WINDOWS
            try {
                Remove-Item Env:CI_SHOW_WINDOWS -ErrorAction SilentlyContinue
                $script:GateShowWindows = $false
                Check (-not (Test-GateShowWindows)) 'По умолчанию фоновый режим должен быть включён'
                $script:GateShowWindows = $true
                Check (Test-GateShowWindows) 'Флаг GateShowWindows должен включать видимые окна'
                Check ($null -eq (Initialize-GateBackgroundDesktop)) 'В режиме ShowWindows скрытый рабочий стол не создаётся'
                $script:GateShowWindows = $false
                $env:CI_SHOW_WINDOWS = '1'
                Check (Test-GateShowWindows) 'CI_SHOW_WINDOWS=1 должен включать видимые окна'
            }
            finally {
                $script:GateShowWindows = $false
                if ($null -eq $prevEnv) { Remove-Item Env:CI_SHOW_WINDOWS -ErrorAction SilentlyContinue }
                else { $env:CI_SHOW_WINDOWS = $prevEnv }
                Close-GateBackgroundDesktop
            }
        }
    }
    @{
        Name = 'bg-ui-operation-and-answered-protocol'
        Text = 'Initialize-Ui публикует уже заданную операцию, Set-UiOperation обновляет ID, Request-UiAnswer шлёт answered без секрета и сохраняет счётчик вопросов между вложенными скриптами.'
        Run = {
            param($Name)
            $dir = Join-Path $workRoot $Name
            $channel = Join-Path $dir 'ch'
            New-Item -ItemType Directory -Path $channel -Force | Out-Null
            $uiPath = Join-Path $ciRoot 'ui.ps1'
            $op1Dir = Join-Path $dir '20261223-100001-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
            $op2Dir = Join-Path $dir '20261223-100002-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
            $secretMarker = 'top-secret-answer-value'

            # 1. Операция задана до Initialize-Ui (как в deploy.ps1) и смена через Set-UiOperation.
            # 2. Секретный вопрос id=1: a-1.json удаляется, в вывод уходит answered без текста секрета.
            $script1 = Join-Path $dir 'step1.ps1'
            $code1 = @'
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
function Write-OperationEvent { param($Op, $Kind, $Data) }
$script:GateOperation = [pscustomobject]@{ Dir = '__OP1__' }
. '__UI__'
Initialize-Ui -Channel '__CH__'
Set-UiOperation ([pscustomobject]@{ Dir = '__OP2__' })
$ansPath = Join-Path '__CH__' 'a-1.json'
$null = Start-Job -ScriptBlock { param($p, $s) Start-Sleep -Milliseconds 350; [IO.File]::WriteAllText($p, ('{"text":"' + $s + '"}'), (New-Object System.Text.UTF8Encoding($false))) } -ArgumentList $ansPath, '__SECRET__'
$ans = Request-UiAnswer -Question @{ kind = 'text'; header = 'Секрет'; secret = $true }
Get-Job | Wait-Job -Timeout 5 | Remove-Job -Force -ErrorAction SilentlyContinue
if ([IO.File]::Exists($ansPath)) { throw 'a-1.json не удалён после чтения' }
if ([string]$ans.text -cne '__SECRET__') { throw 'не прочитан ответ' }
'@.Replace('__OP1__', $op1Dir.Replace("'", "''")).Replace('__OP2__', $op2Dir.Replace("'", "''")).Replace('__UI__', $uiPath.Replace("'", "''")).Replace('__CH__', $channel.Replace("'", "''")).Replace('__SECRET__', $secretMarker)
            [IO.File]::WriteAllText($script1, $code1, $utf8Bom)
            $out1 = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script1)
            Check ($LASTEXITCODE -eq 0) ("step1 завершился с кодом {0}: {1}" -f $LASTEXITCODE, ($out1 -join ' | '))
            $joined1 = $out1 -join "`n"
            Check ($joined1.Contains('"kind":"operation"') -and $joined1.Contains('20261223-100001-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')) 'Initialize-Ui не опубликовал заданную заранее операцию'
            Check ($joined1.Contains('20261223-100002-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')) 'Set-UiOperation не опубликовал новую операцию'
            $opIdText = [IO.File]::ReadAllText((Join-Path $channel 'operation.id'), [Text.Encoding]::UTF8).Trim()
            Check ($opIdText -ceq '20261223-100002-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb') ("operation.id содержит неверное значение: {0}" -f $opIdText)
            Check ($joined1.Contains('"kind":"answered"') -and $joined1.Contains('"id":1')) 'Request-UiAnswer не отправил событие answered для id=1'
            Check (-not $joined1.Contains($secretMarker)) 'секретный текст ответа утёк в вывод'

            # 3. Вложенный скрипт заново подключает ui.ps1 на том же канале: счётчик вопросов не сбрасывается в 1.
            $script2 = Join-Path $dir 'step2.ps1'
            $code2 = @'
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
function Write-OperationEvent { param($Op, $Kind, $Data) }
. '__UI__'
Initialize-Ui -Channel '__CH__'
$ansPath = Join-Path '__CH__' 'a-2.json'
$null = Start-Job -ScriptBlock { param($p) Start-Sleep -Milliseconds 350; [IO.File]::WriteAllText($p, '{"yes":true}', (New-Object System.Text.UTF8Encoding($false))) } -ArgumentList $ansPath
$ans = Request-UiAnswer -Question @{ kind = 'confirm'; header = 'Вложенный вопрос?'; yes = 'Да'; no = 'Нет' }
Get-Job | Wait-Job -Timeout 5 | Remove-Job -Force -ErrorAction SilentlyContinue
if (-not [bool]$ans.yes) { throw 'не прочитан ответ вложенного вопроса' }
'@.Replace('__UI__', $uiPath.Replace("'", "''")).Replace('__CH__', $channel.Replace("'", "''"))
            [IO.File]::WriteAllText($script2, $code2, $utf8Bom)
            $out2 = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script2)
            Check ($LASTEXITCODE -eq 0) ("step2 завершился с кодом {0}: {1}" -f $LASTEXITCODE, ($out2 -join ' | '))
            $joined2 = $out2 -join "`n"
            Check ($joined2.Contains('"id":2') -and $joined2.Contains('"kind":"answered"')) ("вопрос во вложенном скрипте должен получить id=2: {0}" -f $joined2)
        }
    }
    @{
        Name = 'bg-tests-no-console-window-contract'
        Text = 'Контракт тестов без окон: fake1c.exe собран с подсистемой GUI, а все ProcessStartInfo в gate/test/*.ps1 задают CreateNoWindow = $true.'
        Run = {
            param($Name)
            $testDir = Join-Path $ciRoot 'test'
            $violations = New-Object System.Collections.Generic.List[string]
            foreach ($file in @(Get-ChildItem -LiteralPath $testDir -Filter '*.ps1' -File)) {
                if ($file.Name -eq 'background-no-focus.tests.ps1') { continue }
                $lines = [IO.File]::ReadAllLines($file.FullName, $utf8)
                for ($i = 0; $i -lt $lines.Count; $i++) {
                    if ($lines[$i] -notmatch 'New-Object\s+(?:System\.)?Diagnostics\.ProcessStartInfo|\[(?:System\.)?Diagnostics\.ProcessStartInfo\]::new') { continue }
                    $end = [Math]::Min($lines.Count - 1, $i + 25)
                    $hasUseShellFalse = $false
                    $hasNoWindow = $false
                    for ($j = $i; $j -le $end; $j++) {
                        if ($lines[$j] -match 'UseShellExecute\s*=\s*\$false') { $hasUseShellFalse = $true }
                        if ($lines[$j] -match 'CreateNoWindow\s*=\s*\$true') { $hasNoWindow = $true }
                        if ($j -gt $i -and $lines[$j] -match 'Process\]::Start|\.Start\(') { break }
                    }
                    if ($hasUseShellFalse -and -not $hasNoWindow) {
                        $violations.Add(('{0}:{1}' -f $file.Name, ($i + 1)))
                    }
                }
            }
            Check ($violations.Count -eq 0) ('ProcessStartInfo без CreateNoWindow = $true: ' + ($violations -join ', '))
            if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and (Test-Path -LiteralPath $fakeExe)) {
                $bytes = [IO.File]::ReadAllBytes($fakeExe)
                $peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
                $subsystem = [BitConverter]::ToUInt16($bytes, $peOffset + 24 + 68)
                Check ($subsystem -eq 2) ("fake1c.exe должен иметь PE Subsystem=2 (WINDOWS_GUI), получено {0}. Собирай с -ldflags='-H=windowsgui'." -f $subsystem)
            }
        }
    }
    @{
        Name = 'bg-report-process-no-pipe-inherit'
        Text = 'Фоновый процесс отчётов не наследует перенаправленные stdout/stderr родителя, а Set-GhBranch и Watch-RunProgress безопасно переживают параллельные обновления ветки.'
        Run = {
            param($Name)
            if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return }
            $dir = Join-Path $workRoot $Name
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            foreach ($f in @('common.ps1', 'operation-report.ps1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $dir $f) -Force
            }
            $childPidFile = Join-Path $dir 'child.pid'
            $stubPublish = @'
[IO.File]::WriteAllText('__PID__', [string]$PID)
Start-Sleep -Seconds 12
Write-Output 'leaked-from-detached-child'
'@.Replace('__PID__', $childPidFile.Replace("'", "''"))
            [IO.File]::WriteAllText((Join-Path $dir 'publish.ps1'), $stubPublish, $utf8Bom)
            $cfgPath = Join-Path $dir 'config.psd1'
            [IO.File]::WriteAllText($cfgPath, "@{ RunReportRepo = 'owner/repo'; RunFilesRepo = 'owner/ext' }`r`n", $utf8Bom)

            $parentScript = Join-Path $dir 'parent.ps1'
            $parentCode = @'
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. '__COMMON__'
. '__REPORT__'
$script:GateShowWindows = $true
Start-GateReportProcess -Config '__CFG__' -Mode Pending
$watch = [Diagnostics.Stopwatch]::StartNew()
while (-not [IO.File]::Exists('__PID__') -and $watch.Elapsed.TotalSeconds -lt 5) {
    Start-Sleep -Milliseconds 50
}
Write-Output 'parent-done'
'@.Replace('__COMMON__', (Join-Path $dir 'common.ps1').Replace("'", "''")).Replace('__REPORT__', (Join-Path $dir 'operation-report.ps1').Replace("'", "''")).Replace('__CFG__', $cfgPath.Replace("'", "''")).Replace('__PID__', $childPidFile.Replace("'", "''"))
            [IO.File]::WriteAllText($parentScript, $parentCode, $utf8Bom)

            $detachedPid = 0
            $parentProc = $null
            try {
                $psi = New-Object System.Diagnostics.ProcessStartInfo('powershell.exe', ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $parentScript))
                $psi.UseShellExecute = $false
                $psi.CreateNoWindow = $true
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true
                $psi.StandardOutputEncoding = $utf8
                $psi.StandardErrorEncoding = $utf8
                $parentProc = [Diagnostics.Process]::Start($psi)
                $outTask = $parentProc.StandardOutput.ReadToEndAsync()
                $errTask = $parentProc.StandardError.ReadToEndAsync()
                $sw = [Diagnostics.Stopwatch]::StartNew()
                $eofDone = $outTask.Wait(6000)
                $parentExited = $parentProc.WaitForExit(2000)
                $elapsed = $sw.Elapsed.TotalSeconds
                if (Test-Path -LiteralPath $childPidFile) {
                    [void][int]::TryParse(([IO.File]::ReadAllText($childPidFile, $utf8)).Trim(), [ref]$detachedPid)
                }
                Check ($detachedPid -gt 0) 'Фоновый процесс publish.ps1 не стартовал'
                Check $parentExited 'Родительский процесс не завершился вовремя'
                Check $eofDone ("stdout родителя удерживался открытым дольше 6 с (прошло {0:N1} с) — дочерний процесс унаследовал канал" -f $elapsed)
                if ($eofDone) {
                    $stdout = $outTask.Result
                    Check ($stdout.Contains('parent-done')) 'Родитель не вывел маркер завершения'
                    Check (-not $stdout.Contains('leaked-from-detached-child')) 'Вывод фонового процесса утёк в stdout родителя'
                }
                $null = $errTask.Wait(1000)
            }
            finally {
                if ($detachedPid -gt 0) {
                    try { Stop-Process -Id $detachedPid -Force -ErrorAction SilentlyContinue } catch { }
                }
                if ($null -ne $parentProc) {
                    if (-not $parentProc.HasExited) { try { $parentProc.Kill() } catch { } }
                    $parentProc.Dispose()
                }
            }

            # Проверка блокировки refs.lock и повтора fast-forward в Watch-RunProgress
            $ghDir = Join-Path $dir 'fake-github'
            New-Item -ItemType Directory -Path $ghDir -Force | Out-Null
            $pubDir = Join-Path $dir 'pub'
            New-Item -ItemType Directory -Path $pubDir -Force | Out-Null
            foreach ($f in @('common.ps1', 'github.ps1', 'operation-report.ps1', 'publish.ps1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $pubDir $f) -Force
            }
            $emptyCfg = Join-Path $pubDir 'config.psd1'
            [IO.File]::WriteAllText($emptyCfg, "@{ RunReportRepo = '' }`r`n", $utf8Bom)
            $prevGh = $env:CI_FAKE_GITHUB
            $env:CI_FAKE_GITHUB = $ghDir
            try {
                . (Join-Path $pubDir 'github.ps1')
                $gh = New-GhContext -Repo 'owner/ext' -Token ''
                $seed = New-GhCommit -Gh $gh -Parent '' -Changes @([pscustomobject]@{ Path = 'README.md'; Bytes = $utf8.GetBytes('seed') }) -Message 'seed'
                Set-GhBranch -Gh $gh -Branch 'main' -Sha $seed -Create
                $initRuns = New-GhCommit -Gh $gh -Parent '' -Changes @([pscustomobject]@{ Path = 'init.txt'; Bytes = $utf8.GetBytes('ok') }) -Message 'init'
                Set-GhBranch -Gh $gh -Branch 'gate-runs' -Sha $initRuns -Create

                $jobs = @()
                foreach ($prefix in @('a', 'b')) {
                    $jobs += Start-Job -ArgumentList $pubDir, $ghDir, $prefix -ScriptBlock {
                        param($pDir, $fakeDir, $pref)
                        $env:CI_FAKE_GITHUB = $fakeDir
                        $enc = New-Object System.Text.UTF8Encoding($false)
                        . (Join-Path $pDir 'github.ps1')
                        $ctx = New-GhContext -Repo 'owner/ext' -Token ''
                        for ($i = 1; $i -le 4; $i++) {
                            $chg = [pscustomobject]@{ Path = ('{0}/{1}.txt' -f $pref, $i); Bytes = $enc.GetBytes("$pref-$i") }
                            $ok = $false
                            for ($t = 1; $t -le 30; $t++) {
                                $h = Get-GhHead -Gh $ctx -Branch 'gate-runs'
                                $c = New-GhCommit -Gh $ctx -Parent $h.Sha -Changes @($chg) -Message "$pref-$i"
                                try {
                                    Set-GhBranch -Gh $ctx -Branch 'gate-runs' -Sha $c
                                    $ok = $true
                                    break
                                }
                                catch {
                                    if ($_.Exception.Message -notmatch 'не перематывается вперёд') { throw }
                                }
                            }
                            if (-not $ok) { throw "Не удалось записать $pref/$i.txt после 30 попыток" }
                        }
                    }
                }
                Wait-Job -Job $jobs -Timeout 30 | Out-Null
                foreach ($j in $jobs) {
                    Check ($j.State -eq 'Completed') ("Параллельная запись в fake-github завершилась со статусом {0}" -f $j.State)
                    $null = Receive-Job -Job $j -ErrorAction Stop
                }
                Remove-Job -Job $jobs -Force
                $finalHead = (Get-GhHead -Gh $gh -Branch 'gate-runs').Sha
                $finalFiles = (Read-GhFakeCommit $gh $finalHead).Files
                foreach ($prefix in @('a', 'b')) {
                    for ($i = 1; $i -le 4; $i++) {
                        $k = '{0}/{1}.txt' -f $prefix, $i
                        Check ($finalFiles.ContainsKey($k)) ("Потерян конкурентный коммит {0}" -f $k)
                    }
                }

                # Watch-RunProgress переживает гонку fast-forward и сохраняет и runs/<id>/report.txt, и live/<id>.txt
                $watchId = '20261223-120000'
                $watchDir = Join-Path $dir ('runs\' + $watchId)
                New-Item -ItemType Directory -Path $watchDir -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $watchDir 'operation-route.txt'), 'owner/ext|gate-runs', $utf8Bom)
                [IO.File]::WriteAllText((Join-Path $watchDir 'pid.txt'), ('{0}|{1}' -f $PID, (Get-Process -Id $PID).StartTime.ToString('o')), $utf8Bom)
                [IO.File]::WriteAllLines((Join-Path $watchDir 'run.log'), @('12:00:00 Началась проверка'), $utf8Bom)
                $watchScript = Join-Path $dir 'watch-race.ps1'
                $watchCode = @'
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$env:CI_FAKE_GITHUB = '__GH__'
. '__PUB__' -Config '__CFG__'
function Get-PublishToken { param([string]$PassFile) return '' }
$script:RealSetGhBranch = (Get-Command Set-GhBranch -CommandType Function).ScriptBlock
$script:WatchRaceLeft = 2
function Set-GhBranch {
    param($Gh, [string]$Branch, [string]$Sha, [switch]$Create, [switch]$Force)
    if ($Branch -eq 'gate-runs' -and -not $Create -and $script:WatchRaceLeft -gt 0) {
        $script:WatchRaceLeft--
        $cur = (Get-GhHead -Gh $Gh -Branch 'gate-runs').Sha
        $other = New-GhCommit -Gh $Gh -Parent $cur -Changes @([pscustomobject]@{ Path = ('runs/__ID__/report.txt'); Bytes = [Text.Encoding]::UTF8.GetBytes('report-' + $script:WatchRaceLeft) }) -Message 'race'
        & $script:RealSetGhBranch -Gh $Gh -Branch 'gate-runs' -Sha $other
        throw 'подставной GitHub: gate-runs не перематывается вперёд'
    }
    & $script:RealSetGhBranch -Gh $Gh -Branch $Branch -Sha $Sha -Create:$Create -Force:$Force
}
function Start-Sleep { param([int]$Seconds = 0, [int]$Milliseconds = 0) if ($Seconds -ge 60) { throw 'stop-watch-loop' } }
try { Watch-RunProgress -Dir '__WDIR__' -Settings @{ RunFilesRepo = 'owner/ext'; RunFilesBranch = 'gate-runs' } }
catch { if ($_.Exception.Message -ne 'stop-watch-loop') { throw } }
if ($script:WatchRaceLeft -ne 0) { throw ('Не сработала проверка гонки: осталось ' + $script:WatchRaceLeft) }
'@.Replace('__GH__', $ghDir.Replace("'", "''")).Replace('__PUB__', (Join-Path $pubDir 'publish.ps1').Replace("'", "''")).Replace('__CFG__', $emptyCfg.Replace("'", "''")).Replace('__ID__', $watchId).Replace('__WDIR__', $watchDir.Replace("'", "''"))
                [IO.File]::WriteAllText($watchScript, $watchCode, $utf8Bom)
                $watchOut = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $watchScript)
                Check ($LASTEXITCODE -eq 0) ("watch-race завершился с кодом {0}: {1}" -f $LASTEXITCODE, ($watchOut -join ' | '))
                $afterHead = (Get-GhHead -Gh $gh -Branch 'gate-runs').Sha
                $afterFiles = (Read-GhFakeCommit $gh $afterHead).Files
                Check ($afterFiles.ContainsKey('runs/' + $watchId + '/report.txt')) 'Ветка потеряла runs/<id>/report.txt после гонки с Watch-RunProgress'
                Check ($afterFiles.ContainsKey('live/' + $watchId + '.txt')) 'Watch-RunProgress не дослал live/<id>.txt после повтора fast-forward'
            }
            finally {
                if ($null -eq $prevGh) { Remove-Item Env:CI_FAKE_GITHUB -ErrorAction SilentlyContinue }
                else { $env:CI_FAKE_GITHUB = $prevGh }
            }
        }
    }
)
