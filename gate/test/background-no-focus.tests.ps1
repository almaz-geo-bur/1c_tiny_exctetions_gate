#requires -Version 5.1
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
            . (Join-Path $ciRoot 'common.ps1')
            if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return }
            $dir = Join-Path $workRoot $Name
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $scriptPath = Join-Path $dir ($Name + '-modal.ps1')
            $modalCode = @'
Add-Type -AssemblyName System.Windows.Forms
[void][System.Windows.Forms.MessageBox]::Show('ModalBlockerSampleText', 'ModalBlockerTitle')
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
                    Check ($found.Title -match 'ModalBlockerTitle') ("Неожиданный заголовок модального окна: {0}" -f $found.Title)
                    Check ($found.Text -match 'ModalBlockerSampleText') ("Неожиданный текст модального окна: {0}" -f $found.Text)
                }
                Stop-GateProcessTree -Process $modalProc -WaitMs 3000
                Check $modalProc.HasExited 'Зависшее дерево с модальным окном не остановлено'
                Check (-not $bystander.HasExited) 'Остановка дерева гейта затронула сторонний процесс'
            }
            finally {
                if ($null -ne $modalProc) { Stop-GateProcessTree -Process $modalProc -WaitMs 3000; $modalProc.Dispose() }
                if ($null -ne $bystander) { Stop-GateProcessTree -Process $bystander -WaitMs 3000; $bystander.Dispose() }
                Close-GateBackgroundDesktop
            }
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
)
