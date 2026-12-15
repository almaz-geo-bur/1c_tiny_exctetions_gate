#requires -Version 5.1
@(
    @{
        Name = 'deploy-action-carryover-run-and-archive'
        Text = 'После прогона без комплекта deploy.ps1 подхватывает невыполненные проверенные действия из предыдущего прогона при совпадении снимка, архивирует их после выполнения и не навязывает повторно, если они уже выполнены в рабочей.'
        Run = {
            param($Name)
            $sb = New-GitSandbox $Name -Extra @{ ActionsRegister = 'ВыполненныеДействия'; HistoryRegister = 'ЖурналОбновлений' }
            $gh = Get-FakeGh $sb
            $head = (Get-GhHead -Gh $gh -Branch 'main').Sha
            $a = '20261215-01-Первое'
            $b = '20261215-02-Второе'
            $makeBody = {
                param([string]$Title)
                return $utf8.GetBytes("// @Действие $Title`r`n// @Зачем для теста`r`n// @Автор Тест`r`n// @Задача 1`r`nЖурнал.Добавить(`"ok`");`r`n")
            }
            $depsText = @"
{
  "$a": [
    "extension/Адаптация",
    "processing/Печать"
  ],
  "$b": [
    "after/$a"
  ]
}
"@.Replace("`r`n", "`n")
            $seedCommit = New-GhCommit -Gh $gh -Parent $head -Changes @(
                [pscustomobject]@{ Path = "actions/$a.bsl"; Bytes = (& $makeBody 'Первое') },
                [pscustomobject]@{ Path = "actions/$b.bsl"; Bytes = (& $makeBody 'Второе') },
                [pscustomobject]@{ Path = 'actions/dependencies.json'; Bytes = $utf8.GetBytes($depsText) }
            ) -Message 'Добавить тестовые действия для переноса'
            Set-GhBranch -Gh $gh -Branch 'main' -Sha $seedCommit

            $procRef = '50000000-0000-0000-0000-000000000010'
            $procTemp = New-PrintProcessing '17.1' $printNew
            $procTemp.ref = $procRef
            $procProd = New-PrintProcessing '17.1' $printNew
            $procProd.ref = $procRef

            $com = New-ComState -TempHash 'h2' -ProdHash 'h2' -TempProcessings @($procTemp) -ProdProcessings @($procProd)
            $com.bases.erp_base.doneActions = @()
            $snapFile = Join-Path $sb 'snapshot.json'
            $snap = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments ('-SnapshotTemp "{0}"' -f $snapFile) -Com $com
            Check ($snap.ExitCode -eq 0) 'ошибка чтения тестового снимка'
            $snapBase = [IO.File]::ReadAllText($snapFile) | ConvertFrom-Json

            $cloneSnap = {
                param([string]$TestExtHash)
                $copy = ($snapBase | ConvertTo-Json -Depth 8) | ConvertFrom-Json
                $copy.extensions | Add-Member -NotePropertyName 'Тесты' -NotePropertyValue ([pscustomobject]@{ version = '1.0'; hash = $TestExtHash }) -Force
                return $copy
            }

            # Ранний прогон с проверенными действиями (как processingOnly после загрузки из git).
            $actRunDir = Join-Path $sb 'runs\20261215-005633'
            $actDir = Join-Path $actRunDir 'actions'
            New-Item -ItemType Directory -Path $actDir -Force | Out-Null
            $epf = Join-Path $actDir 'ДействияПослеОбновления.epf'
            [IO.File]::WriteAllBytes($epf, [byte[]]@(65, 66, 67))
            $depsObj = [ordered]@{
                $a = @('extension/Адаптация', 'processing/Печать')
                $b = @("after/$a")
            }
            $proof = @{
                ids = @($a, $b); sha256 = (Get-FileHash -LiteralPath $epf).Hash; commit = $seedCommit; branch = 'main'
                done = 'ВыполненныеДействия'; history = 'ЖурналОбновлений'; dependencies = $depsObj
            }
            $verdictOld = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; processingOnly = $true; kit = 'C:\kit\sample'; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = (& $cloneSnap 't1'); requestedActionIds = @($a, $b); verifiedActions = $proof
                kitProcessings = @(@{ objectName = 'Печать'; targetRef = $procRef; newVersion = '17.1' })
            }
            $oldVerdictPath = Join-Path $actRunDir 'verdict.json'
            [IO.File]::WriteAllText($oldVerdictPath, ($verdictOld | ConvertTo-Json -Depth 8), $utf8)
            [IO.File]::WriteAllLines((Join-Path $actRunDir 'actions.txt'), @("action=$a|already", "action=$b|already", 'status=ok'), $utf8)

            # Промежуточный красный прогон без комплекта.
            $midRunDir = Join-Path $sb 'runs\20261215-011028'
            New-Item -ItemType Directory -Path $midRunDir -Force | Out-Null
            $verdictMid = @{
                baseKey = 'erp_temp_test'; verdict = 'RED'; kit = ''; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = (& $cloneSnap 't2'); requestedActionIds = @(); verifiedActions = $null; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $midRunDir 'verdict.json'), ($verdictMid | ConvertTo-Json -Depth 8), $utf8)

            # Последний жёлтый прогон без комплекта (другой хеш неразвёртываемого расширения Тесты не мешает).
            $lastRunDir = Join-Path $sb 'runs\20261215-020356'
            New-Item -ItemType Directory -Path $lastRunDir -Force | Out-Null
            $verdictLast = @{
                baseKey = 'erp_temp_test'; verdict = 'YELLOW'; processingOnly = $false; kit = ''; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = (& $cloneSnap 't2'); requestedActionIds = @(); verifiedActions = $null; kitProcessings = @()
            }
            $lastVerdictPath = Join-Path $lastRunDir 'verdict.json'
            [IO.File]::WriteAllText($lastVerdictPath, ($verdictLast | ConvertTo-Json -Depth 8), $utf8)

            # Кейс 1: перенесённые действия появляются в меню, выполняются и архивируются.
            $answers = @(@{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Выполнить только проверенные действия' }, $deployNameAnswer)
            $r1 = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Com $com -Answers $answers -Fake @{ actions = @(@{ done = @($a, $b) }) }
            Check-DeployCommon $r1
            Check ($r1.ExitCode -eq 0 -and $r1.Unexpected.Count -eq 0) ("кейс 1: ожидали код 0, получили {0}; вывод: {1}" -f $r1.ExitCode, ($r1.Output -join ' '))
            Check (@($r1.Calls | Where-Object { $_.Line -match 'actions;in=' }).Count -eq 1) 'кейс 1: проверенные действия не запустились'
            $rec1 = Get-DeployRecord $sb
            Check ($null -ne $rec1 -and $rec1.gate.run -ceq '20261215-020356' -and $rec1.actions.gateRun -ceq '20261215-005633') 'кейс 1: неверные ссылки на прогоны в deploy.json'
            Check ($rec1.gate.verdictHash -cne $rec1.actions.verdictHash) 'кейс 1: verdictHash прогона и прогона действий должны различаться'
            Check ($rec1.gate.verdictHash -ieq (Get-FileHash -LiteralPath $lastVerdictPath).Hash) 'кейс 1: gate.verdictHash не совпал с последним прогоном'
            Check ($rec1.actions.verdictHash -ieq (Get-FileHash -LiteralPath $oldVerdictPath).Hash) 'кейс 1: actions.verdictHash не совпал с прогоном действий'
            Check (Test-Path -LiteralPath (Join-Path $actRunDir 'released.txt')) 'кейс 1: не записана отметка released.txt для прогона действий'

            # Имитируем, что действия записались в регистр рабочей базы, и проверяем архивацию + кейс 2 (идемпотентность).
            $com.bases.erp_base.doneActions = @($a, $b)
            Reset-FakeState $sb
            $r2 = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-StatusOnly' -Com $com
            Check ($r2.ExitCode -eq 0) ("кейс 2: -StatusOnly завершился с кодом {0}" -f $r2.ExitCode)
            $out2 = $r2.Output -join ' '
            Check ($out2 -notmatch 'невыполненные проверенные действия взяты из прогона') ("кейс 2: уже выполненные в рабочей действия не должны подхватываться: {0}" -f $out2)

            $exitAnswers = @(@{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Выход$' })
            $r2menu = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Com $com -Answers $exitAnswers
            Check ($r2menu.ExitCode -eq 0 -and $r2menu.Unexpected.Count -eq 0) 'кейс 2: выход из меню завершился ошибкой'
            Check (($r2menu.Output -join ' ') -notmatch 'Выполнить только проверенные действия') 'кейс 2: в меню остался пункт для уже выполненных действий'
        }
    },
    @{
        Name = 'deploy-action-carryover-resume-and-mode1'
        Text = 'Перенесённые действия поддерживают продолжение (-Resume) после actionsFailed и выполняются совместно с обновлением расширений в режиме 1.'
        Run = {
            param($Name)
            $sb = New-GitSandbox $Name -Extra @{ ActionsRegister = 'ВыполненныеДействия'; HistoryRegister = 'ЖурналОбновлений' }
            $gh = Get-FakeGh $sb
            $head = (Get-GhHead -Gh $gh -Branch 'main').Sha
            $a = '20261215-01-Первое'
            $b = '20261215-02-Второе'
            $makeBody = {
                param([string]$Title)
                return $utf8.GetBytes("// @Действие $Title`r`n// @Зачем для теста`r`n// @Автор Тест`r`n// @Задача 1`r`nЖурнал.Добавить(`"ok`");`r`n")
            }
            $depsText = "{`n  `"$a`": [`"extension/Доработки`"],`n  `"$b`": [`"after/$a`"]`n}`n"
            $seedCommit = New-GhCommit -Gh $gh -Parent $head -Changes @(
                [pscustomobject]@{ Path = "actions/$a.bsl"; Bytes = (& $makeBody 'Первое') },
                [pscustomobject]@{ Path = "actions/$b.bsl"; Bytes = (& $makeBody 'Второе') },
                [pscustomobject]@{ Path = 'actions/dependencies.json'; Bytes = $utf8.GetBytes($depsText) }
            ) -Message 'Добавить действия для resume и mode 1'
            Set-GhBranch -Gh $gh -Branch 'main' -Sha $seedCommit

            $com = New-ComState -TempHash 'h2' -ProdHash 'h2'
            $com.bases.erp_base.doneActions = @()
            $checked = @{ ok = $true; extensions = @{ 'Адаптация' = @{ version = '2.0'; hash = 'h2' }; 'Доработки' = @{ version = '1.0'; hash = 'hd' } }; processings = @{} }

            $actRunDir = Join-Path $sb 'runs\20261215-005633'
            $actDir = Join-Path $actRunDir 'actions'
            New-Item -ItemType Directory -Path $actDir -Force | Out-Null
            $epf = Join-Path $actDir 'ДействияПослеОбновления.epf'
            [IO.File]::WriteAllBytes($epf, [byte[]]@(70, 71))
            $proof = @{
                ids = @($a, $b); sha256 = (Get-FileHash -LiteralPath $epf).Hash; commit = $seedCommit; branch = 'main'
                done = 'ВыполненныеДействия'; history = 'ЖурналОбновлений'
                dependencies = [ordered]@{ $a = @('extension/Доработки'); $b = @("after/$a") }
            }
            $vOld = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; processingOnly = $true; kit = 'C:\kit\sample'; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = $checked; requestedActionIds = @($a, $b); verifiedActions = $proof; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $actRunDir 'verdict.json'), ($vOld | ConvertTo-Json -Depth 8), $utf8)

            $lastRunDir = Join-Path $sb 'runs\20261215-020356'
            New-Item -ItemType Directory -Path $lastRunDir -Force | Out-Null
            $vLast = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; processingOnly = $false; kit = ''; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = $checked; requestedActionIds = @(); verifiedActions = $null; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $lastRunDir 'verdict.json'), ($vLast | ConvertTo-Json -Depth 8), $utf8)
            [IO.File]::WriteAllText((Join-Path $lastRunDir 'checkcanapply.log'), 'OK', $utf8)

            # Кейс 3: сбой второго действия -> -Resume докатывает второе действие и архивирует оба.
            $ansActions = @(@{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Выполнить только проверенные действия' }, $deployNameAnswer)
            $rFail = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Com $com -Answers $ansActions -Fake @{ actions = @(@{ done = @($a); fail = $b }) }
            Check ($rFail.ExitCode -ne 0) 'кейс 3: ожидали ошибку при падении второго действия'
            $recFail = Get-DeployRecord $sb
            Check ($recFail.outcome -ceq 'actionsFailed' -and $recFail.gate.run -ceq '20261215-020356' -and $recFail.actions.gateRun -ceq '20261215-005633') 'кейс 3: неверный журнал при actionsFailed'

            $com.bases.erp_base.doneActions = @($a)
            Reset-FakeState $sb
            $rResume = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-Resume' -Com $com -Answers @($deployNameAnswer) -Fake @{ actions = @(@{ already = @($a); done = @($b) }) }
            Check-DeployCommon $rResume
            Check ($rResume.ExitCode -eq 0 -and $rResume.Unexpected.Count -eq 0) ("кейс 3: -Resume завершился ошибкой {0}: {1}" -f $rResume.ExitCode, ($rResume.Output -join ' '))
            $recResume = Get-DeployRecord $sb
            Check ($recResume.outcome -ceq 'updated' -and $recResume.actions.gateRun -ceq '20261215-005633') 'кейс 3: после -Resume неверный итог'

            # Кейс 4: совместное обновление расширений (режим 1) + перенесённые действия в одном выпуске.
            $comMode1 = New-ComState -TempHash 'h2' -ProdHash 'h1'
            $comMode1.bases.erp_base.doneActions = @()
            Reset-FakeState $sb
            $ansMode1 = @(@{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Обновить все расширения' }, $deployNameAnswer)
            $rMode1 = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Com $comMode1 -Answers $ansMode1 -Fake @{ actions = @(@{ done = @($a, $b) }) }
            Check-DeployCommon $rMode1
            Check ($rMode1.ExitCode -eq 0 -and $rMode1.Unexpected.Count -eq 0) ("кейс 4: mode=1 завершился ошибкой {0}: {1}" -f $rMode1.ExitCode, ($rMode1.Output -join ' '))
            Check (@($rMode1.Calls | Where-Object { $_.Line -match '/UpdateDBCfg' }).Count -ge 1) 'кейс 4: расширение не обновилось'
            Check (@($rMode1.Calls | Where-Object { $_.Line -match 'actions;in=' }).Count -eq 1) 'кейс 4: перенесённые действия не выполнились вместе с mode=1'
        }
    },
    @{
        Name = 'deploy-action-carryover-guards'
        Text = 'Перенос действий блокируется при расхождении хешей checkedState, при провале действий в последнем прогоне и при промежуточном комплекте.'
        Run = {
            param($Name)
            $config = $deployConfig.Clone()
            $config['ActionsRegister'] = 'ВыполненныеДействия'
            $config['HistoryRegister'] = 'ЖурналОбновлений'
            $sb = New-Sandbox $Name -Config $config
            $a = '20261215-01-Первое'
            $com = New-ComState -TempHash 'h2' -ProdHash 'h2'
            $com.bases.erp_base.doneActions = @()

            $actRunDir = Join-Path $sb 'runs\20261215-005633'
            $actDir = Join-Path $actRunDir 'actions'
            New-Item -ItemType Directory -Path $actDir -Force | Out-Null
            $epf = Join-Path $actDir 'ДействияПослеОбновления.epf'
            [IO.File]::WriteAllBytes($epf, [byte[]]@(80, 81))
            $checkedOld = @{ ok = $true; extensions = @{ 'Адаптация' = @{ version = '2.0'; hash = 'h2' }; 'Доработки' = @{ version = '1.0'; hash = 'hd' } }; processings = @{} }
            $proof = @{
                ids = @($a); sha256 = (Get-FileHash -LiteralPath $epf).Hash; commit = 'abc'; branch = 'main'
                done = 'ВыполненныеДействия'; history = 'ЖурналОбновлений'
                dependencies = [ordered]@{ $a = @('extension/Адаптация') }
            }
            $vOld = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; processingOnly = $true; kit = 'C:\kit\sample'; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = $checkedOld; requestedActionIds = @($a); verifiedActions = $proof; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $actRunDir 'verdict.json'), ($vOld | ConvertTo-Json -Depth 8), $utf8)

            # Кейс 5: расхождение хеша Адаптация в последнем прогоне -> переноса нет.
            $lastRunDir = Join-Path $sb 'runs\20261215-020356'
            New-Item -ItemType Directory -Path $lastRunDir -Force | Out-Null
            $checkedDiff = @{ ok = $true; extensions = @{ 'Адаптация' = @{ version = '2.1'; hash = 'h3' }; 'Доработки' = @{ version = '1.0'; hash = 'hd' } }; processings = @{} }
            $vDiff = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; kit = ''; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = $checkedDiff; requestedActionIds = @(); verifiedActions = $null; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $lastRunDir 'verdict.json'), ($vDiff | ConvertTo-Json -Depth 8), $utf8)
            $rDiff = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-StatusOnly' -Com $com
            Check ($rDiff.ExitCode -eq 0 -and ($rDiff.Output -join ' ') -notmatch 'невыполненные проверенные действия взяты из прогона') 'кейс 5: действия подхватились несмотря на расхождение хеша расширения'

            # Кейс 6а: в последнем прогоне действия были запрошены и провалились -> не маскируем старым прогоном.
            $vFailedReq = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; kit = ''; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = $checkedOld; requestedActionIds = @($a); verifiedActions = $null; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $lastRunDir 'verdict.json'), ($vFailedReq | ConvertTo-Json -Depth 8), $utf8)
            $ansMode1 = @(@{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Обновить все расширения' })
            $rFailReq = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Com $com -Answers $ansMode1
            Check ($rFailReq.ExitCode -ne 0 -and ($rFailReq.Output -join ' ') -match 'нет подтверждённого исполнителя действий этого прогона') ("кейс 6а: провал действий в последнем прогоне был замаскирован; вывод: {0}" -f ($rFailReq.Output -join ' '))

            # Кейс 6б: промежуточный прогон с другим комплектом без действий блокирует перенос через него.
            $vClean = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; kit = ''; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = $checkedOld; requestedActionIds = @(); verifiedActions = $null; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $lastRunDir 'verdict.json'), ($vClean | ConvertTo-Json -Depth 8), $utf8)
            $midKitDir = Join-Path $sb 'runs\20261215-011028'
            New-Item -ItemType Directory -Path $midKitDir -Force | Out-Null
            $vMidKit = @{
                baseKey = 'erp_temp_test'; verdict = 'GREEN'; kit = 'C:\kit\other'; steps = @(); kitDecision = ''; gateVersion = 'test'
                checkedState = $checkedOld; requestedActionIds = @(); verifiedActions = $null; kitProcessings = @()
            }
            [IO.File]::WriteAllText((Join-Path $midKitDir 'verdict.json'), ($vMidKit | ConvertTo-Json -Depth 8), $utf8)
            $rMidKit = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-StatusOnly' -Com $com
            Check ($rMidKit.ExitCode -eq 0 -and ($rMidKit.Output -join ' ') -notmatch 'невыполненные проверенные действия взяты из прогона') 'кейс 6б: перенос перепрыгнул через промежуточный комплект без действий'
        }
    }
)