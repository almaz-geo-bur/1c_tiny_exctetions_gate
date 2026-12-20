#requires -Version 5.1
@(
    @{
        Name = 'shared-run-target'
        Text = 'Оба имени ведут к одной проверенной регистрации. Похожая база, устаревшее доказательство и подмена отчёта не проходят.'
        Run = {
            param($Name)
            . (Join-Path $ciRoot 'common.ps1')
            $id = 'cluster-a/temp/sql'
            $v = [pscustomobject]@{ runId = '20260101-010101'; server = 'alias'; baseKey = 'test'; checkedState = @{ ok = $true; base = 'test' } }
            $null = [IO.Directory]::CreateDirectory($workRoot)
            $path = Join-Path $workRoot ($Name + '.json')
            [IO.File]::WriteAllText($path, ($v | ConvertTo-Json))
            $cfg = @{ Server = 'host'; Base = 'test'; GateExchangeBase = 'test'; GateExchangeServers = @('host','alias')
                GateExchangeTarget = (Get-GateTargetDigest $id); GateExchangeEarlier = @{ '20260101-010101' = (Get-FileHash -LiteralPath $path).Hash } }
            Assert-GateRunServer $cfg $v $path $id
            [IO.File]::AppendAllText($path,' ')
            foreach ($tryId in @($id,'other','')) {
                $failed = $false
                try { Assert-GateRunServer $cfg $v $path $tryId } catch { $failed = $true }
                Check $failed 'Изменённый файл или другая регистрация'
            }
            $v | Add-Member NoteProperty targetDigest (Get-GateTargetDigest $id)
            Assert-GateRunServer $cfg $v $path $id
            foreach ($other in @('unknown','host','alias')) {
                $v.server = $other
                $failed = $false
                $tryId = if ($other -eq 'unknown') { $id } else { 'other' }
                try { Assert-GateRunServer $cfg $v $path $tryId } catch { $failed = $true }
                Check $failed "Другая цель $other прошла"
            }
        }
    }
    @{
        Name = 'shared-run-busy'
        Text = 'Оператор и фоновая загрузка на другом компьютере используют один запрет. При занятости или недоступности каталога ничего не загружаем.'
        Run = {
            param($Name)
            $dir = Join-Path $workRoot ($Name + '-exchange')
            $null = [IO.Directory]::CreateDirectory($dir)
            $sb = New-GitSandbox $Name -Extra @{ GateExchangeDir = $dir; GateExchangeBase = 'erp_temp_test'; GateExchangeServers = @('fake') }
            $guard = [IO.File]::Open((Join-Path $dir 'transfer.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
            try {
                foreach ($argsTest in @('-GitImport -GitUnattended','-Prepare','-ApplyPrepared','')) {
                    $result = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments $argsTest -Com (New-ComState)
                    Check ($result.ExitCode -ne 0 -and ($result.Output -join ' ') -match 'занят общий каталог') ("Конфликт не пойман для «{0}». {1}" -f $argsTest, ($result.Output -join ' '))
                    Check (-not (Test-Path -LiteralPath (Join-Path $sb 'git\ext\last-import.json'))) 'Импорт уже начался'
                }
            } finally { $guard.Dispose() }
            . (Join-Path $ciRoot 'common.ps1')
            $next = Enter-GateTransfer $dir
            $next.Dispose()
            $denied = $false
            try { $null = Enter-GateTransfer (Join-Path $dir 'missing') } catch { $denied = $true }
            Check $denied 'При недоступности нельзя переходить на локальную блокировку'
        }
    }
    @{
        Name = 'shared-run-proof'
        Text = 'На втором компьютере видны актуальный результат и действия предыдущей загрузки. Нельзя принять другой сервер, скрыть красный результат или заменить исполнитель.'
        Run = {
            param($Name)
            $sb = New-GitSandbox $Name
            $gh = Get-FakeGh $sb
            $mod = New-ContractDeployModule
            $share = Join-Path $sb 'exchange'
            $null = [IO.Directory]::CreateDirectory($share)
            $ids = @('20260101-010101','20260101-010102','20260101-010103','20260101-010104')
            $epf = Join-Path $share 'sample.epf'
            [IO.File]::WriteAllText($epf,'test')
            $hash = (Get-FileHash -LiteralPath $epf).Hash
            $changes = @()
            for ($n = 0; $n -lt 4; $n++) {
                $id = $ids[$n]
                $v = @{ server = 'fake'; runId = $id; baseKey = 'test'; verdict = 'GREEN'; kit = ''; requestedActionIds = @() }
                if ($n -eq 0) { $v.kit = 'kit'; $v.verifiedActions = @{ sha256 = $hash; ids = @('a') }; $v.requestedActionIds = @('a') }
                if ($n -eq 2) { $v.verdict = 'RED' }
                if ($n -eq 3) { $v.server = 'elsewhere' }
                $changes += [pscustomobject]@{ Path = "runs/$id/verdict.json"; Bytes = $utf8.GetBytes(($v | ConvertTo-Json -Depth 6)) }
                $changes += [pscustomobject]@{ Path = "runs/$id/unittests.txt"; Bytes = $utf8.GetBytes('ok') }
            }
            $seed = New-GhCommit -Gh $gh -Parent '' -Changes $changes -Message 'Итоги'
            Set-GhBranch -Gh $gh -Branch 'reports' -Sha $seed -Create
            $local = Join-Path $sb 'second'
            $action = Join-Path $share ($hash + '.epf')
            [IO.File]::WriteAllText($action,'bad')
            $sync = {
                param($RootDir, $Source, $Dir, $Dest)
                . (Join-Path $RootDir 'common.ps1')
                . (Join-Path $RootDir 'github.ps1')
                Sync-GateRunHistory $Source 'reports' $Dir $Dest 'test' @('fake')
            }
            $why = ''
            try { & $mod $sync $ciRoot $gh $share $local } catch { $why = $_.Exception.Message }
            Check ($why -match 'сумм') "Подмена исполнителя не обнаружена. $why"
            Check (-not (Test-Path (Join-Path $local ($ids[1] + '\verdict.json')))) 'Опубликована неполная цепочка'
            [IO.File]::Copy($epf,$action,$true)
            & $mod $sync $ciRoot $gh $share $local
            & $mod $sync $ciRoot $gh $share $local
            $found = @(Get-ChildItem -LiteralPath $local -Directory | Sort-Object Name)
            Check ($found.Count -eq 3) 'Неверное количество итогов'
            Check ((Get-Content (Join-Path $found[2].FullName 'verdict.json') -Raw -Encoding UTF8 | ConvertFrom-Json).verdict -eq 'RED') 'Выбран старый зелёный результат'
            Check ((Get-FileHash -LiteralPath (Join-Path $found[0].FullName 'actions\ДействияПослеОбновления.epf')).Hash -eq $hash) 'Исполнитель потерян'
            [IO.File]::WriteAllText((Join-Path $share '20260101-010105.pending'),'')
            $blocked = $false
            try { & $mod $sync $ciRoot $gh $share $local } catch { $blocked = $true }
            Check $blocked 'Выпуск со старым результатом до публикации нового'
        }
    }
)
