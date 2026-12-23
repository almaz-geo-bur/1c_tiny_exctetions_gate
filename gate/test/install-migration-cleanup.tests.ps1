#requires -Version 5.1

@(
    @{
        Name = 'install-cleanup-blocks-menu-and-entrypoints'
        Text = 'Обновление удаляет старые точки входа site-migration (cli.ps1, orchestrate.py, menu.ps1), а меню гейта не реактивируется даже при остаточном menu.ps1.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $installScript = Join-Path $repoRoot 'install.ps1'
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)

            Copy-Item -LiteralPath $installScript -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'settings.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1', 'operation-report.ps1', 'operations.ps1', 'github.ps1', 'deploy.ps1', 'deploy-pipeline.ps1', 'erp-update.ps1', 'cluster-target.ps1', 'canary-users.ps1', 'locks.ps1', 'post-update.ps1', 'timeline.ps1', 'selfcheck-compare.ps1', 'report.ps1', 'stats.ps1', 'nightly.ps1', 'unittests.ps1', 'unittests-cli.ps1', 'update.ps1', 'publish.ps1', 'delivery.ps1', 'delivery-parcel.ps1', 'delivery-worker.ps1', 'delivery-designer.ps1', 'delivery-git.ps1', 'meta-ib.ps1')) {
                $srcF = Join-Path $ciRoot $f
                if (Test-Path -LiteralPath $srcF -PathType Leaf) {
                    Copy-Item -LiteralPath $srcF -Destination (Join-Path $kitCi $f) -Force
                }
            }

            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), '# old gate', $utf8Bom)
            [IO.File]::WriteAllText((Join-Path $target 'config.psd1'), "@{`r`n    Base = 'erp_temp'`r`n}`r`n", $utf8Bom)
            $migDir = Join-Path $target 'site-migration'
            [void][IO.Directory]::CreateDirectory((Join-Path $migDir 'harness'))
            [IO.File]::WriteAllText((Join-Path $migDir 'engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            foreach ($ep in @('cli.ps1', 'menu.ps1', 'operation.ps1', 'orchestrate.py', 'migration_1c.py', 'plan.json', 'stages.json')) {
                [IO.File]::WriteAllText((Join-Path $migDir $ep), '# legacy', $utf8)
            }

            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }

            foreach ($ep in @('cli.ps1', 'menu.ps1', 'operation.ps1', 'orchestrate.py')) {
                Check (-not (Test-Path -LiteralPath (Join-Path $migDir $ep))) ("осталась старая точка входа site-migration\\{0}" -f $ep)
            }
            Check (-not (Test-Path -LiteralPath $migDir)) 'пустая папка site-migration не была удалена'

            # Даже если остаточный site-migration\menu.ps1 снова оказался в папке гейта, run.ps1 и settings.ps1 его не показывают и не запускают.
            [void][IO.Directory]::CreateDirectory($migDir)
            $marker = Join-Path $target 'leftover-called.txt'
            [IO.File]::WriteAllLines((Join-Path $migDir 'menu.ps1'), [string[]]@(
                'param([string]$GateRoot, [System.Collections.IDictionary]$GateSettings, [switch]$SettingsOnly)',
                ('[IO.File]::WriteAllText("{0}", "called")' -f ($marker -replace '\\', '\\'))
            ), $utf8Bom)

            $sb = New-Sandbox ($Name + '_menu')
            [void][IO.Directory]::CreateDirectory((Join-Path $sb 'site-migration'))
            Copy-Item -LiteralPath (Join-Path $migDir 'menu.ps1') -Destination (Join-Path $sb 'site-migration\menu.ps1') -Force
            $rs = Invoke-Script -Sandbox $sb -Script 'settings.ps1' -Answers @(@{ Kind = 'one'; Header = '^Настройки: '; Item = '^Готово$' })
            Check ($rs.ExitCode -eq 0) ("settings.ps1 завершился с кодом {0}: {1}" -f $rs.ExitCode, $rs.Stderr)
            Check (($rs.Output -join "`n") -notmatch 'Перенос УТ и бухгалтерии') 'в settings.ps1 активировался пункт переноса'
            $rm = Invoke-Script -Sandbox $sb -Answers @(@{ Kind = 'one'; Header = '^Гейт расширений:'; Item = '^Выход$' })
            Check ($rm.ExitCode -eq 0) ("run.ps1 завершился с кодом {0}: {1} | {2}" -f $rm.ExitCode, ($rm.Output -join ' '), $rm.Stderr)
            Check (($rm.Output -join "`n") -notmatch 'Перенос УТ и бухгалтерии') 'в run.ps1 активировался пункт переноса'
            Check (-not (Test-Path -LiteralPath $marker)) 'остаточный site-migration\menu.ps1 был вызван'
        }
    }
    @{
        Name = 'install-cleanup-path-and-ownership-check'
        Text = 'Проверка пути внутри корня установки не допускает удаления по внешним путям или через junction/симлинк.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            $outside = Join-Path $workRoot ($Name + '_outside')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)
            [void][IO.Directory]::CreateDirectory($outside)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }

            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), '# old gate', $utf8Bom)
            [IO.File]::WriteAllText((Join-Path $outside 'engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $outside 'orchestrate.py'), '# external file', $utf8)

            $linkPath = Join-Path $target 'site-migration'
            $null = & cmd.exe /c ('mklink /J "{0}" "{1}"' -f $linkPath, $outside) 2>&1
            Check (Test-Path -LiteralPath $linkPath) 'не удалось создать тестовый junction для проверки защиты пути'

            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath 3>$null | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }

            Check (Test-Path -LiteralPath (Join-Path $outside 'orchestrate.py')) 'файл за пределами корня установки был удалён через junction'
            Check (Test-Path -LiteralPath (Join-Path $outside 'engine-manifest.json')) 'манифест во внешней папке был удалён'
        }
    }
    @{
        Name = 'install-cleanup-preserves-user-files'
        Text = 'Очистка site-migration не удаляет пользовательские файлы вне манифеста старой поставки.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }

            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), '# old gate', $utf8Bom)
            $migDir = Join-Path $target 'site-migration'
            [void][IO.Directory]::CreateDirectory((Join-Path $migDir 'custom'))
            [void][IO.Directory]::CreateDirectory((Join-Path $migDir 'secrets'))
            [IO.File]::WriteAllText((Join-Path $migDir 'engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'orchestrate.py'), '# legacy', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'cli.ps1'), '# legacy', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'user-notes.txt'), 'keep-me-1', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'custom\report.xlsx'), 'keep-me-2', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'secrets\local.key'), 'keep-me-3', $utf8)

            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }

            Check (-not (Test-Path -LiteralPath (Join-Path $migDir 'orchestrate.py'))) 'orchestrate.py из старой поставки не удалён'
            Check (-not (Test-Path -LiteralPath (Join-Path $migDir 'cli.ps1'))) 'cli.ps1 из старой поставки не удалён'
            Check ([IO.File]::ReadAllText((Join-Path $migDir 'user-notes.txt')) -ceq 'keep-me-1') 'удалён пользовательский user-notes.txt'
            Check ([IO.File]::ReadAllText((Join-Path $migDir 'custom\report.xlsx')) -ceq 'keep-me-2') 'удалён пользовательский custom\report.xlsx'
            Check ([IO.File]::ReadAllText((Join-Path $migDir 'secrets\local.key')) -ceq 'keep-me-3') 'удалён пользовательский секрет'
        }
    }
    @{
        Name = 'install-cleanup-preserves-runs-history-backups-settings-creds'
        Text = 'Обновление сохраняет migration-runs, историю, бэкапы, config.psd1 и учётные данные.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }

            foreach ($d in @('migration-runs\20261212-010000-test', 'runs\001', 'baseline', 'secrets', 'state', 'site-migration')) {
                [void][IO.Directory]::CreateDirectory((Join-Path $target $d))
            }
            $cfgBody = "@{`r`n    Base = 'erp_temp'`r`n    Server = 'srv-test'`r`n}`r`n"
            [IO.File]::WriteAllText((Join-Path $target 'config.psd1'), $cfgBody, $utf8Bom)
            [IO.File]::WriteAllText((Join-Path $target 'config.psd1.bak'), 'backup-cfg', $utf8Bom)
            [IO.File]::WriteAllText((Join-Path $target 'migration-runs\20261212-010000-test\result.json'), '{"state":"ok"}', $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'runs\001\verdict.json'), '{"verdict":"GREEN"}', $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'baseline\clean.dt'), 'dt-backup', $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'secrets\admin.txt'), 'encrypted-pass', $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'state\migration-profile-local.json'), '{"address":"localhost\\erp"}', $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'site-migration\engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'site-migration\orchestrate.py'), '# legacy', $utf8)

            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }

            Check ([IO.File]::ReadAllText((Join-Path $target 'config.psd1')) -ceq $cfgBody) 'config.psd1 перезаписан'
            Check ([IO.File]::ReadAllText((Join-Path $target 'config.psd1.bak')) -ceq 'backup-cfg') 'config.psd1.bak потерян'
            Check ([IO.File]::ReadAllText((Join-Path $target 'migration-runs\20261212-010000-test\result.json')) -ceq '{"state":"ok"}') 'migration-runs потерян'
            Check ([IO.File]::ReadAllText((Join-Path $target 'runs\001\verdict.json')) -ceq '{"verdict":"GREEN"}') 'история runs потеряна'
            Check ([IO.File]::ReadAllText((Join-Path $target 'baseline\clean.dt')) -ceq 'dt-backup') 'бэкап baseline потерян'
            Check ([IO.File]::ReadAllText((Join-Path $target 'secrets\admin.txt')) -ceq 'encrypted-pass') 'секреты потеряны'
            Check ([IO.File]::ReadAllText((Join-Path $target 'state\migration-profile-local.json')) -ceq '{"address":"localhost\\erp"}') 'профиль в state потерян'
            Check (-not (Test-Path -LiteralPath (Join-Path $target 'site-migration'))) 'site-migration не очищена'
        }
    }
    @{
        Name = 'install-cleanup-never-interrupts-active-migration'
        Text = 'Установщик не прерывает активный перенос и останавливает обновление при удержанной блокировке migration-*.lock.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }

            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), '# untouched-old-run', $utf8Bom)
            $stateDir = Join-Path $target 'state'
            $migDir = Join-Path $target 'site-migration'
            [void][IO.Directory]::CreateDirectory($stateDir)
            [void][IO.Directory]::CreateDirectory($migDir)
            [IO.File]::WriteAllText((Join-Path $migDir 'engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'orchestrate.py'), '# active-engine', $utf8)
            $lockPath = Join-Path $stateDir 'migration-active.lock'
            [IO.File]::WriteAllText($lockPath, '0', $utf8)

            $lockStream = [IO.File]::Open($lockPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
            $lockStream.Lock(0, 1)
            $errMsg = ''
            try {
                try {
                    & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
                } catch {
                    $errMsg = $_.Exception.Message
                }
            } finally {
                try { $lockStream.Unlock(0, 1) } catch {}
                $lockStream.Dispose()
            }

            Check ($errMsg -match 'активный прогон переноса') ("ожидали остановку по активной блокировке, получили: {0}" -f $errMsg)
            Check (Test-Path -LiteralPath (Join-Path $migDir 'orchestrate.py')) 'активный site-migration\orchestrate.py был удалён'
            Check ([IO.File]::ReadAllText((Join-Path $target 'run.ps1')) -ceq '# untouched-old-run') 'run.ps1 был перезаписан при активном переносе'
        }
    }
    @{
        Name = 'install-cleanup-blocks-open-date-bans'
        Text = 'Установщик останавливается с понятным предупреждением, если незавершённый перенос оставил снятыми даты запрета (date-ban-state.json).'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }

            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), '# old-gate', $utf8Bom)
            $runDir = Join-Path $target 'migration-runs\20261212-020000-incomplete'
            $migDir = Join-Path $target 'site-migration'
            [void][IO.Directory]::CreateDirectory($runDir)
            [void][IO.Directory]::CreateDirectory($migDir)
            [IO.File]::WriteAllText((Join-Path $migDir 'engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'orchestrate.py'), '# legacy', $utf8)
            $banPath = Join-Path $runDir 'date-ban-state.json'
            [IO.File]::WriteAllText($banPath, '{"disabled_by_gate":true,"rows_before":5,"restored":false}', $utf8)

            $errMsg = ''
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
            } catch {
                $errMsg = $_.Exception.Message
            }

            Check ($errMsg -match 'даты запрета' -and $errMsg -match 'date-ban-state\.json') ("неверное предупреждение о датах запрета: {0}" -f $errMsg)
            Check (Test-Path -LiteralPath (Join-Path $migDir 'orchestrate.py')) 'site-migration удалена до восстановления дат запрета'
            Check ([IO.File]::ReadAllText((Join-Path $target 'run.ps1')) -ceq '# old-gate') 'обновление не остановилось при снятых датах запрета'

            # После восстановления дат запрета обновление проходит успешно.
            [IO.File]::WriteAllText($banPath, '{"disabled_by_gate":false,"rows_before":5,"restored":true}', $utf8)
            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }
            Check (-not (Test-Path -LiteralPath $migDir)) 'после восстановления дат запрета site-migration не очищена'
        }
    }
    @{
        Name = 'install-cleanup-idempotent-rerun'
        Text = 'Повторный запуск install.ps1 идемпотентен и проходит без ошибок.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }

            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), '# old gate', $utf8Bom)
            [IO.File]::WriteAllText((Join-Path $target 'config.psd1'), "@{`r`n    Base = 'erp_temp'`r`n}`r`n", $utf8Bom)
            $migDir = Join-Path $target 'site-migration'
            [void][IO.Directory]::CreateDirectory($migDir)
            [IO.File]::WriteAllText((Join-Path $migDir 'engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'orchestrate.py'), '# legacy', $utf8)

            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }

            Check (-not (Test-Path -LiteralPath $migDir)) 'после повторного запуска появилась site-migration'
            Check ([IO.File]::ReadAllText((Join-Path $target 'config.psd1')) -match 'erp_temp') 'повторный запуск повредил config.psd1'
        }
    }
    @{
        Name = 'install-cleanup-only-confirmed-legacy'
        Text = 'Папка site-migration без признаков старой поставки не очищается.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)
            [void][IO.Directory]::CreateDirectory($target)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }

            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), '# old gate', $utf8Bom)
            $migDir = Join-Path $target 'site-migration'
            [void][IO.Directory]::CreateDirectory($migDir)
            [IO.File]::WriteAllText((Join-Path $migDir 'README.md'), '# user directory', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'my-script.ps1'), 'Write-Host ok', $utf8)

            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath 3>$null | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }

            Check (Test-Path -LiteralPath (Join-Path $migDir 'README.md')) 'удалён README.md из неподтверждённой папки'
            Check (Test-Path -LiteralPath (Join-Path $migDir 'my-script.ps1')) 'удалён my-script.ps1 из неподтверждённой папки'
        }
    }
    @{
        Name = 'install-cleanup-update-preserves-settings-and-secrets'
        Text = 'update.ps1 применяет комплект через install.ps1 с очисткой site-migration без потери config.psd1 и секретов и сохраняет ci.exe при отказе.'
        Run = {
            param($Name)
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $repoRoot = Split-Path -Parent $ciRoot
            $target = Join-Path $workRoot ($Name + '_target')
            $stage = Join-Path $workRoot ($Name + '_stage')
            $httpDir = Join-Path $workRoot ($Name + '_http')
            [void][IO.Directory]::CreateDirectory($target)
            [void][IO.Directory]::CreateDirectory((Join-Path $stage 'ci'))
            [void][IO.Directory]::CreateDirectory($httpDir)

            foreach ($f in @('run.ps1', 'update.ps1', 'ui.ps1', 'common.ps1', 'github.ps1', 'operations.ps1', 'operation-report.ps1', 'check.ps1', 'config.example.psd1')) {
                $srcF = Join-Path $ciRoot $f
                if (Test-Path -LiteralPath $srcF -PathType Leaf) {
                    Copy-Item -LiteralPath $srcF -Destination (Join-Path $target $f) -Force
                    Copy-Item -LiteralPath $srcF -Destination (Join-Path $stage ('ci\' + $f)) -Force
                }
            }
            # Старый run.ps1 в target имеет более раннюю версию; новый в комплекте - новую.
            $oldRun = [IO.File]::ReadAllText((Join-Path $target 'run.ps1'), $utf8Bom).Replace('Версия 00000000.000000.', 'Версия 20261201.000000.')
            [IO.File]::WriteAllText((Join-Path $target 'run.ps1'), $oldRun, $utf8Bom)
            $newRun = [IO.File]::ReadAllText((Join-Path $stage 'ci\run.ps1'), $utf8Bom).Replace('Версия 00000000.000000.', 'Версия 20261212.120000.')
            [IO.File]::WriteAllText((Join-Path $stage 'ci\run.ps1'), $newRun, $utf8Bom)
            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $stage 'install.ps1') -Force
            # Чтобы install.ps1 внутри update.ps1 не менял User PATH во время теста:
            $patchedInstall = [IO.File]::ReadAllText((Join-Path $stage 'install.ps1'), $utf8Bom).Replace('[switch]$SkipUserPath,', '[switch]$SkipUserPath = $true,')
            [IO.File]::WriteAllText((Join-Path $stage 'install.ps1'), $patchedInstall, $utf8Bom)

            $zipPath = Join-Path $workRoot ($Name + '.zip')
            [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath)
            $sha = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
            [IO.File]::Copy($zipPath, (Join-Path $httpDir 'asset.bin'), $true)

            $releasesJson = ConvertTo-Json -InputObject @(@{
                tag_name = 'gate-20261212.120000'
                published_at = '2026-12-12T12:00:00Z'
                draft = $false
                prerelease = $false
                body = 'Что нового'
                assets = @(@{
                    name = 'ci-gate_20261212.120000.zip'
                    url = 'https://api.github.com/repos/owner/repo/releases/assets/1'
                    digest = ('sha256:' + $sha)
                    size = (Get-Item -LiteralPath $zipPath).Length
                })
            }) -Depth 5
            $apiName = [regex]::Replace('https://api.github.com/repos/owner/repo/releases?per_page=30', '[^A-Za-z0-9.\-]', '_')
            $assetName = [regex]::Replace('https://api.github.com/repos/owner/repo/releases/assets/1', '[^A-Za-z0-9.\-]', '_')
            [IO.File]::WriteAllText((Join-Path $httpDir $apiName), $releasesJson, $utf8)
            [IO.File]::Copy($zipPath, (Join-Path $httpDir $assetName), $true)

            $cfgText = "@{`r`n    UpdateRepo = 'owner/repo'`r`n    Base = 'erp_temp_custom'`r`n    GitHubTokenPassFile = 'secrets\github.txt'`r`n}`r`n"
            [IO.File]::WriteAllText((Join-Path $target 'config.psd1'), $cfgText, $utf8Bom)
            [void][IO.Directory]::CreateDirectory((Join-Path $target 'secrets'))
            $dpapiToken = ConvertFrom-SecureString (ConvertTo-SecureString 'test-token-value' -AsPlainText -Force)
            [IO.File]::WriteAllText((Join-Path $target 'secrets\github.txt'), $dpapiToken, $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'secrets\admin.txt'), 'admin-secret-marker', $utf8)
            [IO.File]::WriteAllText((Join-Path $target 'ci.exe'), 'old-ci-exe', $utf8)
            $migDir = Join-Path $target 'site-migration'
            [void][IO.Directory]::CreateDirectory($migDir)
            [IO.File]::WriteAllText((Join-Path $migDir 'engine-manifest.json'), '{"schemaVersion":1,"files":{"orchestrate.py":"abc"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $migDir 'orchestrate.py'), '# legacy', $utf8)

            # Сначала проверяем, что при снятых датах запрета update.ps1 не теряет ci.exe и не затирает config.psd1/секреты.
            $banDir = Join-Path $target 'migration-runs\20261212-030000-open'
            [void][IO.Directory]::CreateDirectory($banDir)
            $banFile = Join-Path $banDir 'date-ban-state.json'
            [IO.File]::WriteAllText($banFile, '{"disabled_by_gate":true,"rows_before":3,"restored":false}', $utf8)
            $invokeUpdate = {
                param([string]$UpdatePath, [string]$FakeHttpDir)
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = 'powershell.exe'
                $psi.Arguments = ('-NoProfile -ExecutionPolicy Bypass -Command "[Console]::OutputEncoding = [Text.Encoding]::UTF8; & ''{0}'' -Latest; exit $LASTEXITCODE"' -f $UpdatePath.Replace("'", "''"))
                $psi.UseShellExecute = $false
                $psi.CreateNoWindow = $true
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true
                $psi.StandardOutputEncoding = $utf8
                $psi.StandardErrorEncoding = $utf8
                $psi.EnvironmentVariables['CI_FAKE_HTTP'] = $FakeHttpDir
                $psi.EnvironmentVariables['CI_SKIP_META_IB'] = '1'
                $proc = [System.Diagnostics.Process]::Start($psi)
                $errTask = $proc.StandardError.ReadToEndAsync()
                $outText = $proc.StandardOutput.ReadToEnd()
                $proc.WaitForExit(30000) | Out-Null
                $errText = if ($errTask.Wait(5000)) { $errTask.Result } else { '' }
                return [pscustomobject]@{ ExitCode = $proc.ExitCode; Text = ($outText + "`n" + $errText) }
            }
            $updateScriptPath = Join-Path $target 'update.ps1'
            $abortRes = & $invokeUpdate $updateScriptPath $httpDir
            Check ($abortRes.ExitCode -ne 0 -and $abortRes.Text -match 'даты запрета') ("ожидали отказ update.ps1 при открытых датах запрета (код {0}): {1}" -f $abortRes.ExitCode, $abortRes.Text)
            Check ([IO.File]::ReadAllText((Join-Path $target 'ci.exe')) -ceq 'old-ci-exe') 'при отказе установщика update.ps1 не восстановил ci.exe'

            # После закрытия дат запрета обновление проходит с кодом 10 и сохраняет настройки и секреты.
            [IO.File]::WriteAllText($banFile, '{"disabled_by_gate":false,"rows_before":3,"restored":true}', $utf8)
            $okRes = & $invokeUpdate $updateScriptPath $httpDir
            Check ($okRes.ExitCode -eq 10) ("update.ps1 -Latest завершился с кодом {0}: {1}" -f $okRes.ExitCode, $okRes.Text)
            Check ([IO.File]::ReadAllText((Join-Path $target 'config.psd1')) -ceq $cfgText) 'update.ps1 изменил config.psd1'
            Check ([IO.File]::ReadAllText((Join-Path $target 'secrets\github.txt')) -ceq $dpapiToken) 'update.ps1 потерял secrets\github.txt'
            Check ([IO.File]::ReadAllText((Join-Path $target 'secrets\admin.txt')) -ceq 'admin-secret-marker') 'update.ps1 потерял secrets\admin.txt'
            Check (-not (Test-Path -LiteralPath $migDir)) 'update.ps1 не очистил site-migration'
            Check ([IO.File]::ReadAllText((Join-Path $target 'run.ps1')) -match 'Версия 20261212\.120000\.') 'run.ps1 не обновился'
        }
    }
    @{
        Name = 'install-cleanup-fresh-install-and-config-site'
        Text = 'Чистая установка без site-migration проходит штатно и не создаёт следов переноса.'
        Run = {
            param($Name)
            $repoRoot = Split-Path -Parent $ciRoot
            $kitRoot = Join-Path $workRoot ($Name + '_kit')
            $kitCi = Join-Path $kitRoot 'ci'
            $target = Join-Path $workRoot ($Name + '_target')
            [void][IO.Directory]::CreateDirectory($kitCi)

            Copy-Item -LiteralPath (Join-Path $repoRoot 'install.ps1') -Destination (Join-Path $kitRoot 'install.ps1') -Force
            foreach ($f in @('run.ps1', 'ui.ps1', 'common.ps1', 'check.ps1', 'config.example.psd1')) {
                Copy-Item -LiteralPath (Join-Path $ciRoot $f) -Destination (Join-Path $kitCi $f) -Force
            }
            [IO.File]::WriteAllText((Join-Path $kitCi 'config.site.psd1'), "@{`r`n    ActionsTimeoutSec = 5400`r`n}`r`n", $utf8Bom)

            $env:CI_SKIP_META_IB = '1'
            try {
                & (Join-Path $kitRoot 'install.ps1') -Target $target -Unattended -SkipUserPath | Out-Null
            } finally {
                Remove-Item Env:\CI_SKIP_META_IB -ErrorAction SilentlyContinue
            }

            Check (Test-Path -LiteralPath (Join-Path $target 'config.psd1')) 'config.psd1 не создан при чистой установке'
            Check (Test-Path -LiteralPath (Join-Path $target 'config.site.psd1')) 'config.site.psd1 не скопирован'
            Check (-not (Test-Path -LiteralPath (Join-Path $target 'site-migration'))) 'при чистой установке появилась папка site-migration'
        }
    }
)
