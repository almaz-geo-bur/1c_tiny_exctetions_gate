#requires -Version 5.1
@(
    @{
        Name = 'review-stand-profile'
        Text = 'выделенная копия гейта не может использовать профиль другого сервера и режим выкладки'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config $deployConfig
            [IO.File]::WriteAllText((Join-Path $sb 'stand-only.psd1'),"@{ Base='sample_test'; HostName='$env:COMPUTERNAME' }",$utf8Bom)
            foreach ($file in 'run.ps1','deploy.ps1') {
                $r = Invoke-Script -Sandbox $sb -Script $file -Com (New-ComState)
                Check ($r.ExitCode -ne 0 -and @($r.Calls).Count -eq 0 -and ($r.Output -join ' ') -match 'локального стенда') ('не защищён ' + $file)
            }
            $local = New-Sandbox ($Name + '-switches') -Config @{
                Server='localhost'; Base='sample_test'; ProdBase=''; File=''; ReleaseJobsLock=$false; ClusterAgent=''
            }
            Copy-Item -LiteralPath (Join-Path $sb 'stand-only.psd1') -Destination $local
            foreach ($option in '-OnSessions Terminate','-ReleaseJobsLock') {
                $r = Invoke-Script -Sandbox $local -Script 'run.ps1' -Arguments $option -Com (New-ComState)
                Check ($r.ExitCode -ne 0 -and @($r.Calls).Count -eq 0 -and ($r.Output -join ' ') -match 'параметры запуска стенда') ('принят параметр ' + $option)
            }
            $menu = Invoke-Script -Sandbox $local -Answers @(@{ Kind = 'one'; Header = '^Гейт расширений'; Item = '^Выход$' })
            Check ($menu.ExitCode -eq 0 -and @($menu.Calls).Count -eq 0 -and @($menu.Output | Where-Object {
                $_.StartsWith('@@ui:') -and $_.Contains('ЛОКАЛЬНЫЙ СТЕНД') -and $_ -notmatch 'рабочую|Рабочая база|Сравнить и забрать|Блокировки тестовой'
            }).Count -eq 1) 'не выделен режим стенда или показана рабочая выкладка'
        }
    }
    @{
        Name = 'review-update-revert'
        Text = 'сбой установщика после копирования скрипта и исполняемого файла восстанавливает прежние версии'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config @{ UpdateRepo = 'owner/repo'; GitHubTokenPassFile = 'secrets\github.txt' }
            $null = New-FakeGateRelease -Sandbox $sb -Name $Name -FailInstall
            $oldScript = [IO.File]::ReadAllText((Join-Path $sb 'run.ps1'))
            $r = Invoke-Script -Sandbox $sb -Script 'update.ps1' -Arguments '-Tag gate-20991231.000000' -Answers @(
                @{ Kind='confirm'; Header='Поставить'; Yes=$true })
            Check ($r.ExitCode -ne 0 -and ($r.Output -join ' ') -match 'имитация отказа') 'не воспроизвели отказ записи'
            Check ([IO.File]::ReadAllText((Join-Path $sb 'run.ps1')) -ceq $oldScript) 'остался скрипт новой версии'
            Check ([IO.File]::ReadAllText((Join-Path $sb 'ci.exe')) -ceq 'старый ci.exe') 'остался новый ci.exe'
        }
    }
    @{
        Name = 'review-erp-deferred'
        Text = 'пустая очередь не доказывает завершение отложенных обработчиков БСП'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            . (Join-Path $sb 'erp-update.ps1')
            $script:RunDir = $sb
            function Write-UiOperationResult {}
            function Invoke-ErpUpdateClient { [pscustomobject]@{ Done=$true; ExitCode=0; Seconds=1 } }
            function Read-KeyValueFile { @{status='ok'; deferred_pending='0'; deferred_errors='0'; version_match='1'; deferred_complete='0'} }
            $result = Invoke-ErpUpdateHelper -BaseName 'sample_test' -Epf 'test' -Action deferred -TargetVersion '1' -TimeoutSec 60
            Check (-not $result.Ok) 'БСП не подтвердила завершение'
        }
    }
    @{
        Name = 'review-uncertain-unlock'
        Text = 'при потере ответа запрет заданий остаётся на ручной проверке, повторного сброса нет'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            . (Join-Path $sb 'locks.ps1')
            $state = New-GateLockState
            $state.JobsSet = $true
            $process = [pscustomobject]@{Attempts=0}
            $process | Add-Member ScriptMethod UpdateInfoBase { $this.Attempts++; throw 'нет ответа' }
            $target = [pscustomobject]@{Process=$process}
            $read = { [pscustomobject]@{ScheduledJobsDenied=$true} }
            try { Restore-GateLocks $state $target $true $read } catch {}
            Restore-GateLocks $state $target $true $read
            Check ($state.JobsUncertain -and $process.Attempts -eq 1) 'потеряли неразрешённое состояние или повторно сбросили чужой запрет'
        }
    }
    @{
        Name = 'review-temp-newcomer'
        Text = 'новый посторонний сеанс отменяет автозавершение до отключения первого пользователя, снимает блокировку и возвращает выбор оператору'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config @{ File=''; Server='fake'; Base='erp_temp_test'; AutoTerminateTempUsers=@('BotUser') }
            $runScript = Join-Path $sb 'run.ps1'
            $code = [IO.File]::ReadAllText($runScript).Replace('function Connect-TestBaseAgent {',
                ('. "$PSScriptRoot\test\fakecom.ps1"' + [Environment]::NewLine + 'function Connect-TestBaseAgent {'))
            $code = $code.Replace('$link.Connector = New-Object -ComObject V83.COMConnector',
                '$link.Connector = New-FakeComConnector $env:CI_FAKE_COM')
            $code = $code.Replace('$current = @($Link.Agent.GetInfoBaseSessions($target.Cluster, $target.ShortBase))',
                '$current = @($Link.Agent.GetInfoBaseSessions($target.Cluster, $target.ShortBase)) + @([pscustomobject]@{SessionID=22; userName="NewTester"; AppID="1CV8C"})')
            [IO.File]::WriteAllText($runScript, $code, $utf8Bom)
            $com = New-ComState -Sessions @(@{id=11; base='erp_temp_test'; app='1CV8C'; user='BotUser'; host='pc1'})
            # Без комплекта прогон не запрашивает исключительный доступ и до автозавершения не доходит.
            $file = Add-InboxFile $sb 'erp_temp_Адаптация_20261210.cfe'
            $r = Invoke-Script -Sandbox $sb -Com $com -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f $file) -Answers @(
                @{ Kind = 'one'; Header = 'есть сеансы'; Item = '^Выйти' })
            Check (@($r.ComLog | Where-Object { $_ -match 'UpdateInfoBase erp_temp_test .*sessionsDenied=1' }).Count -eq 1) 'не дошли до попытки автозавершения'
            Check ($r.ExitCode -ne 0 -and $r.Unexpected.Count -eq 0 -and ($r.Output -join ' ') -match 'Состав сеансов изменился.*NewTester' -and @($r.ComLog | Where-Object { $_ -match 'TerminateSession' }).Count -eq 0) 'новый пользователь не отменил завершение'
            Check (-not $r.ComState.bases.erp_temp_test.sessionsDenied) 'осталась блокировка сеансов'
        }
    }
    @{
        Name = 'review-processing-scope'
        Text = 'проверены только обработки, совпадение снимка расширений не даёт разрешения на их выпуск'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config $deployConfig
            $dir = Join-Path $sb 'runs\20261212-050000'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $proof = @{ baseKey = 'erp_temp_test'; verdict = 'GREEN'; kitItems = @(); kitProcessings = @(@{name='Печать'})
                checkedState = @{ ok=$true; extensions=@{ Адаптация=@{hash='h2'} } }
                steps=@(@{name='Проверки конфигуратором, канарейка, самопроверка';status='OK'}) }
            [IO.File]::WriteAllText((Join-Path $dir 'verdict.json'), ($proof | ConvertTo-Json -Depth 6), $utf8Bom)
            $r = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Com (New-ComState) -Answers @(
                @{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Обновить все' }, $deployRiskAnswer, $deployNameAnswer)
            Check ($r.ExitCode -ne 0 -and ($r.Output -join ' ') -match 'нужен полный прогон') ("нет запрета выпуска: " + ($r.Output -join ' '))
            Check (@($r.Calls | Where-Object { $_ -match '/LoadCfg|/UpdateDBCfg' }).Count -eq 0) 'началась запись'
        }
    }
    @{
        Name = 'review-erp-reject-extra'
        Text = 'лишние расширения в комплекте ERP останавливают обновление до записи в базу'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config $deployConfig
            $dir = Join-Path $sb 'erp-updates\2.5.22.186'
            New-Item -Path (Join-Path $dir 'ext') -ItemType Directory -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $dir '1cv8.cf'),'cf')
            [IO.File]::WriteAllText((Join-Path $dir 'ext\YAXUNIT.cfe'),'test')
            $com = New-ComState
            $com.bases.erp_temp_test.config = @{name='ERP'; version='2.5.22.149'; synonym='ERP'}
            $r = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-ErpUpdateTemp -ErpUpdateKit 2.5.22.186 -ErpUpdateUnattended' -Com $com
            Check ($r.ExitCode -ne 0 -and ($r.Output -join ' ') -match 'запрещено.*YAXUNIT') ('не отклонили тестовое расширение: '+($r.Output -join ' '))
            Check (@($r.Calls | Where-Object { $_ -match '/UpdateCfg|/LoadCfg|/UpdateDBCfg' }).Count -eq 0) 'началась запись'
        }
    }
    @{
        Name = 'review-erp-empty-backup'
        Text = 'пустой файл не подтверждает резервное копирование'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            . (Join-Path $sb 'erp-update.ps1')
            [IO.File]::WriteAllText((Join-Path $sb 'empty.bak'),'')
            Check ((Get-ErpBackupStatus $sb 4).Status -ne 'fresh') 'пустой файл признан резервной копией'
        }
    }
    @{
        Name = 'review-nightly-import-failed'
        Text = 'ошибка загрузки из Git сохраняется после успешного прогона текущей базы'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name -Config @{ NightlyDeniedFrom=0; NightlyDeniedTo=0; ExtensionsRepo='owner/source' }
            [IO.File]::WriteAllText((Join-Path $sb 'deploy.ps1'),'exit 1',$utf8Bom)
            [IO.File]::WriteAllText((Join-Path $sb 'run.ps1'),'exit 0',$utf8Bom)
            $r = Invoke-Script -Sandbox $sb -Script 'nightly.ps1'
            $last = Get-Content -LiteralPath (Join-Path $sb 'nightly\last.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            Check ($r.ExitCode -ne 0 -and $last.exitCode -ne 0 -and $last.importFailed) 'потеряно сообщение о сбое загрузки'
        }
    }
)
