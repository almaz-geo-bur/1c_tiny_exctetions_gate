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

@(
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
        Text = 'при подключении нового сеанса за время предупреждения нельзя отключить даже часть пользователей'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name 601
            $path = Join-Path $params.Sandbox 'test\fakecom.ps1'
            $inject = '$state.sessions += [pscustomobject]@{ id=8; base="erp_temp_test"; app="1CV8C"; user="Late"; host="pc4" }'
            $save = 'Save-FakeComState $this.StateFile $state'
            $code = [IO.File]::ReadAllText($path).Replace($save, ('if ($InfoBase.SessionsDenied) { ' + $inject + ' }; ' + $save))
            [IO.File]::WriteAllText($path, $code, $utf8Bom)
            $r = Invoke-Script @params
            $log = $r.ComLog -join ' '
            Check ($r.ExitCode -ne 0 -and -not $r.Unexpected.Count -and $log -match 'sessionsDenied=1 .*sessionsDenied=0 ') 'изменение состава сеансов не остановило прогон'
            Check ($log -notmatch 'TerminateSession|Designer /LoadCfg' -and @($r.ComState.sessions).Count -eq 4) 'гейт завершил сеанс или начал загрузку'
        }
    },
    @{
        Name = 'gate-temp-sessions-other-lock'
        Text = 'чужая блокировка не перезаписывается и не разрешает завершение сеансов'
        Run = {
            param($Name)
            $params = New-TempSessionCase $Name
            $params.Answers = @($params.Answers[0..2])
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
    }
)
