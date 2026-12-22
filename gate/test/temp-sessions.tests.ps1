#requires -Version 5.1
# Подставной кластер. Переводим часы только в копии run.ps1 после записи будущей блокировки.
function New-TempSessionCase {
    param([string]$CaseName, [int]$Advance = 601)
    $sb = New-Sandbox $CaseName -Config @{ File = ''; Server = 'fake'; Base = 'erp_temp_test'; UnlockCode = '123' }
    Use-ErpFakeAgent $sb
    $path = Join-Path $sb 'run.ps1'
    $code = [IO.File]::ReadAllText($path)
    $code = $code.Replace('function Get-TestLockTime { Get-Date }', ('function Get-TestLockTime { (Get-Date).AddSeconds(' + $Advance + ') }'))
    $invoke = '$result = Invoke-V8 -Exe $v8 -Arguments $argList -TimeoutSec $TimeoutSec -Title $Title'
    $code = $code.Replace($invoke, 'Write-FakeComLog $env:CI_FAKE_COM ("Designer " + $Command[0]); ' + $invoke)
    [IO.File]::WriteAllText($path, $code, $utf8Bom)
    $file = Add-InboxFile $sb 'erp_temp_Адаптация_20261210.cfe'
    $com = New-ComState -Sessions @(
        @{ id = 4; base = 'erp_temp_test'; app = '1CV8C'; user = 'UserA'; host = 'pc1' },
        @{ id = 7; base = 'erp_temp_test'; app = '1CV8C'; user = 'UserB'; host = 'pc2' },
        @{ id = 5; base = 'erp_base'; app = '1CV8C'; user = 'Other'; host = 'pc3' })
    return @{
        Sandbox = $sb; Com = $com; Arguments = ('-Kit "{0}" -OnNotGreen Keep' -f $file)
        Answers = @(
            @{ Kind = 'one'; Header = 'есть сеансы'; Item = '^Предупредить пользователей.*10 мин' },
            @{ Kind = 'text'; Header = 'На сколько минут'; Text = '0' },
            @{ Kind = 'text'; Header = 'На сколько минут'; Text = '17' },
            @{ Kind = 'one'; Header = 'Предупреждение.*erp_temp_test'; Wait = $true })
    }
}

# В копии гейта имитируем открытие COMConsole при чтении свойств рабочего процесса.
# Маркером владеет конкретное соединение. У чужой консоли могут совпасть имя и компьютер.
function Enable-WorkerConsoleCase {
    param($Params)
    $Params.Com.workerConsoleId = 70
    $path = Join-Path $Params.Sandbox 'run.ps1'
    $code = [IO.File]::ReadAllText($path)
    $code = $code.Replace('[Runtime.InteropServices.Marshal]::IsComObject($value)', '$value.PSObject.Properties["ConsoleId"]')
    $code = $code.Replace('[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($value)', 'Close-FakeWorkerConsole $value')
    [IO.File]::WriteAllText($path, $code, $utf8Bom)
}

# Новая служебная консоль появляется только после предупреждения, когда список
# разрешённых сеансов уже определён. Подменяем запрет после реального ожидания.
function Enable-LockReplacementAfterWait {
    param($Params, [switch]$NewSession)
    $Params.Com.sessions = @(
        @{ id = 7; base = 'erp_temp_test'; app = '1CV8C'; user = 'BeforeWarning'; host = 'pc1' },
        @{ id = 5; base = 'erp_base'; app = '1CV8C'; user = 'Other'; host = 'pc3' })
    $path = Join-Path $Params.Sandbox 'run.ps1'
    $code = [IO.File]::ReadAllText($path)
    $start = $code.IndexOf('function Wait-TestSessionExit {')
    $enter = $code.IndexOf('$lastCount = -1', $start)
    $sleep = 'Start-Sleep -Milliseconds 500'
    $pause = $code.IndexOf($sleep, $enter)
    $onEnter = @'
    $fake = Read-FakeComState $env:CI_FAKE_COM
    $fake.sessions = @($fake.sessions | Where-Object { $_.id -ne 7 }) + @(
        [pscustomobject]@{ id=8; base="erp_temp_test"; app="COMConsole"; user="Svc"; host="srv1"; remainingReads=1 })
    Save-FakeComState $env:CI_FAKE_COM $fake
    Write-FakeComLog $env:CI_FAKE_COM 'AfterWarningConsole'
'@
    $onWake = @'
            $fake = Read-FakeComState $env:CI_FAKE_COM
            if ($fake.bases.erp_temp_test.permissionCode -ne 'other') {
                if (ADD_CLIENT) {
                    $fake.sessions = @($fake.sessions) + @(
                        [pscustomobject]@{ id=9; base="erp_temp_test"; app="1CV8C"; user="NewUser"; host="pc9"; started="17.11.2026 10:02:00" })
                }
                $fake.bases.erp_temp_test.permissionCode = 'other'
                $fake.bases.erp_temp_test.deniedMessage = 'OtherLock'
                Save-FakeComState $env:CI_FAKE_COM $fake
                Write-FakeComLog $env:CI_FAKE_COM 'ReplacedAfterWait'
            }
'@
    $code = $code.Insert($pause + $sleep.Length, [Environment]::NewLine + $onWake.Replace('ADD_CLIENT', ('$' + $NewSession.IsPresent)))
    $code = $code.Insert($enter, $onEnter + [Environment]::NewLine + '    ')
    [IO.File]::WriteAllText($path, $code, $utf8Bom)
}

function New-TempAutoTerminateCase {
    param([string]$CaseName)
    $sb = New-Sandbox $CaseName -Config @{ File = ''; Server = 'fake'; Base = 'erp_temp_test'; UnlockCode = '123'; AutoTerminateTempUsers = @('BotUser') }
    Use-ErpFakeAgent $sb
    $path = Join-Path $sb 'run.ps1'
    $code = [IO.File]::ReadAllText($path)
    $invoke = '$result = Invoke-V8 -Exe $v8 -Arguments $argList -TimeoutSec $TimeoutSec -Title $Title'
    $code = $code.Replace($invoke, 'Write-FakeComLog $env:CI_FAKE_COM ("Designer " + $Command[0]); ' + $invoke)
    [IO.File]::WriteAllText($path, $code, $utf8Bom)
    $file = Add-InboxFile $sb 'erp_temp_Адаптация_20261210.cfe'
    $com = New-ComState -Sessions @(
        @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1' },
        @{ id = 13; base = 'erp_base'; app = '1CV8C'; user = 'ProdUser'; host = 'pc3' })
    return @{ Sandbox = $sb; Com = $com; Arguments = ('-Kit "{0}" -OnNotGreen Keep' -f $file); Answers = @() }
}


@(
    @{
        Name = 'gate-temp-sessions-console-linger'
        Text = 'каждая собственная консоль исчезает после двух чтений, в том числе при заключительной проверке'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.workerDelayReads = 2
            $path = Join-Path $params.Sandbox 'run.ps1'
            $code = [IO.File]::ReadAllText($path).Replace('Wait-TestSessionExit -Link $link', 'Wait-TestSessionExit -Link $link -TimeoutSec 6')
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (($r.ComLog -join ' ') -match 'TerminateSession 7 .*PendingSession .*Designer /LoadCfg .*PendingSession .*Designer /UpdateDBCfg') 'не дождались своей консоли перед обеими командами'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 2) 'служебный сеанс отключён принудительно'
            Check (@($r.ComState.sessions).Count -eq 1 -and $r.ComState.sessions[0].id -eq 5) 'в базе остались сеансы гейта'
        }
    },
    @{
        Name = 'gate-temp-sessions-console-empty'
        Text = 'пустая база остаётся пустой после чтения свойств, проверка гейта не вызывает отключения'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @()
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Terminate'
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -match 'OpenWorker 71 .*CloseWorker 71 .*Designer /LoadCfg' -and $log -notmatch 'TerminateSession|sessionsDenied=1') 'гейт принял свою консоль за пользователя'
            Check (@($r.ComState.sessions).Count -eq 0) 'после проверки осталась собственная консоль'
        }
    },
    @{
        Name = 'gate-temp-sessions-console-late'
        Text = 'новую консоль после отключения не трогаем, дожидаемся выхода и только тогда загружаем'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            Enable-WorkerConsoleCase $params
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $inject = 'if ($Session.SessionID -eq 7) { $left += [pscustomobject]@{ id=99; base="erp_temp_test"; app="COMConsole"; user="UserB"; host="pc2"; remainingReads=2 } }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $code = [IO.File]::ReadAllText($path).Replace($save, ($inject + '; ' + $save))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -match 'TerminateSession 7 .*PendingSession 99 (?:(?!OpenWorker).)*PendingSession 99 .*CloseWorker .*Designer /LoadCfg') 'не дождались выхода через агент без повторного подключения'
            Check ($log -notmatch 'TerminateSession 99') 'завершили новую консоль'
        }
    },
    @{
        Name = 'gate-temp-sessions-console-warn'
        Text = 'после предупреждения гейт освобождает свои соединения, чужая консоль с тем же именем попадает в обычный список'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.sessions[1].app = 'COMConsole'
            $params.Com.terminateDelayReads = 1
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -match 'sessionsDenied=1 .*TerminateSession 4 .*TerminateSession 7 .*PendingSession 7 .*Designer /LoadCfg .*Designer /UpdateDBCfg .*sessionsDenied=0 ') 'порядок завершения сеансов и загрузки нарушен'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 2) 'свои соединения гейт должен закрывать сам'
            $open = 0
            foreach ($line in $r.ComLog) {
                if ($line -match 'OpenWorker ') { $open++ }
                if ($line -match 'CloseWorker ') { $open-- }
                if ($line -match 'Designer |TerminateSession |PendingSession ') { Check ($open -eq 0) "Собственная консоль открыта при $line" }
            }
            Check ($open -eq 0 -and $log -match 'OpenWorker 71') 'собственная консоль не освобождена'
        }
    },
    @{
        Name = 'gate-temp-sessions-confirm-expiry'
        Text = 'пока кластер завершал сеансы, время закрытия истекло. Гейт не продлевает запрет и не загружает комплект'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Com.terminateDelayReads = 1
            $path = Join-Path $params.Sandbox 'run.ps1'
            $code = [IO.File]::ReadAllText($path).Replace('(Get-Date).AddSeconds(601)', @'
$log = Join-Path (Split-Path $env:CI_FAKE_COM) 'com.log'
if (Test-Path $log) {
    if ([IO.File]::ReadAllText($log) -match 'PendingSession') { return (Get-Date).AddSeconds(1700) }
}
(Get-Date).AddSeconds(601)
'@)
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and $report -match 'Время блокировки за пределами') 'проигнорировали истечение срока'
            Check (($r.ComLog -join ' ') -match 'PendingSession.*sessionsDenied=0 ' -and ($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'не сняли запрет или начали загрузку'
        }
    },
    @{
        Name = 'gate-temp-sessions-confirm-new'
        Text = 'под запретом кластер показал ещё один клиент после команды завершения. Его тоже отключаем до записи'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $inject = 'if ($Session.SessionID -eq 7) { $left += [pscustomobject]@{ id=9; base="erp_temp_test"; app="1CV8C"; user="Late"; host="pc4" } }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $code = [IO.File]::ReadAllText($path).Replace($save, ($inject + '; ' + $save))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (($r.ComLog -join ' ') -match 'TerminateSession 7 .*TerminateSession 9 .*Designer /LoadCfg .*sessionsDenied=0 ') 'пропустили поздно показанный сеанс или не сняли запрет'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 3) 'повторно отключили один из сеансов'
        }
    },
    @{
        Name = 'gate-temp-sessions-confirm-delay'
        Text = 'команды приняты, два чтения ещё возвращают старые сеансы, затем загрузка без повторного отключения'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Com.terminateDelayReads = 2
            $params.Com.failReadsAfterTerminate = 1
            $params.Com.sessions[1].app = 'COMConsole'
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -match 'TerminateSession 4 .*TerminateSession 7 .*PendingSession 7 .*PendingSession 7 .*Designer /LoadCfg .*sessionsDenied=0 .*Designer /Check') 'не дождались исчезновения сеансов перед загрузкой'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 2) 'повторно отключали сеансы'
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($report -match 'Повторяю проверку' -and $report -match 'команда завершения принята' -and $report -match 'сеансов не осталось') 'нет раздельного подтверждения команды и выхода'
        }
    },
    @{
        Name = 'gate-temp-sessions-confirm-timeout'
        Text = 'при зависшем сеансе гейт указывает номера, открывает вход и не загружает комплект'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Com.terminateDelayReads = 9999
            $params.Com.sessions[1].app = 'COMConsole'
            $path = Join-Path $params.Sandbox 'run.ps1'
            $code = [IO.File]::ReadAllText($path).Replace('Wait-TestSessionExit -Link $link', 'Wait-TestSessionExit -Link $link -TimeoutSec 1')
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and -not $r.TimedOut -and $report -match 'остались сеансы.*4, 7') 'не показаны оставшиеся сеансы'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg' -and -not $r.ComState.bases.erp_temp_test.sessionsDenied) 'начали загрузку или оставили запрет входа'
        }
    },
    @{
        Name = 'gate-temp-sessions-confirm-error'
        Text = 'если нельзя прочитать список после отключения, гейт сообщает об ошибке чтения и освобождает базу'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Com.failReadsAfterTerminate = 3
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and -not $r.TimedOut -and $report -match 'Не удалось прочитать сеансы.*Список сеансов временно недоступен') 'ошибка чтения потеряна'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg' -and -not $r.ComState.bases.erp_temp_test.sessionsDenied) 'начали загрузку или оставили запрет входа'
        }
    },
    @{
        Name = 'gate-temp-sessions-stale-race'
        Text = 'пока вводили срок, другой оператор запланировал окно. Ничего не перезаписываем и даём выбор'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $base = $params.Com.bases.erp_temp_test
            $base.scheduledJobsDenied = $true
            $base.sessionsDenied = $true
            $base.deniedFrom = (Get-Date).AddDays(-3).ToString('s')
            $base.deniedTo = (Get-Date).AddDays(-2).ToString('s')
            $params.Answers[3] = @{ Kind='one'; Header='Блокировка входа.*запланирован'; Item='^Остановить прогон' }
            $path = Join-Path $params.Sandbox 'run.ps1'
            $beforeWrite = '$plan = New-GateTempWarning $tempWarnMinutes $minutes'
            $inject = '$m=Read-FakeComState $env:CI_FAKE_COM; $b=$m.bases.erp_temp_test; $b.deniedFrom=(Get-Date).AddMinutes(5).ToString("s"); $b.deniedTo=(Get-Date).AddHours(1).ToString("s"); $b.deniedMessage="Scheduled"; Save-FakeComState $env:CI_FAKE_COM $m'
            $code = [IO.File]::ReadAllText($path).Replace($beforeWrite, ($beforeWrite + '; ' + $inject))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check ($r.ExitCode -ne 0 -and -not $r.Unexpected.Count -and -not $r.UnusedAnswers) 'не предложен выбор при смене блокировки'
            Check ($r.ComState.bases.erp_temp_test.deniedMessage -eq 'Scheduled' -and ($r.ComLog -join ' ') -notmatch 'UpdateInfoBase|TerminateSession|Designer /LoadCfg') 'изменили будущую блокировку или начали загрузку'
        }
    },
    @{
        Name = 'gate-temp-sessions-stale-resume'
        Text = 'после обновления гейта продолжаем остановленный прогон с загрузки, без новой самопроверки до загрузки и без нового копирования'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $original = $params.Answers
            $params.Answers = @(@{ Kind='one'; Header='есть сеансы'; Item='^Выйти' })
            $first = Invoke-Script @params
            $file = Join-Path $first.RunDir 'resume.json'
            $state = [IO.File]::ReadAllText($file) | ConvertFrom-Json
            Check ($first.ExitCode -ne 0 -and $state.phases.before.state -eq 'done' -and $state.phases.backup.state -eq 'done') 'до остановки не сохранены этапы'
            $state.gateVersion = '20261214.102318'
            [IO.File]::WriteAllText($file, (ConvertTo-Json $state -Depth 20), $utf8Bom)
            $params.Arguments = '-Resume last -FromStep load -OnNotGreen Keep'
            $params.Answers = $original
            $base = $params.Com.bases.erp_temp_test
            $base.scheduledJobsDenied = $true
            $base.sessionsDenied = $true
            $base.deniedFrom = (Get-Date).AddDays(-3).ToString('s')
            $base.deniedTo = (Get-Date).AddDays(-2).ToString('s')
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = @($r.ComLog | Select-Object -Skip @($first.ComLog).Count) -join ' '
            Check ($log -notmatch 'Designer /DumpCfg' -and $log -match 'sessionsDenied=1 .*17 мин.*Designer /LoadCfg .*sessionsDenied=0 ') 'потеряли копию или не обновили базу'
            $next = [IO.File]::ReadAllText((Join-Path $r.RunDir 'resume.json')) | ConvertFrom-Json
            Check ($next.phases.before.from -eq $state.runId -and $next.phases.backup.from -eq $state.runId) 'готовые этапы выполнены повторно'
        }
    },
    @{
        Name = 'gate-temp-sessions-stale-load'
        Text = 'старый флажок с истёкшим сроком заменяется за одну запись и после обновления не возвращается'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $base = $params.Com.bases.erp_temp_test
            $base.scheduledJobsDenied = $true
            $base.sessionsDenied = $true
            $base.deniedFrom = (Get-Date).AddDays(-12).Date.AddHours(4).ToString('s')
            $base.deniedTo = (Get-Date).AddDays(-12).Date.AddHours(8).ToString('s')
            $base.deniedMessage = 'Окно закончилось'
            $base.permissionCode = 'prior'
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -match 'Designer /DumpCfg .*sessionsDenied=1 .*17 мин.*TerminateSession 4 .*TerminateSession 7 .*Designer /LoadCfg .*Designer /UpdateDBCfg .*sessionsDenied=0 .*Designer /Check') 'старый запрет помешал предупреждению или нарушен порядок открытия'
            Check (@($r.ComLog | Where-Object { $_ -match 'UpdateInfoBase erp_temp_test' }).Count -eq 2) 'ожидали только запись предупреждения и снятие, без промежуточного сброса'
            $after = $r.ComState.bases.erp_temp_test
            Check (-not $after.sessionsDenied -and $after.scheduledJobsDenied -and $after.permissionCode -eq 'prior') 'неверное восстановление параметров тестовой базы'
            Check ($log -notmatch 'UpdateInfoBase erp_base|TerminateSession 5') 'затронута другая база'
        }
    },
    @{
        Name = 'gate-temp-sessions-stale-manual'
        Text = 'предупреждение доступно в ручном меню при истёкшем сроке, отмена не включает старый запрет'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config $deployConfig
            $com = New-ComState
            $base = $com.bases.erp_temp_test
            $base.sessionsDenied = $true
            $base.deniedFrom = (Get-Date).AddDays(-3).ToString('s')
            $base.deniedTo = (Get-Date).AddDays(-2).ToString('s')
            $r = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-ManualLocks -LocksBase Temp' -Com $com -Answers @(
                @{ Kind = 'one'; Header = 'Блокировки erp_temp_test'; Item = '^Предупредить пользователей' },
                @{ Kind = 'text'; Header = 'На сколько минут'; Text = '7' },
                @{ Kind = 'one'; Header = 'Вход в erp_temp_test'; Cancel = $true },
                @{ Kind = 'one'; Header = 'Блокировки erp_temp_test'; Item = '^Готово' })
            Check-DeployCommon $r
            Check ($r.ExitCode -eq 0 -and ($r.ComLog -join ' ') -match 'sessionsDenied=1 .*7 мин.*sessionsDenied=0 ' -and -not $r.ComState.bases.erp_temp_test.sessionsDenied) 'старый запрет не заменён или включился снова'
        }
    },
    @{
        Name = 'gate-temp-sessions-stale-boundaries'
        Text = 'даты из остановленного прогона и защита бессрочного, будущего, некорректного и чужого запретов'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            . (Join-Path $sb 'locks.ps1')
            $now = [datetime]'2026-12-14T11:02:30'
            $info = [pscustomobject]@{ SessionsDenied=$true; DeniedFrom=[datetime]'2026-12-02T04:21:24'; DeniedTo=[datetime]'2026-12-02T08:00:00'; PermissionCode='prior'; DeniedMessage='Старое окно' }
            Check ((Get-GateSessionPeriod $info $now) -eq 'Expired') 'запрет от 2 декабря не признан закончившимся'
            Check ((Get-GateSessionPeriod $info $info.DeniedTo) -ne 'Expired') 'преждевременная замена на граничной секунде'
            foreach ($value in @($null, [datetime]::MinValue, [datetime]'0100-01-01', '', 'ошибка', $now.AddDays(1), $info.DeniedFrom.AddMinutes(-1))) {
                $info.DeniedTo = $value
                Check ((Get-GateSessionPeriod $info $now) -notin @('Expired','Open')) 'не подтверждено окончание запрета, а замена разрешена'
            }
            $info.DeniedFrom = $now.AddMinutes(1)
            Check ((Get-GateSessionPeriod $info $now) -ne 'Expired') 'будущий запрет принят за истёкший'
            $info.DeniedTo = $now.AddHours(2)
            Check ((Get-GateSessionPeriod $info $now) -eq 'Scheduled') 'будущий запрет не распознан'
            $info.DeniedFrom = $now.AddHours(-2)
            Check ((Get-GateSessionPeriod $info $now) -eq 'Active') 'действующий запрет не распознан'
            $info.DeniedFrom = (Get-Date).AddDays(-3)
            $info.DeniedTo = (Get-Date).AddDays(-2)
            $state = New-GateLockState
            $refused = $false
            try { Set-GateSessionLock $state $null $now $now.AddMinutes(10) 'test' 'Проверка' { $info } }
            catch { $refused = $_.Exception.Message -like '*уже установлена*' }
            Check ($refused -and -not $state.Expected.Count -and $info.PermissionCode -eq 'prior') 'вне тестового режима истёкшую запись изменили'
        }
    },
    @{
        Name = 'gate-temp-sessions-stale-retry'
        Text = 'при конфликте можно дождаться освобождения базы, перечитать сеансы и продолжить с готовой копией'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $base = $params.Com.bases.erp_temp_test
            $base.scheduledJobsDenied = $true
            $base.sessionsDenied = $true
            $base.deniedFrom = (Get-Date).AddMinutes(-25).ToString('s')
            $base.deniedTo = (Get-Date).AddMinutes(20).ToString('s')
            $params.Answers = @(@{ Kind='one'; Header='Блокировка входа.*erp_temp_test'; Item='^Проверить ещё раз' }) + $params.Answers
            # Имитируем снятие владельцем при перепроверке. Повторить резервное копирование нельзя.
            $path = Join-Path $params.Sandbox 'run.ps1'
            $ask = '$answer = Read-UiChoice @conflictQuestion'
            $release = '$mock = Read-FakeComState $env:CI_FAKE_COM; $mock.bases.erp_temp_test.sessionsDenied = $false; Save-FakeComState $env:CI_FAKE_COM $mock'
            $code = [IO.File]::ReadAllText($path).Replace($ask, ($ask + '; ' + $release))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (@($r.ComLog | Where-Object { $_ -match 'Designer /DumpCfg' }).Count -eq 1) 'при повторе потеряна готовая копия'
            Check (($r.ComLog -join ' ') -match 'sessionsDenied=1 .*17 мин.*TerminateSession 4 .*Designer /LoadCfg .*sessionsDenied=0 ') 'после освобождения не продолжили с предупреждением'
        }
    },
    @{
        Name = 'gate-temp-sessions-update-error'
        Text = 'при ошибке обновления вход открыт до отката, запрет заданий живёт отдельно до завершения прогона'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name 601
            $params.Arguments = $params.Arguments.Replace('Keep', 'Rollback -ReleaseJobsLock')
            $params.Fake = @{ designer = @(@{ match = @('/UpdateDBCfg', 'Адаптация'); exit = 1; log = 'Ошибка обновления'; times = 1 }) }
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'RED' 1
            $log = $r.ComLog -join ' '
            Check ($r.Verdict.kitDecision -eq 'rolledBack' -and $log -match 'sessionsDenied=1 .*Designer /UpdateDBCfg .*scheduledJobsDenied=1 sessionsDenied=0 .*Designer /LoadCfg .*scheduledJobsDenied=0 sessionsDenied=0 ') 'после ошибки блокировки сняты не вовремя'
        }
    },
    @{
        Name = 'gate-temp-sessions-manual'
        Text = 'меню блокировок temp планирует запрет в минутах и позволяет отменить его без завершения сеансов'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config $deployConfig
            $com = New-ComState -Sessions @(@{ id = 6; base = 'erp_temp_test'; app = '1CV8C'; user = 'User'; host = 'pc1' })
            $r = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-ManualLocks -LocksBase Temp' -Com $com -Answers @(
                @{ Kind = 'one'; Header = 'Блокировки erp_temp_test'; Item = '^Предупредить пользователей.*10 мин' },
                @{ Kind = 'text'; Header = 'На сколько минут'; Text = '7' },
                @{ Kind = 'one'; Header = 'Вход в erp_temp_test'; Cancel = $true },
                @{ Kind = 'one'; Header = 'Блокировки erp_temp_test'; Item = '^Готово' })
            Check-DeployCommon $r
            $log = $r.ComLog -join ' '
            Check ($r.ExitCode -eq 0 -and $log -match 'sessionsDenied=1 deniedFromSec=(59[7-9]|60[0-2]) deniedToSec=10(1[7-9]|2[0-2]) .*7 мин.*sessionsDenied=0 ') 'не подтверждено предупреждение, заданный срок и отмена'
            Check ($log -notmatch 'TerminateSession|UpdateInfoBase erp_base|scheduledJobsDenied=1') 'ручное предупреждение затронуло сеансы, другую базу или задания'
        }
    },
    @{
        Name = 'gate-temp-sessions-new-user'
        Text = 'вход за шесть секунд до запрета. После отсчёта завершаем всех, включая новый сеанс, один раз'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Com.lateClient = @{ id = 154; base = 'erp_temp_test'; app = '1CV8C'; user = 'Late'; host = 'pc4' }
            $params.Com.terminateDelayReads = 2
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -match 'LateClient 154 .*sessionsDenied=1 .*TerminateSession 4 .*TerminateSession 7 .*TerminateSession 154 .*PendingSession 154 .*Designer /LoadCfg .*sessionsDenied=0 ') 'поздний вход помешал загрузке'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 3) 'лишняя команда завершения'
            Check (@($r.ComState.sessions).Count -eq 1 -and $r.ComState.sessions[0].id -eq 5) 'нарушены границы базы'
        }
    },
    @{
        Name = 'gate-temp-sessions-other-lock'
        Text = 'чужая блокировка не перезаписывается и не разрешает завершение сеансов'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @(@{ Kind = 'one'; Header = 'Блокировка входа.*erp_temp_test'; Item = '^Остановить прогон' })
            $base = $params.Com.bases.erp_temp_test
            $base.sessionsDenied = $true
            $base.deniedMessage = 'Обслуживание'
            $base.permissionCode = '123'
            $r = Invoke-Script @params
            Check ($r.ExitCode -ne 0 -and -not $r.Unexpected.Count -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'Обслуживание' -and $r.ComState.bases.erp_temp_test.sessionsDenied) 'изменена чужая блокировка'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession|Designer /LoadCfg') 'завершён сеанс или начата загрузка при чужом запрете'
        }
    },
    @{
        Name = 'gate-temp-sessions-unattended-warn'
        Text = 'без оператора предупреждение на десять минут охватывает поздний вход, не затрагивая соседнюю базу'
        Run = {
            param($Name)
            # Первый опрос выполняется внутри отсчёта, проверяем и повторное чтение после срока.
            $params = New-TempSessionCase $Name 599
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $params.Com.lateClient = @{ id = 154; base = 'erp_temp_test'; app = '1CV8C'; user = 'Late'; host = 'pc4' }
            $params.Com.terminateDelayReads = 2
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($r.Questions.Count -eq 0) 'задан вопрос без оператора'
            Check ($log -match 'sessionsDenied=1 deniedFromSec=(59[8-9]|60[0-2]) .*TerminateSession 4 .*TerminateSession 7 .*TerminateSession 154 .*Designer /LoadCfg .*sessionsDenied=0 ') 'порядок предупреждения, отключения сеансов и открытия входа'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 3) 'лишняя команда завершения'
            Check (@($r.ComState.sessions).Count -eq 1 -and $r.ComState.sessions[0].id -eq 5) 'нарушены границы базы'
            Check (-not $r.ComState.bases.erp_temp_test.sessionsDenied) 'вход остался закрытым'
        }
    },
    @{
        Name = 'gate-temp-sessions-unattended-designer'
        Text = 'в явном режиме предупреждения отключаются оставшиеся и вновь вошедшие конфигураторы только выбранной базы'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $params.Com.sessions[0].app = 'Designer'
            $params.Com.lateClient = @{ id = 155; base = 'erp_temp_test'; app = 'Designer'; user = 'Late'; host = 'pc4' }
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (($r.ComLog -join ' ') -match 'sessionsDenied=1 .*TerminateSession 4 .*TerminateSession 7 .*TerminateSession 155 .*Designer /DumpCfg .*Designer /LoadCfg .*sessionsDenied=0 ') 'сеансы конфигуратора закрыты вне предупреждения'
            Check (-not $r.Questions.Count -and @($r.ComState.sessions).Count -eq 1 -and $r.ComState.sessions[0].id -eq 5) 'лишний вопрос или нарушены границы базы'
        }
    },
    @{
        Name = 'gate-temp-sessions-unattended-error'
        Text = 'ошибка фонового обновления освобождает вход и сохраняет запрет заданий'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $params.Fake = @{ designer = @(@{ match = @('/UpdateDBCfg', 'Адаптация'); exit = 1; log = 'Ошибка обновления'; times = 1 }) }
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'RED' 1
            Check (($r.ComLog -join ' ') -match 'sessionsDenied=1 .*Designer /UpdateDBCfg .*scheduledJobsDenied=1 sessionsDenied=0 ') 'не подтверждено снятие запрета после ошибки'
            Check (-not $r.ComState.bases.erp_temp_test.sessionsDenied) 'вход остался закрытым'
        }
    },
    @{
        Name = 'gate-temp-sessions-unattended-guard'
        Text = 'неверный адрес или чужая блокировка не дают начать фоновое обновление'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $argsKit = $params.Arguments + ' -OnSessions Warn'
            foreach ($target in '', ' -ExpectedTestServer fake -ExpectedTestBase wrong_test', ' -ExpectedTestServer other -ExpectedTestBase erp_temp_test') {
                $params.Arguments = $argsKit + $target
                $r = Invoke-Script @params
                Check ($r.ExitCode -ne 0 -and -not $r.Calls.Count -and -not $r.ComLog.Count) 'до проверки цели началась работа с базой'
            }
            $params.Arguments = $argsKit + ' -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $params.Com.bases.erp_temp_test.sessionsDenied = $true
            $params.Com.bases.erp_temp_test.deniedMessage = 'Обслуживание'
            $r = Invoke-Script @params
            Check ($r.ExitCode -ne 0 -and $r.Questions.Count -eq 0 -and ($r.ComLog -join ' ') -notmatch 'TerminateSession|Designer /LoadCfg') 'не остановились при чужом запрете'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'Обслуживание') 'изменён чужой запрет'
        }
    },
    @{
        Name = 'gate-temp-sessions-unattended-entry'
        Text = 'независимое чтение запрета входа без старта прогона и без изменения параметров'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments = '-CheckTestEntry -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $r = Invoke-Script @params
            Check ($r.ExitCode -eq 0 -and $r.Output -contains 'TEST_ENTRY_OPEN' -and -not $r.RunDir) 'не подтверждён открытый вход без прогона'
            $params.Com.bases.erp_temp_test.sessionsDenied = $true
            $r = Invoke-Script @params
            Check ($r.ExitCode -ne 0 -and $r.Output -notcontains 'TEST_ENTRY_OPEN' -and -not $r.RunDir) 'пропущен запрет'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession|UpdateInfoBase' -and -not $r.Calls.Count) 'проверка изменила состояние базы'
        }
    },
    @{
        Name = 'gate-temp-sessions-warn'
        Text = '10 минут до закрытия, заданный срок от закрытия и вход сразу после обновления, до проверок'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            $lock = @($r.ComLog | Where-Object { $_ -match 'UpdateInfoBase erp_temp_test .*sessionsDenied=1' })
            Check ($lock.Count -eq 1) 'ожидалась ровно одна запланированная блокировка'
            if ($lock.Count -eq 1) {
                $m = [regex]::Match($lock[0], 'deniedFromSec=(\d+) deniedToSec=(\d+)')
                $from = [int]$m.Groups[1].Value
                Check ($from -ge 597 -and $from -le 602 -and ([int]$m.Groups[2].Value - $from) -eq 1020) 'срок закрытия должен быть 17 минут после десяти минут предупреждения'
                Check ($lock[0] -match '17 мин.*Сохраните работу') 'нет длительности или просьбы сохранить работу'
            }
            Check ($log -match 'Designer /DumpCfg .*sessionsDenied=1 .*TerminateSession 4 .*TerminateSession 7 .*Designer /LoadCfg .*Designer /UpdateDBCfg .*sessionsDenied=0 .*Designer /Check') 'неверный порядок предупреждения, закрытия, загрузки, открытия и проверок'
            Check ($log -notmatch 'TerminateSession 5|UpdateInfoBase erp_base') 'затронута другая база'
            Check ($r.ComState.bases.erp_temp_test.scheduledJobsDenied -and -not $r.ComState.bases.erp_temp_test.sessionsDenied) 'при снятии запрета входа изменился запрет заданий'
        }
    },
    @{
        Name = 'gate-temp-sessions-cancel'
        Text = 'отмена во время отсчёта снимает предупреждение и сохраняет сеансы'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name 0
            $params.Answers[3] = @{ Kind = 'one'; Header = 'Предупреждение.*erp_temp_test'; Cancel = $true }
            $r = Invoke-Script @params
            $log = $r.ComLog -join ' '
            Check ($r.ExitCode -ne 0 -and -not $r.Unexpected.Count -and $log -match 'sessionsDenied=1 .*sessionsDenied=0 ') 'после отмены предупреждение не снято'
            Check ($log -notmatch 'TerminateSession|Designer /LoadCfg') 'отмена не остановила завершение сеансов или загрузку'
        }
    },
    @{
        Name = 'gate-temp-sessions-expired'
        Text = 'по истечении заданного срока сеансы уже нельзя завершать'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name 1700
            $r = Invoke-Script @params
            $log = $r.ComLog -join ' '
            Check ($r.ExitCode -ne 0 -and -not $r.Unexpected.Count -and $log -match 'sessionsDenied=1 .*sessionsDenied=0 ') 'пропущенный срок не остановил прогон'
            Check ($log -notmatch 'TerminateSession|Designer /LoadCfg') 'после истечения срока началось обновление'
        }
    },
    @{
        Name = 'gate-temp-sessions-readonly'
        Text = 'проверка как есть не блокирует вход и не завершает сеансы, даже при Terminate'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments = '-OnSessions Terminate'
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (($r.ComLog -join ' ') -notmatch 'sessionsDenied=1|TerminateSession') 'проверка помешала пользователям'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-allowed-late'
        Text = 'при автозавершении новый сеанс разрешённого пользователя до блокировки отключается один раз без вопроса'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.lateClient = @{ id = 1; base = 'erp_temp_test'; app = 'COMConnection'; user = 'BotUser'; host = 'pc-agent' }
            $params.Com.terminateDelayReads = 2
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check ($r.Questions.Count -eq 0) ("при автозавершении заданы вопросы: {0}" -f ($r.Questions -join '; '))
            $log = $r.ComLog -join ' '
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'исходный разрешённый сеанс не завершён ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 1$' }).Count -eq 1) 'новый разрешённый сеанс не завершён ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 13$' }).Count -eq 0) 'завершён сеанс другой базы'
            Check ($log -match 'PendingSession 1') 'не дождались выхода нового разрешённого сеанса'
            Check (-not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'блокировка начала сеансов осталась после прогона'
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($report -match 'В базе только сеансы, разрешённые для автозавершения\.[\s\S]*BotUser[\s\S]*pc1') 'в журнале нет списка исходных сеансов автозавершения'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-allowed-wait'
        Text = 'при автозавершении новый сеанс разрешённого пользователя, показанный при ожидании выхода, отключается один раз'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.terminateDelayReads = 1
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $inject = 'if ($Session.SessionID -eq 11) { $left += [pscustomobject]@{ id=2; base="erp_temp_test"; app="COMConnection"; user="BotUser"; host="pc-agent2" } }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $code = [IO.File]::ReadAllText($path).Replace($save, ($inject + '; ' + $save))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check ($r.Questions.Count -eq 0) ("при автозавершении заданы вопросы: {0}" -f ($r.Questions -join '; '))
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'исходный сеанс завершён не один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 2$' }).Count -eq 1) 'поздний разрешённый сеанс не завершён ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 13$' }).Count -eq 0) 'завершён сеанс другой базы'
            Check (-not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'блокировка начала сеансов осталась после прогона'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-console-late'
        Text = 'при автозавершении новая COMConsole даже от разрешённого пользователя не отключается, гейт ждёт её выхода'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.lateClient = @{ id = 98; base = 'erp_temp_test'; app = 'COMConsole'; user = 'BotUser'; host = 'pc1'; remainingReads = 1 }
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $inject = 'if ($Session.SessionID -eq 11) { $left += [pscustomobject]@{ id=99; base="erp_temp_test"; app="COMConsole"; user="BotUser"; host="pc1"; remainingReads=2 } }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $code = [IO.File]::ReadAllText($path).Replace($save, ($inject + '; ' + $save))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'исходный сеанс не завершён один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession (98|99)$' }).Count -eq 0) 'новая COMConsole отключена принудительно'
            Check (-not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'блокировка начала сеансов осталась после прогона'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-foreign-retry'
        Text = 'при входе постороннего пользователя до блокировки автозавершение отменяется, запрет снимается и выбор возвращается оператору'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.lateClient = @{ id = 22; base = 'erp_temp_test'; app = '1CV8C'; user = 'OtherUser'; host = 'pc-other' }
            $params.Answers = @(@{ Kind = 'one'; Header = 'В erp_temp_test есть сеансы \(2\)'; Item = '^Продолжить так, без блокировки' })
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check ($r.Unexpected.Count -eq 0 -and -not $r.UnusedAnswers) 'оператору не задан ожидаемый вопрос после отмены автозавершения'
            $log = $r.ComLog -join ' '
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 0) 'при входе постороннего пользователя завершили сеанс'
            Check (@($r.ComLog | Where-Object { $_ -match 'UpdateInfoBase erp_temp_test .*sessionsDenied=1' }).Count -eq 1) 'ожидалась ровно одна постановка блокировки'
            Check ($log -match 'LateClient 22 .*sessionsDenied=1 .*sessionsDenied=0 .*Designer /LoadCfg') 'нарушен порядок отмены блокировки и продолжения загрузки'
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($report -match 'Состав сеансов изменился' -and $report -match 'OtherUser' -and $report -match 'pc-other') 'в журнале нет пользователя и компьютера нового сеанса'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-foreign-wait'
        Text = 'при появлении постороннего пользователя во время ожидания выхода его не отключают, запрет снимается и выбор возвращается оператору'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.terminateDelayReads = 1
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $inject = 'if ($Session.SessionID -eq 11) { $left += [pscustomobject]@{ id=22; base="erp_temp_test"; app="1CV8C"; user="OtherUser"; host="pc-other" } }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $code = [IO.File]::ReadAllText($path).Replace($save, ($inject + '; ' + $save))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $params.Answers = @(@{ Kind = 'one'; Header = 'есть сеансы'; Item = '^Выйти' })
            $r = Invoke-Script @params
            Check ($r.ExitCode -ne 0 -and $r.Unexpected.Count -eq 0 -and -not $r.UnusedAnswers) 'оператору не вернули выбор после появления постороннего сеанса'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'исходный сеанс не завершён один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 22$' }).Count -eq 0) 'посторонний сеанс был завершён'
            Check (-not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'блокировка не снята после появления постороннего сеанса'
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($report -match 'Появился новый сеанс' -and $report -match 'OtherUser' -and $report -match 'pc-other') 'в журнале нет сведений о постороннем сеансе'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-foreign-no-ui'
        Text = 'без интерактивного оператора вход постороннего пользователя при автозавершении останавливает прогон и снимает блокировку'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.lateClient = @{ id = 22; base = 'erp_temp_test'; app = '1CV8C'; user = 'OtherUser'; host = 'pc-other' }
            $path = Join-Path $params.Sandbox 'run.ps1'
            $code = [IO.File]::ReadAllText($path).Replace('function Enter-TestWriteWindow {', ('function Test-UiCanAsk { $false }' + [Environment]::NewLine + 'function Enter-TestWriteWindow {'))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            $log = $r.ComLog -join ' '
            Check ($r.ExitCode -ne 0 -and $r.Questions.Count -eq 0) 'без оператора прогон не остановился или задал вопрос'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 0) 'без оператора завершили сеанс при постороннем пользователе'
            Check ($log -match 'sessionsDenied=1 .*sessionsDenied=0 ' -and $log -notmatch 'Designer /LoadCfg') 'не снята блокировка или началась загрузка'
            Check (-not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'блокировка осталась включённой'
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($report -match 'Состав сеансов изменился' -and $report -match 'OtherUser' -and $report -match 'pc-other') 'в журнале нет пользователя и компьютера нового сеанса'
        }
    },
    @{
        Name = 'gate-temp-sessions-fast-respawn'
        Text = 'после предупреждения команды завершения отправляются сразу без переподключения к рабочему процессу на каждый сеанс'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            Enable-WorkerConsoleCase $params
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $params.Com.sessions = @(
                @{ id = 4; base = 'erp_temp_test'; app = 'BackgroundJob'; user = 'BgUser'; host = 'srv1'; started = '17.11.2026 10:00:00' },
                @{ id = 7; base = 'erp_temp_test'; app = '1CV8C'; user = 'UserB'; host = 'pc2'; started = '17.11.2026 10:00:01' },
                @{ id = 5; base = 'erp_base'; app = '1CV8C'; user = 'Other'; host = 'pc3' })
            $runPath = Join-Path $params.Sandbox 'run.ps1'
            $runCode = [IO.File]::ReadAllText($runPath).Replace('Wait-TestSessionExit -Link $link', 'Wait-TestSessionExit -Link $link -TimeoutSec 2')
            [IO.File]::WriteAllText($runPath, $runCode, $utf8Bom)
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $markSeen = 'if ($state.bases.erp_temp_test.sessionsDenied -and @($list | Where-Object { $_.AppID -eq "BackgroundJob" }).Count) { $state | Add-Member -NotePropertyName seenBg -NotePropertyValue $true -Force; Save-FakeComState $this.StateFile $state }'
            $fakeCode = $fakeCode.Replace('if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        return , $list.ToArray()', ('if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        ' + $markSeen + [Environment]::NewLine + '        return , $list.ToArray()'))
            $respawn = 'if ($state.bases.erp_temp_test.sessionsDenied -and $state.PSObject.Properties["seenBg"] -and $state.seenBg) { $next = @(); foreach ($s in (Get-FakeComList $state "sessions")) { if ($s.base -ieq "erp_temp_test" -and $s.app -eq "BackgroundJob") { $next += [pscustomobject]@{ id = ([int]$s.id + 100); base = $s.base; app = $s.app; user = $s.user; host = $s.host; started = ("17.11.2026 10:01:{0:D2}" -f (([int]$s.id + 1) % 60)) } } else { $next += $s } }; $state.sessions = $next; $state.seenBg = $false; Save-FakeComState $this.StateFile $state }'
            $fakeCode = $fakeCode.Replace('Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)', ($respawn + [Environment]::NewLine + '            Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)'))
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 4$' }).Count -eq 1) 'фоновое задание не завершено ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 7$' }).Count -eq 1) 'пользовательский сеанс не завершён ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 2) 'лишняя команда завершения или затронута другая база'
            Check ($log -match 'TerminateSession 4 (?:(?!OpenWorker).)*TerminateSession 7 .*OpenWorker .*CloseWorker .*Designer /LoadCfg') 'между командами завершения открывали рабочий процесс или пропала финальная проверка запрета'
            $open = 0
            foreach ($line in $r.ComLog) {
                if ($line -match 'OpenWorker ') { $open++ }
                if ($line -match 'CloseWorker ') { $open-- }
                Check ($open -ge 0 -and $open -le 1) "лишняя консоль при $line"
                if ($line -match 'Designer |PendingSession ') { Check ($open -eq 0) "Собственная консоль открыта при $line" }
                if ($line -match 'TerminateSession (4|7|11|12)$') { Check ($open -eq 1) "нет общего канала сверки запрета при $line" }
            }
            Check ($open -eq 0 -and @($r.ComState.sessions).Count -eq 1 -and $r.ComState.sessions[0].id -eq 5) 'консоль не закрыта или нарушены границы базы'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-no-worker-per-session'
        Text = 'при автозавершении гейт не переподключается к рабочему процессу перед каждым TerminateSession'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1'; started = '17.11.2026 10:00:00' },
                @{ id = 12; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc2'; started = '17.11.2026 10:00:01' },
                @{ id = 13; base = 'erp_base'; app = '1CV8C'; user = 'ProdUser'; host = 'pc3' })
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $inject = 'if ($Session.SessionID -eq 12) { $left += [pscustomobject]@{ id=2; base="erp_temp_test"; app="BackgroundJob"; user="BotUser"; host="pc-bg"; started="17.11.2026 10:00:05" } }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $fakeCode = $fakeCode.Replace($save, ($inject + '; ' + $save))
            $markSeen = 'if ($state.bases.erp_temp_test.sessionsDenied -and @($list | Where-Object { $_.AppID -eq "BackgroundJob" }).Count) { $state | Add-Member -NotePropertyName seenBg -NotePropertyValue $true -Force; Save-FakeComState $this.StateFile $state }'
            $fakeCode = $fakeCode.Replace('if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        return , $list.ToArray()', ('if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        ' + $markSeen + [Environment]::NewLine + '        return , $list.ToArray()'))
            $respawn = 'if ($state.bases.erp_temp_test.sessionsDenied -and $state.PSObject.Properties["seenBg"] -and $state.seenBg) { $next = @(); foreach ($s in (Get-FakeComList $state "sessions")) { if ($s.base -ieq "erp_temp_test" -and $s.app -eq "BackgroundJob") { $next += [pscustomobject]@{ id = ([int]$s.id + 100); base = $s.base; app = $s.app; user = $s.user; host = $s.host; started = ("17.11.2026 10:01:{0:D2}" -f (([int]$s.id + 1) % 60)) } } else { $next += $s } }; $state.sessions = $next; $state.seenBg = $false; Save-FakeComState $this.StateFile $state }'
            $fakeCode = $fakeCode.Replace('Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)', ($respawn + [Environment]::NewLine + '            Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)'))
            Check ($fakeCode.Contains($markSeen) -and $fakeCode.Contains($respawn)) 'не удалось воспроизвести смену фонового задания при повторном подключении'
            $respawnGuard = 'if ($Session.SessionID -eq 2 -and -not @($state.sessions | Where-Object { $_.id -eq 2 }).Count) { Write-FakeComLog $this.StateFile "StaleJob"; throw "устаревший фоновый сеанс" }'
            $method = $fakeCode.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name TerminateSession')
            $point = $fakeCode.IndexOf('$state = Read-FakeComState $this.StateFile', $method)
            $point = $fakeCode.IndexOf([Environment]::NewLine, $point)
            $fakeCode = $fakeCode.Insert($point, [Environment]::NewLine + '        ' + $respawnGuard)
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -notmatch 'StaleJob') 'повторно открыли и закрыли канал, когда фоновое задание уже могло смениться'
            Check (-not @($r.ComState.sessions | Where-Object { $_.base -eq 'erp_temp_test' }).Count) 'короткоживущий сеанс остался в базе'

            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession (11|12|2)$' }).Count -eq 3) 'разрешённые сеансы не завершены ровно по одному разу'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 13$' }).Count -eq 0) 'завершён сеанс другой базы'
            Check ($log -match 'TerminateSession 11 (?:(?!OpenWorker).)*TerminateSession 12 ') 'между командами автозавершения открывали рабочий процесс'
            $open = 0
            foreach ($line in $r.ComLog) {
                if ($line -match 'OpenWorker ') { $open++ }
                if ($line -match 'CloseWorker ') { $open-- }
                Check ($open -ge 0 -and $open -le 1) "лишняя консоль при $line"
                if ($line -match 'Designer |PendingSession ') { Check ($open -eq 0) "Собственная консоль открыта при $line" }
                if ($line -match 'TerminateSession (11|12|2)$') { Check ($open -eq 1) "нет общего канала сверки запрета при $line" }
            }
            Check ($open -eq 0 -and -not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'консоль не закрыта или осталась блокировка входа'
        }
    },
    @{
        Name = 'gate-temp-sessions-stop-expired'
        Text = 'истечение срока блокировки в Stop-TestBaseSessions не проглатывается и сразу останавливает завершение'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1'; started = '17.11.2026 10:00:00' },
                @{ id = 12; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc2'; started = '17.11.2026 10:00:01' },
                @{ id = 13; base = 'erp_base'; app = '1CV8C'; user = 'ProdUser'; host = 'pc3' })
            $path = Join-Path $params.Sandbox 'run.ps1'
            $code = [IO.File]::ReadAllText($path).Replace('function Get-TestLockTime { Get-Date }', @'
function Get-TestLockTime {
    $log = Join-Path (Split-Path $env:CI_FAKE_COM) 'com.log'
    if (Test-Path $log) {
        if ([IO.File]::ReadAllText($log) -match 'TerminateSession 11') { return (Get-Date).AddHours(5) }
    }
    Get-Date
}
'@)
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and $report -match 'Время блокировки за пределами') 'не остановились после истечения срока блокировки'
            Check ($report -notmatch 'не завершился:.*Время блокировки') 'исключение срока блокировки проглочено внутри Stop-TestBaseSessions'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'первый сеанс должен быть завершён до истечения срока'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 12$' }).Count -eq 0) 'второй сеанс завершён после истечения срока'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg' -and -not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'началась загрузка или осталась блокировка входа'
        }
    },
    @{
        Name = 'gate-temp-sessions-lock-lost-before-next-batch'
        Text = 'если после первой серии команд запрет входа заменили и появился новый сеанс, гейт останавливается без его завершения и не трогает чужую блокировку'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $params.Com.terminateDelayReads = 1
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $inject = 'if ($Session.SessionID -eq 7) { $left += [pscustomobject]@{ id=9; base="erp_temp_test"; app="1CV8C"; user="NewUser"; host="pc9"; started="17.11.2026 10:02:00" }; $b=$state.bases.erp_temp_test; $b.permissionCode="other"; $b.deniedMessage="OtherLock" }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $fakeCode = $fakeCode.Replace($save, ($inject + '; ' + $save))
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            $output = $r.Output -join ' '
            Check ($r.ExitCode -ne 0 -and $output -match 'Блокировку начала сеансов изменили или сняли') 'не зафиксировали изменение блокировки перед новой серией'
            Check ($output -match 'Открытие входа после предупреждения не подтверждено') 'не зафиксировали отказ открытия входа из-за чужой блокировки'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 9$' }).Count -eq 0) 'завершили новый сеанс при чужой блокировке'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'начали загрузку при потере блокировки'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'OtherLock') 'изменили чужую блокировку'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-lock-lost-before-next-batch'
        Text = 'при автозавершении замена запрета после первой серии останавливает отключение нового разрешённого сеанса'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            $params.Com.terminateDelayReads = 1
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $inject = 'if ($Session.SessionID -eq 11) { $left += [pscustomobject]@{ id=2; base="erp_temp_test"; app="1CV8C"; user="BotUser"; host="pc2"; started="17.11.2026 10:02:00" }; $b=$state.bases.erp_temp_test; $b.permissionCode="other"; $b.deniedMessage="OtherLock" }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $fakeCode = $fakeCode.Replace($save, ($inject + '; ' + $save))
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and $report -match 'Кластер не подтвердил наш запрет входа') 'не остановились после замены блокировки при автозавершении'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 2$' }).Count -eq 0) 'завершили новый сеанс при чужой блокировке'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'начали загрузку при потере блокировки'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'OtherLock') 'изменили чужую блокировку'
        }
    },
    @{
        Name = 'gate-temp-sessions-lock-lost-after-wait'
        Text = 'если запрет заменили во время ожидания COMConsole до первой серии команд, новый сеанс не завершается и чужая блокировка не меняется'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            Enable-LockReplacementAfterWait $params -NewSession
            $r = Invoke-Script @params
            Check (($r.ComLog -join ' ') -match 'AfterWarningConsole .*PendingSession 8 .*ReplacedAfterWait') 'запрет не сменился после ожидания консоли'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession ') 'отправлена лишняя команда завершения сеанса'
            $output = $r.Output -join ' '
            Check ($r.ExitCode -ne 0 -and $output -match 'Блокировку начала сеансов изменили или сняли') 'не остановились после замены блокировки во время ожидания'
            Check ($output -match 'Открытие входа после предупреждения не подтверждено') 'не зафиксировали отказ открытия входа из-за чужой блокировки'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 9$' }).Count -eq 0) 'завершили новый сеанс при чужой блокировке'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'начали загрузку при потере блокировки'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'OtherLock') 'изменили чужую блокировку'
        }
    },
    @{
        Name = 'gate-temp-sessions-lock-lost-before-empty'
        Text = 'если запрет заменили до получения пустого списка после ожидания COMConsole, гейт останавливается без загрузки и не трогает чужую блокировку'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            Enable-LockReplacementAfterWait $params
            $r = Invoke-Script @params
            Check (($r.ComLog -join ' ') -match 'AfterWarningConsole .*PendingSession 8 .*ReplacedAfterWait') 'запрет не сменился после ожидания консоли'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession ') 'отправлена лишняя команда завершения сеанса'
            $output = $r.Output -join ' '
            Check ($r.ExitCode -ne 0 -and $output -match 'Блокировку начала сеансов изменили или сняли') 'пропустили заключительную проверку после ожидания'
            Check ($output -match 'Открытие входа после предупреждения не подтверждено') 'не зафиксировали отказ открытия входа из-за чужой блокировки'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'начали загрузку при потере блокировки перед пустым списком'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'OtherLock') 'изменили чужую блокировку'
        }
    },
    @{
        Name = 'gate-temp-sessions-replaced-at-first-read-warn'
        Text = 'смена запрета во время выборки первого списка до команды warn'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1' })
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $code = [IO.File]::ReadAllText($path)
            $idx = $code.IndexOf('return , $list.ToArray()', $code.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name GetInfoBaseSessions'))
            $change = 'if ($state.bases.erp_temp_test.sessionsDenied) { $b=$state.bases.erp_temp_test; $b.permissionCode="other"; $b.deniedMessage="OtherLock"; Save-FakeComState $this.StateFile $state }'
            [IO.File]::WriteAllText($path, $code.Insert($idx, $change + [Environment]::NewLine + '        '), $utf8Bom)
            $r = Invoke-Script @params
            Check ($r.ExitCode -ne 0) 'потерю блокировки не заметили'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession |Designer /LoadCfg') 'отключили первый сеанс или начали загрузку после смены запрета'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other') 'изменили чужой запрет'
        }
    },
    @{
        Name = 'gate-temp-sessions-replaced-at-first-read-auto'
        Text = 'смена запрета во время выборки первого списка до команды auto'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1' })
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $code = [IO.File]::ReadAllText($path)
            $idx = $code.IndexOf('return , $list.ToArray()', $code.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name GetInfoBaseSessions'))
            $change = 'if ($state.bases.erp_temp_test.sessionsDenied) { $b=$state.bases.erp_temp_test; $b.permissionCode="other"; $b.deniedMessage="OtherLock"; Save-FakeComState $this.StateFile $state }'
            [IO.File]::WriteAllText($path, $code.Insert($idx, $change + [Environment]::NewLine + '        '), $utf8Bom)
            $r = Invoke-Script @params
            Check ($r.ExitCode -ne 0) 'потерю блокировки не заметили'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession |Designer /LoadCfg') 'отключили первый сеанс или начали загрузку после смены запрета'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other') 'изменили чужой запрет'
        }
    },
    @{
        Name = 'gate-temp-sessions-lost-after-warning'
        Text = 'после предупреждения смена запрета между двумя командами останавливает серию и сохраняет чужую блокировку'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1' },
                @{ id = 12; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc2' })
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $inject = 'if ($Session.SessionID -eq 11) { $b=$state.bases.erp_temp_test; $b.permissionCode="other"; $b.deniedMessage="OtherLock" }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            [IO.File]::WriteAllText($fakePath, $fakeCode.Replace($save, ($inject + '; ' + $save)), $utf8Bom)
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and $report -match 'Открытие входа после предупреждения не подтверждено') 'не остановились после смены запрета'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'первая команда не выполнена'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession 12|Designer /LoadCfg') 'отключили второй сеанс или начали загрузку при чужом запрете'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other') 'изменили чужой запрет'
        }
    },
    @{
        Name = 'gate-temp-sessions-lost-between-commands'
        Text = 'смена запрета между двумя командами останавливает серию и сохраняет чужую блокировку'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1' },
                @{ id = 12; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc2' })
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $inject = 'if ($Session.SessionID -eq 11) { $b=$state.bases.erp_temp_test; $b.permissionCode="other"; $b.deniedMessage="OtherLock" }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            [IO.File]::WriteAllText($fakePath, $fakeCode.Replace($save, ($inject + '; ' + $save)), $utf8Bom)
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and $report -match 'Кластер не подтвердил наш запрет входа') 'не остановились после смены запрета'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'первая команда не выполнена'
            Check (($r.ComLog -join ' ') -notmatch 'TerminateSession 12|Designer /LoadCfg') 'отключили второй сеанс или начали загрузку при чужом запрете'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other') 'изменили чужой запрет'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-recheck-delay'
        Text = 'повторная проверка не оставляет окно ожидания консоли для смены запрета до TerminateSession'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.workerDelayReads = 2
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1'; started = '17.11.2026 10:00:00' },
                @{ id = 13; base = 'erp_base'; app = '1CV8C'; user = 'ProdUser'; host = 'pc3' })
            $path = Join-Path $params.Sandbox 'run.ps1'
            $code = [IO.File]::ReadAllText($path)
            $start = $code.IndexOf('function Stop-TestBaseSessions {')
            $end = $code.IndexOf('foreach ($session in $current) {', $start)
            $wait = $code.IndexOf('Start-Sleep -Milliseconds 500', $end)
            Check ($wait -gt $end) 'не нашли ожидание служебной консоли'
            $inject = @'
if (([IO.File]::ReadAllText((Join-Path (Split-Path $env:CI_FAKE_COM) 'com.log')) -match 'sessionsDenied=1 (?s:.*)OpenWorker (?s:.*)OpenWorker ')) {
    $state = [IO.File]::ReadAllText($env:CI_FAKE_COM) | ConvertFrom-Json
    $state.bases.erp_temp_test.permissionCode = 'other'
    $state.bases.erp_temp_test.deniedMessage = 'OtherLock'
    [IO.File]::WriteAllText($env:CI_FAKE_COM, ($state | ConvertTo-Json -Depth 20), [Text.Encoding]::UTF8)
}
'@
            $code = $code.Insert($wait, $inject + [Environment]::NewLine)
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            Check (-not ($r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and ($r.ComLog -join ' ') -match 'TerminateSession 11')) 'сеанс завершён после смены запрета во время повторного ожидания COMConsole'
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'разрешённый сеанс не завершён'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession (?!11$)' }).Count -eq 0) 'отключили служебный или посторонний сеанс'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-worker-delay'
        Text = 'при автозавершении с задержкой закрытия служебной консоли гейт не зацикливается и завершает работу успешно без отключения COMConsole'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.workerDelayReads = 2
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1'; started = '17.11.2026 10:00:00' },
                @{ id = 13; base = 'erp_base'; app = '1CV8C'; user = 'ProdUser'; host = 'pc3' })
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'разрешённый сеанс не завершён ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession (?!11$)' }).Count -eq 0) 'отключили служебную консоль или сеанс другой базы'
            $lockIdx = -1
            $termIdx = -1
            for ($i = 0; $i -lt @($r.ComLog).Count; $i++) {
                if ($lockIdx -lt 0 -and $r.ComLog[$i] -match 'sessionsDenied=1') { $lockIdx = $i }
                if ($termIdx -lt 0 -and $r.ComLog[$i] -match 'TerminateSession 11$') { $termIdx = $i }
            }
            $stopWorkers = @($r.ComLog[($lockIdx + 1)..($termIdx - 1)] | Where-Object { $_ -match 'OpenWorker ' }).Count
            $lastWorkerBeforeTerm = -1
            for ($i = $lockIdx + 1; $i -lt $termIdx; $i++) {
                if ($r.ComLog[$i] -match 'OpenWorker ') { $lastWorkerBeforeTerm = $i }
            }
            $waitsAfterLastWorker = @()
            if ($lastWorkerBeforeTerm -ge 0) {
                $waitsAfterLastWorker = @($r.ComLog[($lastWorkerBeforeTerm + 1)..($termIdx - 1)] | Where-Object { $_ -match 'PendingSession ' })
            }
            $allWorkers = @($r.ComLog | Where-Object { $_ -match 'OpenWorker ' }).Count
            Check ($lockIdx -ge 0 -and $termIdx -gt $lockIdx -and $stopWorkers -le 2) ("повторные открытия рабочего процесса перед TerminateSession 11: $stopWorkers (всего $allWorkers)")
            # После чтения запрета сразу отправляем команду, без ожидания консоли.
            Check ($waitsAfterLastWorker.Count -eq 0) ("после сверки запрета ждали консоль: $($waitsAfterLastWorker -join ', ')")
            Check (($r.ComLog[($lockIdx + 1)..($lastWorkerBeforeTerm - 1)] -join ' ') -match 'PendingSession ') 'не воспроизведено ожидание консоли до финальной сверки'
            Check ($allWorkers -le 12) ("слишком много открытий рабочего процесса за прогон: $allWorkers")
            Check (-not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'блокировка входа не снята'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-worker-delay-lock-lost'
        Text = 'при автозавершении с задержкой COMConsole замена запрета во время ожидания останавливает завершение без снятия чужой блокировки'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.workerDelayReads = 2
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1'; started = '17.11.2026 10:00:00' },
                @{ id = 13; base = 'erp_base'; app = '1CV8C'; user = 'ProdUser'; host = 'pc3' })
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $inject = 'if ($pending -and $state.bases.erp_temp_test.sessionsDenied) { $b=$state.bases.erp_temp_test; $b.permissionCode="other"; $b.deniedMessage="OtherLock"; Save-FakeComState $this.StateFile $state }'
            $target = 'if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }'
            $fakeCode = $fakeCode.Replace($target, ($target + [Environment]::NewLine + '        ' + $inject))
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            $report = [IO.File]::ReadAllText((Join-Path $r.RunDir 'run.log'))
            Check ($r.ExitCode -ne 0 -and $report -match 'Кластер не подтвердил наш запрет входа') 'не остановились после замены блокировки во время ожидания COMConsole'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 0) 'завершили сеанс при чужой блокировке'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'начали загрузку при чужой блокировке'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'OtherLock') 'изменили чужую блокировку'
        }
    },
    @{
        Name = 'gate-temp-sessions-lock-lost-on-recheck-empty'
        Text = 'если новый сеанс исчезает и запрет заменяется во время повторного чтения списка, гейт останавливается без загрузки'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            Enable-WorkerConsoleCase $params
            $params.Com.terminateDelayReads = 1
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $inject = 'if ($Session.SessionID -eq 7) { $left += [pscustomobject]@{ id=9; base="erp_temp_test"; app="1CV8C"; user="NewUser"; host="pc9"; started="17.11.2026 10:02:00" } }'
            $save = '$state | Add-Member -NotePropertyName sessions -NotePropertyValue $left'
            $fakeCode = $fakeCode.Replace($save, ($inject + '; ' + $save))
            $recheck = @'
        if ($state.bases.erp_temp_test.sessionsDenied -and $state.bases.erp_temp_test.permissionCode -ne 'other' -and @($list | Where-Object { $_.SessionID -eq 9 }).Count) {
            if ($state.PSObject.Properties['seen9'] -and $state.seen9) {
                $state.sessions = @($state.sessions | Where-Object { [int]$_.id -ne 9 })
                $state.bases.erp_temp_test.permissionCode = 'other'
                $state.bases.erp_temp_test.deniedMessage = 'OtherLock'
                Save-FakeComState $this.StateFile $state
                Write-FakeComLog $this.StateFile 'DisappearedAndReplaced9'
                return , @()
            }
            $state | Add-Member -NotePropertyName seen9 -NotePropertyValue $true -Force
            Save-FakeComState $this.StateFile $state
        }
'@
            $retMarker = '        return , $list.ToArray()'
            $mIdx = $fakeCode.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name GetInfoBaseSessions')
            $rIdx = $fakeCode.IndexOf($retMarker, $mIdx)
            Check ($mIdx -ge 0 -and $rIdx -gt $mIdx) 'не нашли точку перехвата GetInfoBaseSessions'
            $fakeCode = $fakeCode.Insert($rIdx, $recheck + "`n")
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check (($r.ComLog -join ' ') -match 'DisappearedAndReplaced9') 'не воспроизведено исчезновение сеанса и замена запрета'
            $output = $r.Output -join ' '
            Check ($r.ExitCode -ne 0 -and $output -match 'Блокировку начала сеансов изменили или сняли') 'пропущена заключительная проверка запрета при пустом списке после повторного чтения'
            Check ($output -match 'Открытие входа после предупреждения не подтверждено') 'не зафиксирован отказ открытия входа из-за чужой блокировки'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 9$' }).Count -eq 0) 'завершили исчезнувший сеанс 9'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'начали загрузку после замены запрета'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'OtherLock') 'изменили чужую блокировку'
        }
    },
    @{
        Name = 'gate-temp-sessions-confirm-reset-after-session'
        Text = 'после появления нового сеанса во время ожидания консоли заключительная проверка запрета выполняется заново'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            Enable-WorkerConsoleCase $params
            $params.Com.workerDelayReads = 2
            $params.Com.sessions = @(
                @{ id = 7; base = 'erp_temp_test'; app = '1CV8C'; user = 'BeforeWarning'; host = 'pc1' },
                @{ id = 5; base = 'erp_base'; app = '1CV8C'; user = 'Other'; host = 'pc3' })
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $hook = @'
        if ($state.bases.erp_temp_test.sessionsDenied -and $state.bases.erp_temp_test.permissionCode -ne 'other') {
            $stage = 0
            if ($state.PSObject.Properties['resetStage']) { $stage = [int]$state.resetStage }
            if ($stage -eq 0 -and $list.Count -eq 0) {
                $state | Add-Member -NotePropertyName resetStage -NotePropertyValue 1 -Force
                Save-FakeComState $this.StateFile $state
            }
            elseif ($stage -eq 1 -and $pending) {
                $state.sessions = @($state.sessions) + @([pscustomobject]@{ id=9; base='erp_temp_test'; app='1CV8C'; user='MidUser'; host='pc9'; started='17.11.2026 10:02:00' })
                $state.resetStage = 2
                Save-FakeComState $this.StateFile $state
                Write-FakeComLog $this.StateFile 'InjectedMidSession9'
                $list.Add([pscustomobject]@{ SessionID = 9; AppID = '1CV8C'; StartedAt = '17.11.2026 10:02:00'; userName = 'MidUser'; Host = 'pc9'; infoBase = [pscustomobject]@{ Name = 'erp_temp_test' } })
            }
            elseif ($stage -eq 3 -and $pending -and @($list | Where-Object { $_.SessionID -eq 9 }).Count) {
                $state.bases.erp_temp_test.permissionCode = 'other'
                $state.bases.erp_temp_test.deniedMessage = 'OtherLock'
                $state.resetStage = 4
                Save-FakeComState $this.StateFile $state
                Write-FakeComLog $this.StateFile 'ReplacedAfterMidSession9'
            }
        }
'@
            $tInject = 'if ($Session.SessionID -eq 9) { $item = $all | Where-Object { [int]$_.id -eq 9 }; $item | Add-Member -NotePropertyName remainingReads -NotePropertyValue 1 -Force; $state | Add-Member -NotePropertyName resetStage -NotePropertyValue 3 -Force; $left = $all } else { $left = @($all | Where-Object { [int]$_.id -ne [int]$Session.SessionID }) }'
            $fakeCode = $fakeCode.Replace('else { $left = @($all | Where-Object { [int]$_.id -ne [int]$Session.SessionID }) }', $tInject)
            $mIdx = $fakeCode.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name GetInfoBaseSessions')
            $rIdx = $fakeCode.IndexOf('        return , $list.ToArray()', $mIdx)
            Check ($mIdx -ge 0 -and $rIdx -gt $mIdx) 'не нашли точку перехвата GetInfoBaseSessions'
            $fakeCode = $fakeCode.Insert($rIdx, $hook + "`n")
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check (($r.ComLog -join ' ') -match 'InjectedMidSession9 .*TerminateSession 9 .*ReplacedAfterMidSession9') 'не воспроизведён сценарий повторного сеанса и замены запрета'
            $output = $r.Output -join ' '
            Check ($r.ExitCode -ne 0 -and $output -match 'Блокировку начала сеансов изменили или сняли') 'не сброшено подтверждение запрета после появления нового сеанса'
            Check ($output -match 'Открытие входа после предупреждения не подтверждено') 'не зафиксирован отказ открытия входа из-за чужой блокировки'
            Check (($r.ComLog -join ' ') -notmatch 'Designer /LoadCfg') 'начали загрузку после замены запрета'
            Check ($r.ComState.bases.erp_temp_test.sessionsDenied -and $r.ComState.bases.erp_temp_test.permissionCode -eq 'other' -and $r.ComState.bases.erp_temp_test.deniedMessage -eq 'OtherLock') 'изменили чужую блокировку'
        }
    },
    @{
        Name = 'gate-temp-sessions-interactive-warn-fast-respawn'
        Text = 'при интерактивном предупреждении команды для фонового задания идут через один канал без переподключения к рабочему процессу'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 4; base = 'erp_temp_test'; app = 'BackgroundJob'; user = 'BgUser'; host = 'srv1'; started = '17.11.2026 10:00:00' },
                @{ id = 7; base = 'erp_temp_test'; app = '1CV8C'; user = 'UserB'; host = 'pc2'; started = '17.11.2026 10:00:01' },
                @{ id = 5; base = 'erp_base'; app = '1CV8C'; user = 'Other'; host = 'pc3' })
            $runPath = Join-Path $params.Sandbox 'run.ps1'
            $runCode = [IO.File]::ReadAllText($runPath).Replace('Wait-TestSessionExit -Link $link', 'Wait-TestSessionExit -Link $link -TimeoutSec 2')
            [IO.File]::WriteAllText($runPath, $runCode, $utf8Bom)
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $markSeen = 'if ($state.bases.erp_temp_test.sessionsDenied -and @($list | Where-Object { $_.AppID -eq "BackgroundJob" }).Count) { $state | Add-Member -NotePropertyName seenBg -NotePropertyValue $true -Force; Save-FakeComState $this.StateFile $state }'
            $oldRet = 'if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        return , $list.ToArray()'
            $newRet = 'if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        ' + $markSeen + [Environment]::NewLine + '        return , $list.ToArray()'
            $respawn = 'if ($state.bases.erp_temp_test.sessionsDenied -and $state.PSObject.Properties["seenBg"] -and $state.seenBg) { $next = @(); foreach ($s in (Get-FakeComList $state "sessions")) { if ($s.base -ieq "erp_temp_test" -and $s.app -eq "BackgroundJob") { $next += [pscustomobject]@{ id = ([int]$s.id + 100); base = $s.base; app = $s.app; user = $s.user; host = $s.host; started = ("17.11.2026 10:01:{0:D2}" -f (([int]$s.id + 1) % 60)) } } else { $next += $s } }; $state.sessions = $next; $state.seenBg = $false; Save-FakeComState $this.StateFile $state }'
            $fakeCode = $fakeCode.Replace($oldRet, $newRet)
            $fakeCode = $fakeCode.Replace('Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)', ($respawn + [Environment]::NewLine + '            Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)'))
            $respawnGuard = 'if ($Session.SessionID -eq 4 -and -not @($state.sessions | Where-Object { $_.id -eq 4 }).Count) { Write-FakeComLog $this.StateFile "StaleJob"; throw "устаревший фоновый сеанс" }'
            $method = $fakeCode.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name TerminateSession')
            $point = $fakeCode.IndexOf('$state = Read-FakeComState $this.StateFile', $method)
            $point = $fakeCode.IndexOf([Environment]::NewLine, $point)
            $fakeCode = $fakeCode.Insert($point, [Environment]::NewLine + '        ' + $respawnGuard)
            Check ($fakeCode.Contains($markSeen) -and $fakeCode.Contains($respawn)) 'не удалось воспроизвести смену фонового задания при интерактивном предупреждении'
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -notmatch 'StaleJob') 'при интерактивном предупреждении переподключались к рабочему процессу до завершения фонового задания'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 4$' }).Count -eq 1) 'фоновое задание не завершено ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 7$' }).Count -eq 1) 'пользовательский сеанс не завершён ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 2) 'лишняя команда завершения или затронута другая база'
            Check ($log -match 'TerminateSession 4 (?:(?!OpenWorker).)*TerminateSession 7 .*OpenWorker .*CloseWorker .*Designer /LoadCfg') 'между командами открывали рабочий процесс или пропала финальная проверка запрета'
            $open = 0
            foreach ($line in $r.ComLog) {
                if ($line -match 'OpenWorker ') { $open++ }
                if ($line -match 'CloseWorker ') { $open-- }
                Check ($open -ge 0 -and $open -le 1) "лишняя консоль при $line"
                if ($line -match 'Designer |PendingSession ') { Check ($open -eq 0) "Собственная консоль открыта при $line" }
                if ($line -match 'TerminateSession (4|7)$') { Check ($open -eq 1) "нет общего канала сверки запрета при $line" }
            }
            Check ($open -eq 0 -and -not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'консоль не закрыта или осталась блокировка входа'
        }
    },
    @{
        Name = 'gate-temp-sessions-autoterm-late-bg-uses-batch'
        Text = 'если разрешённое фоновое задание появилось после выбора одного клиента, Stop-TestBaseSessions открывает общий канал и не переподключается до TerminateSession'
        Run = {
            param($Name)
            $params = New-TempAutoTerminateCase $Name
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 11; base = 'erp_temp_test'; app = '1CV8C'; user = 'BotUser'; host = 'pc1'; started = '17.11.2026 10:00:00' },
                @{ id = 13; base = 'erp_base'; app = '1CV8C'; user = 'ProdUser'; host = 'pc3' })
            $params.Com.lateClient = @{ id = 2; base = 'erp_temp_test'; app = 'BackgroundJob'; user = 'BotUser'; host = 'pc-bg' }
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $markSeen = 'if ($state.bases.erp_temp_test.sessionsDenied -and @($list | Where-Object { $_.AppID -eq "BackgroundJob" }).Count) { $state | Add-Member -NotePropertyName seenBg -NotePropertyValue $true -Force; Save-FakeComState $this.StateFile $state }'
            $oldRet = 'if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        return , $list.ToArray()'
            $newRet = 'if ($pending) {' + [Environment]::NewLine + '            $state.sessions = @($state.sessions | Where-Object { -not $_.PSObject.Properties[''remainingReads''] -or $_.remainingReads -gt 0 })' + [Environment]::NewLine + '            Save-FakeComState $this.StateFile $state' + [Environment]::NewLine + '        }' + [Environment]::NewLine + '        ' + $markSeen + [Environment]::NewLine + '        return , $list.ToArray()'
            $respawn = 'if ($state.bases.erp_temp_test.sessionsDenied -and $state.PSObject.Properties["seenBg"] -and $state.seenBg) { $next = @(); foreach ($s in (Get-FakeComList $state "sessions")) { if ($s.base -ieq "erp_temp_test" -and $s.app -eq "BackgroundJob") { $next += [pscustomobject]@{ id = ([int]$s.id + 100); base = $s.base; app = $s.app; user = $s.user; host = $s.host; started = ("17.11.2026 10:01:{0:D2}" -f (([int]$s.id + 1) % 60)) } } else { $next += $s } }; $state.sessions = $next; $state.seenBg = $false; Save-FakeComState $this.StateFile $state }'
            $fakeCode = $fakeCode.Replace($oldRet, $newRet)
            $fakeCode = $fakeCode.Replace('Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)', ($respawn + [Environment]::NewLine + '            Write-FakeComLog $this.StateFile ("OpenWorker {0}" -f $this.ConsoleId)'))
            $respawnGuard = 'if ($Session.SessionID -in @(2, 102, 202) -and -not @($state.sessions | Where-Object { $_.id -eq $Session.SessionID }).Count) { Write-FakeComLog $this.StateFile "StaleJob"; throw "устаревший фоновый сеанс" }'
            $method = $fakeCode.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name TerminateSession')
            $point = $fakeCode.IndexOf('$state = Read-FakeComState $this.StateFile', $method)
            $point = $fakeCode.IndexOf([Environment]::NewLine, $point)
            $fakeCode = $fakeCode.Insert($point, [Environment]::NewLine + '        ' + $respawnGuard)
            Check ($fakeCode.Contains($markSeen) -and $fakeCode.Contains($respawn)) 'не удалось воспроизвести смену позднего фонового задания'
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -notmatch 'StaleJob') 'при позднем фоновом задании переподключались к рабочему процессу до TerminateSession'
            Check (-not @($r.ComState.sessions | Where-Object { $_.base -eq 'erp_temp_test' }).Count) 'позднее фоновое задание осталось в базе'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 11$' }).Count -eq 1) 'исходный сеанс 11 не завершён ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession (2|102|202)$' }).Count -eq 1) 'позднее фоновое задание не завершено ровно один раз'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession 13$' }).Count -eq 0) 'завершён сеанс другой базы'
            Check ($log -match 'TerminateSession 11 (?:(?!OpenWorker).)*TerminateSession (2|102|202) ') 'между командами серии открывали рабочий процесс'
            $open = 0
            foreach ($line in $r.ComLog) {
                if ($line -match 'OpenWorker ') { $open++ }
                if ($line -match 'CloseWorker ') { $open-- }
                Check ($open -ge 0 -and $open -le 1) "лишняя консоль при $line"
                if ($line -match 'Designer |PendingSession ') { Check ($open -eq 0) "Собственная консоль открыта при $line" }
                if ($line -match 'TerminateSession (11|2|102|202)$') { Check ($open -eq 1) "нет общего канала сверки запрета при $line" }
            }
            Check ($open -eq 0 -and -not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'консоль не закрыта или осталась блокировка входа'
        }
    },
    @{
        Name = 'gate-temp-sessions-error-reset-on-empty'
        Text = 'успешное чтение пустого списка сбрасывает счётчик ошибок и три разрозненных сбоя не останавливают обновление'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            $params.Com.sessions = @(
                @{ id = 7; base = 'erp_temp_test'; app = '1CV8C'; user = 'UserB'; host = 'pc2'; started = '17.11.2026 10:00:01' },
                @{ id = 5; base = 'erp_base'; app = '1CV8C'; user = 'Other'; host = 'pc3' })
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $hook = @'
        if ($state.bases.erp_temp_test.sessionsDenied -and -not @($state.sessions | Where-Object { $_.base -ieq 'erp_temp_test' }).Count) {
            $step = 0
            if ($state.PSObject.Properties['altStep']) { $step = [int]$state.altStep }
            if ($step -in @(0, 2, 4)) {
                $state | Add-Member -NotePropertyName altStep -NotePropertyValue ($step + 1) -Force
                Save-FakeComState $this.StateFile $state
                Write-FakeComLog $this.StateFile ("AlternatingReadError {0}" -f $step)
                throw 'Временная ошибка чтения списка сеансов'
            }
            elseif ($step -in @(1, 3)) {
                $state | Add-Member -NotePropertyName altStep -NotePropertyValue ($step + 1) -Force
                Save-FakeComState $this.StateFile $state
                Write-FakeComLog $this.StateFile ("AlternatingEmptyOk {0}" -f $step)
                return , @()
            }
        }
'@
            $mIdx = $fakeCode.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name GetInfoBaseSessions')
            $rIdx = $fakeCode.IndexOf('        $pending = $false', $mIdx)
            Check ($mIdx -ge 0 -and $rIdx -gt $mIdx) 'не нашли точку перехвата GetInfoBaseSessions'
            $fakeCode = $fakeCode.Insert($rIdx, $hook + "`n")
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            Check (@($r.ComLog | Where-Object { $_ -match 'AlternatingReadError ' }).Count -eq 3) 'не воспроизведены все 3 разрозненные ошибки чтения'
            Check (@($r.ComLog | Where-Object { $_ -match 'AlternatingEmptyOk ' }).Count -eq 2) 'не воспроизведены промежуточные пустые выборки'
            Check (-not [bool]$r.ComState.bases.erp_temp_test.sessionsDenied) 'осталась блокировка входа'
        }
    },
    @{
        Name = 'gate-temp-sessions-first-empty-waits-console'
        Text = 'если первый опрос с открытым общим соединением вернул пустой список, гейт закрывает соединение и ждёт выхода COMConsole до загрузки'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @()
            $params.Arguments += ' -OnSessions Warn -ExpectedTestServer fake -ExpectedTestBase erp_temp_test'
            Enable-WorkerConsoleCase $params
            $params.Com.sessions = @(
                @{ id = 7; base = 'erp_temp_test'; app = '1CV8C'; user = 'BeforeWarning'; host = 'pc1' },
                @{ id = 5; base = 'erp_base'; app = '1CV8C'; user = 'Other'; host = 'pc3' })
            $runPath = Join-Path $params.Sandbox 'run.ps1'
            $runCode = [IO.File]::ReadAllText($runPath)
            $start = $runCode.IndexOf('function Wait-TestSessionExit {')
            $enter = $runCode.IndexOf('$lastCount = -1', $start)
            $onEnter = @'
    $fake = Read-FakeComState $env:CI_FAKE_COM
    $fake.sessions = @($fake.sessions | Where-Object { $_.base -ine 'erp_temp_test' })
    $fake | Add-Member -NotePropertyName workerDelayReads -NotePropertyValue 2 -Force
    $fake | Add-Member -NotePropertyName hideOpenConsole -NotePropertyValue $true -Force
    Save-FakeComState $env:CI_FAKE_COM $fake
    Write-FakeComLog $env:CI_FAKE_COM 'UserExitedBeforeFirstRead'
'@
            $runCode = $runCode.Insert($enter, $onEnter + [Environment]::NewLine)
            [IO.File]::WriteAllText($runPath, $runCode, $utf8Bom)
            $fakePath = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $fakeCode = [IO.File]::ReadAllText($fakePath)
            $pendingLine = '        $pending = $false'
            $hideLine = '        $skippedOpen = $false'
            $loopLine = '            if ($session.base -ine $ShortBase.Name) { continue }'
            $hide = 'if ($state.PSObject.Properties["hideOpenConsole"] -and $state.hideOpenConsole -and $session.app -eq "COMConsole" -and -not $session.PSObject.Properties["remainingReads"]) { $skippedOpen = $true; continue }'
            $retLine = '        return , $list.ToArray()'
            $markEmpty = '        if ($skippedOpen -and $list.Count -eq 0) { $state.hideOpenConsole = $false; Save-FakeComState $this.StateFile $state; Write-FakeComLog $this.StateFile "FirstReadEmptyWithOpenBatch" }'
            $mIdx = $fakeCode.IndexOf('$agent | Add-Member -MemberType ScriptMethod -Name GetInfoBaseSessions')
            $pIdx = $fakeCode.IndexOf($pendingLine, $mIdx)
            $rIdx = $fakeCode.IndexOf($retLine, $mIdx)
            Check ($mIdx -ge 0 -and $pIdx -gt $mIdx -and $rIdx -gt $pIdx -and $fakeCode.Contains($loopLine)) 'не нашли точки перехвата GetInfoBaseSessions'
            $fakeCode = $fakeCode.Insert($rIdx, $markEmpty + "`n")
            $fakeCode = $fakeCode.Replace($loopLine, ($loopLine + [Environment]::NewLine + '            ' + $hide))
            $fakeCode = $fakeCode.Insert($pIdx, $hideLine + "`n")
            [IO.File]::WriteAllText($fakePath, $fakeCode, $utf8Bom)
            $r = Invoke-Script @params
            Check-Common $r
            Check-Verdict $r 'GREEN' 0
            $log = $r.ComLog -join ' '
            Check ($log -match 'UserExitedBeforeFirstRead (?:(?!Designer /LoadCfg).)*OpenWorker (?:(?!Designer /LoadCfg).)*FirstReadEmptyWithOpenBatch (?:(?!Designer /LoadCfg).)*CloseWorker (?:(?!Designer /LoadCfg).)*PendingSession (?:(?!Designer /LoadCfg).)*PendingSession (?:(?!OpenWorker).)*Designer /LoadCfg') 'загрузили комплект до закрытия и ожидания собственной COMConsole после первого пустого списка'
            Check (@($r.ComLog | Where-Object { $_ -match 'TerminateSession ' }).Count -eq 0) 'отключили собственную служебную консоль'
            Check (@($r.ComState.sessions).Count -eq 1 -and $r.ComState.sessions[0].id -eq 5) 'в базе остались служебные сеансы'
        }
    }
)
