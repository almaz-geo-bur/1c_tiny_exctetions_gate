#requires -Version 5.1
<#
Установка гейта расширений 1С на машину, где он будет работать (рядом с кластером и тестовой базой).

Запуск: install.cmd из распакованного архива ci-gate_<версия>.zip (рядом с install.cmd лежит папка ci).
Что делает:
  1. копирует гейт в папку установки (по умолчанию C:\ci). Свои данные не трогает: config.psd1, runs, baseline, nightly,
     stats, inbox, secrets, deploy и собранные обработки в tools остаются как были;
  2. если config.psd1 ещё нет - спрашивает главное (платформа, тестовая база, рабочая база, расширения,
     под кем запускать конфигуратор) и пишет config.psd1 из образца config.example.psd1;
  3. по желанию собирает обработки «Выполнить после обновления» и «Канарейка» в tools конфигуратором тестовой базы;
  4. добавляет папку установки в PATH пользователя (без прав администратора) и проверяет скрипты (check.ps1).
Ключи: -Target <папка>, -Unattended (без вопросов: копирование, PATH и проверка; настройки - образцом).
#>
param(
    [string]$Target = '',
    [switch]$Unattended,
    [switch]$SkipUserPath,
    [Parameter(DontShow)]$OperationContext = $null
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'ci'
if (-not (Test-Path -LiteralPath (Join-Path $source 'run.ps1'))) {
    throw "Рядом с install.ps1 нет папки ci с гейтом. Запускай из распакованного архива ci-gate_<версия>.zip."
}
$installOperation = $OperationContext
$utf8Bom = New-Object System.Text.UTF8Encoding($true)

function Read-Answer {
    # Вопрос с ответом по умолчанию (Enter - согласиться).
    param([string]$Question, [string]$Default = '')
    if ($Unattended) { return $Default }
    $hint = ''
    if ($Default) { $hint = " [$Default]" }
    $answer = Read-Host ("{0}{1}" -f $Question, $hint)
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
    return $answer.Trim()
}

function Read-YesNo {
    param([string]$Question, [bool]$Default = $true)
    if ($Unattended) { return $Default }
    $hint = 'Д/н'
    if (-not $Default) { $hint = 'д/Н' }
    $answerCode = 'interrupted'
    $selected = @()
    $waitId = [guid]::NewGuid().ToString('N')
    if ($installOperation) { Write-OperationEvent $installOperation 'step' @{status='waitingForOperator';waitId=$waitId;question=$Question;questionKind='confirm';options=@('Да','Нет')} }
    try {
    while ($true) {
        $answer = Read-Host ("{0} ({1})" -f $Question, $hint)
        if ([string]::IsNullOrWhiteSpace($answer)) { $yes = $Default }
        elseif ($answer -match '^(д|y|да|yes)$') { $yes = $true }
        elseif ($answer -match '^(н|n|нет|no)$') { $yes = $false }
        else { continue }
        $answerCode = 'answered'
        $selected = @(if ($yes) { 0 } else { 1 })
        return $yes
    }
    } finally {
        if ($installOperation) { Write-OperationEvent $installOperation 'step' @{status='resumed';waitId=$waitId;answer=$answerCode;selected=$selected} }
    }
}

function ConvertTo-Literal {
    # Значение для config.psd1: строка в одинарных кавычках.
    param([string]$Value)
    return "'" + $Value.Replace("'", "''") + "'"
}

function Set-ConfigValue {
    # Меняет значение настройки в тексте config.psd1, комментарии не трогает. Шаблон - в одинарных кавычках:
    # в двойных PowerShell принял бы $(...) за вставку выражения.
    param([string]$Text, [string]$Key, [string]$Literal)
    $valuePattern = '(?:''(?:[^'']|'''')*''|\$(?:true|false)|-?\d+|@\([^()\r\n]*\))'
    $pattern = '(?m)^(?<lead>[ \t]*' + [regex]::Escape($Key) + '[ \t]*=[ \t]*)' + $valuePattern
    $found = [regex]::Matches($Text, $pattern)
    if ($found.Count -ne 1) { throw "В config.example.psd1 ключ $Key должен встречаться один раз. Найдено записей: $($found.Count). Восстановите образец из комплекта этой версии и повторите установку." }
    $match = $found[0]
    return $Text.Substring(0, $match.Index) + $match.Groups['lead'].Value + $Literal + $Text.Substring($match.Index + $match.Length)
}

function Find-Platform {
    # Каталог bin самой новой платформы 1С на этой машине.
    $roots = @(${env:ProgramFiles}, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | ForEach-Object { Join-Path $_ '1cv8' }
    $found = @()
    foreach ($rootDir in $roots) {
        if (-not (Test-Path -LiteralPath $rootDir)) { continue }
        foreach ($dir in @(Get-ChildItem -LiteralPath $rootDir -Directory | Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' })) {
            $bin = Join-Path $dir.FullName 'bin'
            if (Test-Path -LiteralPath (Join-Path $bin '1cv8.exe')) { $found += [pscustomobject]@{ Version = [version]$dir.Name; Bin = $bin } }
        }
    }
    if ($found.Count -eq 0) { return '' }
    return @($found | Sort-Object Version -Descending)[0].Bin
}

function Test-GatePythonFiles {
    param([string]$SourceDir, [string]$InstalledDir)
    foreach ($file in Get-ChildItem -LiteralPath $SourceDir -Recurse -File) {
        $relative = $file.FullName.Substring($SourceDir.Length + 1)
        $copy = Join-Path $InstalledDir $relative
        if (-not (Test-Path -LiteralPath $copy -PathType Leaf)) { return $false }
        if ((Get-FileHash -LiteralPath $copy).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) { return $false }
    }
    return $true
}

function Install-GatePythonRuntime {
    # Каталог версии становится виден целиком. Маркер переключается последним, прежний Python может продолжать работу.
    param([string]$Package, [string]$Destination)
    $marker = 'python-version.txt'
    $version = [IO.File]::ReadAllText((Join-Path $Package $marker)).Trim()
    if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "В файле $Package\$marker версия Python должна иметь вид X.Y.Z. Распакуйте полный ZIP релиза заново." }
    $folder = 'python-' + $version
    $src = Join-Path $Package $folder
    if (-not (Test-Path -LiteralPath (Join-Path $src 'python.exe') -PathType Leaf)) { throw "В комплекте отсутствует $src\python.exe. Распакуйте полный ZIP релиза и повторите установку." }
    $null = New-Item -ItemType Directory -Path $Destination -Force
    $lock = [IO.File]::Open((Join-Path $Destination '.python-install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $stage = Join-Path $Destination ('.python-' + [guid]::NewGuid())
    $pending = $stage + '.txt'
    $backup = $stage + '.bak'
    try {
        $final = Join-Path $Destination $folder
        if (Test-Path -LiteralPath $final) {
            if (-not (Test-GatePythonFiles $src $final)) {
                throw ("Файлы уже установленного Python {0} отличаются от комплекта. Прежняя папка сохранена. Для восстановления установите комплект в другую доступную папку." -f $version)
            }
        } else {
            Copy-Item -LiteralPath $src -Destination $stage -Recurse -ErrorAction Stop
            if (-not (Test-GatePythonFiles $src $stage)) { throw "Копия Python в $stage не совпала с комплектом. Проверьте свободное место и права записи в $Destination, затем повторите установку." }
            $exe = Join-Path $stage 'python.exe'
            $actual = & $exe -I -X utf8 -c 'import argparse, json, ssl, sys, urllib.request; print(sys.version.split()[0])'
            if ($LASTEXITCODE -ne 0) { throw ("Проверка комплектного Python {0} завершилась с кодом {1}. Проверьте ошибки запуска выше и доступность python.exe в {2}." -f $version, $LASTEXITCODE, $Destination) }
            if ([string]$actual -cne $version) { throw ("Комплектный Python сообщил версию «{0}», ожидалась {1}. Распакуйте полный ZIP этого релиза и повторите установку." -f $actual, $version) }
            [IO.Directory]::Move($stage, $final)
        }
        $active = Join-Path $Destination $marker
        if ((Test-Path -LiteralPath $active) -and [IO.File]::ReadAllText($active).Trim() -ceq $version) { return }
        [IO.File]::WriteAllText($pending, $version)
        if (Test-Path -LiteralPath $active) { [IO.File]::Replace($pending, $active, $backup) }
        else { [IO.File]::Move($pending, $active) }
    } finally {
        $lock.Dispose()
        foreach ($item in @($stage, $pending, $backup)) {
            if (Test-Path -LiteralPath $item) { Remove-Item -LiteralPath $item -Recurse -Force }
        }
    }
}

function Get-LegacySiteMigrationManifest {
    # Точный список файлов старой поставки site-migration (без пользовательских файлов, секретов и migration-runs).
    return @(
        'README.md',
        'cli.ps1',
        'confirmation-fingerprints.json',
        'confirmation.py',
        'credentials.ps1',
        'engine-manifest.json',
        'menu.ps1',
        'migration_1c.py',
        'native.py',
        'operation.ps1',
        'orchestrate.py',
        'plan.json',
        'profile.ps1',
        'settings.ps1',
        'source_channel.py',
        'stages.json',
        'target-check.json',
        'win-private.py',
        'harness\catalog-final-query.json',
        'harness\catalog-hook.bsl',
        'harness\catalog-ut-query.json',
        'harness\catalog.py',
        'harness\compare-cash.py',
        'harness\compare-stock.py',
        'harness\compile.py',
        'harness\documents.py',
        'harness\launch-copy.py',
        'harness\ledger.py',
        'harness\manual.py',
        'harness\manual\common.bsl',
        'harness\manual\matrix-current.bsl',
        'harness\manual\open-period.bsl',
        'harness\manual\restore-period.bsl',
        'harness\manual\step52.bsl',
        'harness\migration_compile.py',
        'harness\payload.py',
        'harness\posting-ui-inventory.json',
        'harness\posting_selection.py',
        'harness\queries\bp-cash.json',
        'harness\queries\erp-access.json',
        'harness\queries\erp-cash.json',
        'harness\queries\erp-delivery-review.json',
        'harness\queries\erp-intercompany.json',
        'harness\queries\erp-receipt-orders.json',
        'harness\queries\erp-settlements.json',
        'harness\queries\erp-stock-compare.json',
        'harness\queries\erp-stock.json',
        'harness\queries\ut-delivery-review.json',
        'harness\queries\ut-stock-compare.json',
        'harness\run-posting-form.py',
        'harness\run_assets.py',
        'harness\run_selection.py',
        'harness\template\ПроверкаАвтораКП.xml',
        'harness\template\ПроверкаАвтораКП\Forms\Форма.xml',
        'harness\template\ПроверкаАвтораКП\Forms\Форма\Ext\Form.xml',
        'harness\template\ПроверкаАвтораКП\Forms\Форма\Ext\Form\Module.bsl',
        'harness\user-case.py',
        'harness\value_table.py'
    )
}

function Get-InstallJsonField {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    return $prop.Value
}

function Test-PathInsideInstallRoot {
    param([string]$CandidatePath, [string]$RootPath)
    if ([string]::IsNullOrWhiteSpace($CandidatePath) -or [string]::IsNullOrWhiteSpace($RootPath)) { return $false }
    if (-not [IO.Path]::IsPathRooted($CandidatePath) -or -not [IO.Path]::IsPathRooted($RootPath)) { return $false }
    $rootFull = [IO.Path]::GetFullPath($RootPath).TrimEnd('\')
    $candFull = [IO.Path]::GetFullPath($CandidatePath).TrimEnd('\')
    $rootPrefix = $rootFull + '\'
    if (-not $candFull.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    $rel = $candFull.Substring($rootPrefix.Length)
    $cursor = $rootFull
    foreach ($part in ($rel -split '\\')) {
        if ([string]::IsNullOrEmpty($part)) { continue }
        $cursor = Join-Path $cursor $part
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
            if ($null -ne $item -and (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                return $false
            }
        }
    }
    return $true
}

function Test-InstallLockFileBusy {
    param([string]$LockPath)
    if (-not (Test-Path -LiteralPath $LockPath -PathType Leaf)) { return $false }
    $fs = $null
    try {
        $fs = [IO.File]::Open($LockPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
        $fs.Lock(0, 1)
        $fs.Unlock(0, 1)
        return $false
    } catch [IO.IOException] {
        return $true
    } finally {
        if ($null -ne $fs) { $fs.Dispose() }
    }
}

function Assert-NoActiveSiteMigration {
    param([string]$InstallRoot)
    $stateDir = Join-Path $InstallRoot 'state'
    if (Test-Path -LiteralPath $stateDir -PathType Container) {
        foreach ($lockFile in @(Get-ChildItem -LiteralPath $stateDir -Filter 'migration-*.lock' -File -ErrorAction SilentlyContinue)) {
            if (Test-InstallLockFileBusy -LockPath $lockFile.FullName) {
                throw ("Обновление остановлено: обнаружен активный прогон переноса (блокировка {0}). Дождитесь завершения переноса и повторите установку." -f $lockFile.Name)
            }
        }
    }
    $runsDir = Join-Path $InstallRoot 'migration-runs'
    if (Test-Path -LiteralPath $runsDir -PathType Container) {
        foreach ($lockName in @('compile-global.lock', 'migration-designer.lock')) {
            foreach ($lockFile in @(Get-ChildItem -LiteralPath $runsDir -Filter $lockName -Recurse -File -ErrorAction SilentlyContinue)) {
                if (Test-InstallLockFileBusy -LockPath $lockFile.FullName) {
                    throw ("Обновление остановлено: обнаружен активный процесс подготовки переноса ({0}). Дождитесь завершения и повторите установку." -f $lockFile.Name)
                }
            }
        }
    }
    $siteMigrationFull = [IO.Path]::GetFullPath((Join-Path $InstallRoot 'site-migration'))
    $siteMigrationRegex = [regex]::Escape($siteMigrationFull) + '(?:[\\/]|$)'
    $entryRegex = '(?i)(?:^|[\\/\s"''''])site-migration[\\/](?:orchestrate\.py|cli\.ps1|menu\.ps1)(?:$|[\\/\s"''''])'
    $procs = @()
    try {
        if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
            $procs = @(Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue)
        } elseif (Get-Command Get-WmiObject -ErrorAction SilentlyContinue) {
            $procs = @(Get-WmiObject -Class Win32_Process -ErrorAction SilentlyContinue)
        }
    } catch { $procs = @() }
    foreach ($proc in $procs) {
        $procId = [int](Get-InstallJsonField $proc 'ProcessId' 0)
        if ($procId -eq 0 -or $procId -eq $PID) { continue }
        $cmdLine = [string](Get-InstallJsonField $proc 'CommandLine' '')
        if ([string]::IsNullOrWhiteSpace($cmdLine)) { continue }
        if ($cmdLine -imatch $siteMigrationRegex -or $cmdLine -match $entryRegex) {
            throw ("Обновление остановлено: обнаружен запущенный процесс переноса (PID {0}). Дождитесь завершения переноса и повторите установку." -f $procId)
        }
    }
}

function Assert-NoIncompleteMigrationDateBans {
    param([string]$InstallRoot)
    $runsDir = Join-Path $InstallRoot 'migration-runs'
    if (Test-Path -LiteralPath $runsDir -PathType Container) {
        foreach ($runDir in @(Get-ChildItem -LiteralPath $runsDir -Directory -ErrorAction SilentlyContinue)) {
            $banPath = Join-Path $runDir.FullName 'date-ban-state.json'
            if (-not (Test-Path -LiteralPath $banPath -PathType Leaf)) { continue }
            $banState = $null
            try {
                $raw = [IO.File]::ReadAllText($banPath, [Text.UTF8Encoding]::new($false)).TrimStart([char]0xFEFF)
                $banState = $raw | ConvertFrom-Json
            } catch {
                throw ("Обновление остановлено: не удалось прочитать состояние дат запрета {0}. Проверьте завершение прогона {1} и восстановите даты запрета в ERP перед обновлением." -f $banPath, $runDir.Name)
            }
            $disabled = [bool](Get-InstallJsonField $banState 'disabled_by_gate' $false)
            $restored = [bool](Get-InstallJsonField $banState 'restored' $false)
            if ($disabled -and -not $restored) {
                throw ("Обновление остановлено: незавершённый перенос в прогоне {0} оставил снятыми даты запрета изменения (date-ban-state.json: disabled_by_gate=true, restored=false). Сначала восстановите даты запрета в ERP и повторите установку." -f $runDir.Name)
            }
        }
    }
    $stateDir = Join-Path $InstallRoot 'state'
    if (Test-Path -LiteralPath $stateDir -PathType Container) {
        foreach ($lastFile in @(Get-ChildItem -LiteralPath $stateDir -Filter 'last-run-*.json' -File -ErrorAction SilentlyContinue)) {
            $lastObj = $null
            try {
                $raw = [IO.File]::ReadAllText($lastFile.FullName, [Text.UTF8Encoding]::new($false)).TrimStart([char]0xFEFF)
                $lastObj = $raw | ConvertFrom-Json
            } catch { continue }
            if ([bool](Get-InstallJsonField $lastObj 'date_ban_disabled' $false)) {
                $runPath = [string](Get-InstallJsonField $lastObj 'run_dir' '')
                $alreadyRestored = $false
                if ($runPath -and (Test-Path -LiteralPath (Join-Path $runPath 'date-ban-state.json') -PathType Leaf)) {
                    try {
                        $runBanRaw = [IO.File]::ReadAllText((Join-Path $runPath 'date-ban-state.json'), [Text.UTF8Encoding]::new($false)).TrimStart([char]0xFEFF) | ConvertFrom-Json
                        $alreadyRestored = [bool](Get-InstallJsonField $runBanRaw 'restored' $false) -and -not [bool](Get-InstallJsonField $runBanRaw 'disabled_by_gate' $false)
                    } catch { $alreadyRestored = $false }
                }
                if (-not $alreadyRestored) {
                    throw ("Обновление остановлено: в состоянии {0} зафиксированы снятые даты запрета изменения (date_ban_disabled=true). Сначала восстановите даты запрета в ERP и повторите установку." -f $lastFile.Name)
                }
            }
        }
    }
}

function Test-LegacySiteMigrationOwnership {
    param([string]$InstallRoot, [string]$SiteMigrationDir)
    if (-not (Test-PathInsideInstallRoot -CandidatePath $SiteMigrationDir -RootPath $InstallRoot)) { return $false }
    $hasGateMarker = (Test-Path -LiteralPath (Join-Path $InstallRoot 'run.ps1') -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $InstallRoot 'config.psd1') -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $InstallRoot 'updates\installed.txt') -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $SiteMigrationDir 'engine-manifest.json') -PathType Leaf)
    if (-not $hasGateMarker) { return $false }

    $manifestPath = Join-Path $SiteMigrationDir 'engine-manifest.json'
    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        try {
            $manifest = [IO.File]::ReadAllText($manifestPath, [Text.UTF8Encoding]::new($false)).TrimStart([char]0xFEFF) | ConvertFrom-Json
            $ver = Get-InstallJsonField $manifest 'schemaVersion' $null
            $files = Get-InstallJsonField $manifest 'files' $null
            if ($ver -eq 1 -and $null -ne $files -and (
                ($null -ne (Get-InstallJsonField $files 'orchestrate.py' $null)) -or
                ($null -ne (Get-InstallJsonField $files 'migration_1c.py' $null)) -or
                ($null -ne (Get-InstallJsonField $files 'plan.json' $null))
            )) {
                return $true
            }
        } catch { }
    }

    $sigHits = 0
    foreach ($sig in @('orchestrate.py', 'migration_1c.py', 'menu.ps1', 'cli.ps1', 'operation.ps1', 'plan.json', 'stages.json')) {
        if (Test-Path -LiteralPath (Join-Path $SiteMigrationDir $sig) -PathType Leaf) { $sigHits++ }
    }
    return ($sigHits -ge 2)
}

function Remove-LegacySiteMigration {
    param([string]$InstallRoot, $Operation = $null)
    $rootFull = [IO.Path]::GetFullPath($InstallRoot)
    Assert-NoActiveSiteMigration -InstallRoot $rootFull
    Assert-NoIncompleteMigrationDateBans -InstallRoot $rootFull

    $siteMigrationDir = Join-Path $rootFull 'site-migration'
    if (-not (Test-Path -LiteralPath $siteMigrationDir)) { return }
    if (-not (Test-Path -LiteralPath $siteMigrationDir -PathType Container)) {
        Write-Warning ("Путь {0} не является каталогом; пропуск очистки старой поставки переноса." -f $siteMigrationDir)
        return
    }
    if (-not (Test-PathInsideInstallRoot -CandidatePath $siteMigrationDir -RootPath $rootFull)) {
        Write-Warning ("Каталог {0} находится вне корня установки {1} или содержит символьную ссылку; очистка пропущена." -f $siteMigrationDir, $rootFull)
        return
    }
    if (-not (Test-LegacySiteMigrationOwnership -InstallRoot $rootFull -SiteMigrationDir $siteMigrationDir)) {
        Write-Warning ("Каталог {0} не подтверждён как старая поставка site-migration; файлы оставлены без изменений." -f $siteMigrationDir)
        return
    }

    if ($Operation) { Write-OperationEvent $Operation 'step' @{stage='cleanup';title='Очистка устаревших файлов site-migration'} }
    $removed = 0
    $manifest = Get-LegacySiteMigrationManifest
    foreach ($rel in $manifest) {
        $candidate = Join-Path $siteMigrationDir $rel
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        if (-not (Test-PathInsideInstallRoot -CandidatePath $candidate -RootPath $siteMigrationDir)) { continue }
        Remove-Item -LiteralPath $candidate -Force
        $removed++
    }
    foreach ($cacheRel in @('__pycache__', 'harness\__pycache__')) {
        $cacheDir = Join-Path $siteMigrationDir $cacheRel
        if (-not (Test-Path -LiteralPath $cacheDir -PathType Container)) { continue }
        if (-not (Test-PathInsideInstallRoot -CandidatePath $cacheDir -RootPath $siteMigrationDir)) { continue }
        foreach ($pyc in @(Get-ChildItem -LiteralPath $cacheDir -Filter '*.pyc' -File -ErrorAction SilentlyContinue)) {
            if (Test-PathInsideInstallRoot -CandidatePath $pyc.FullName -RootPath $cacheDir) {
                Remove-Item -LiteralPath $pyc.FullName -Force
                $removed++
            }
        }
    }
    $dirs = @(Get-ChildItem -LiteralPath $siteMigrationDir -Recurse -Directory -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending)
    foreach ($dir in $dirs) {
        if (-not (Test-PathInsideInstallRoot -CandidatePath $dir.FullName -RootPath $siteMigrationDir)) { continue }
        $left = @(Get-ChildItem -LiteralPath $dir.FullName -Force -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) { Remove-Item -LiteralPath $dir.FullName -Force }
    }
    $rootLeft = @(Get-ChildItem -LiteralPath $siteMigrationDir -Force -ErrorAction SilentlyContinue)
    if ($rootLeft.Count -eq 0) {
        Remove-Item -LiteralPath $siteMigrationDir -Force
    } else {
        Write-Host ("В {0} сохранены пользовательские файлы ({1}), удалены только файлы старой поставки ({2})." -f $siteMigrationDir, $rootLeft.Count, $removed) -ForegroundColor DarkGray
    }
    if ($removed -gt 0) {
        Write-Host ("Удалено устаревших файлов site-migration: {0}" -f $removed) -ForegroundColor DarkGray
    }
}

Write-Host 'Установка гейта расширений 1С' -ForegroundColor Cyan
Write-Host ''

# 1. Папка установки и копирование.
if (-not $Target) { $Target = Read-Answer 'Папка установки' 'C:\ci' }
$Target = [System.IO.Path]::GetFullPath($Target)
# Профиль установленного гейта задаёт ветку и каталог. Код отправщика всегда берём из комплекта.
$installConfig = Join-Path $Target 'config.psd1'
if (-not $OperationContext -and [IO.File]::Exists($installConfig)) {
    try {
        . (Join-Path $source 'operation-report.ps1')
        . (Join-Path $source 'operations.ps1')
        $script:GateReportSettingsRoot = $Target
        $installSettings = Read-PublishConfig $installConfig
        $installOperation = Start-GateOperation $installSettings $installConfig 'install-gate' -LocalOnly
        if ($installOperation) { Start-OperationSender $installSettings $installConfig -InstalledRoot $Target }
    } catch { Write-Warning 'Не удалось открыть журнал установки. Проверьте профиль и права на каталог операций.' }
}
$installStatus = 'failed'
try {
Remove-LegacySiteMigration -InstallRoot $Target -Operation $installOperation
if ($installOperation) { Write-OperationEvent $installOperation 'step' @{stage='runtime';title='Проверка и установка среды выполнения'} }
New-Item -ItemType Directory -Path $Target -Force | Out-Null
$runtimeSource = Join-Path $source 'runtime'
if (Test-Path -LiteralPath $runtimeSource) { Install-GatePythonRuntime $runtimeSource (Join-Path $Target 'runtime') }
# Своё: не затирается никогда. Остальное в папке установки - файлы гейта, их заменяет новая версия.
$keep = @('runtime', '1c-ibcmd', 'config.psd1', 'config.psd1.bak', 'runs', 'baseline', 'stats', 'inbox', 'secrets', 'deploy', 'kit', 'nightly', 'state', 'out', 'tests-runs', 'migration-runs')
# Файлы тестовых расширений (tests\<имя>) из поставки заменяют прежние целиком: удалённый в поставке модуль не должен
# остаться. Прежняя папка (могла быть забрана из temp и ещё не отправлена) - в tests\.old\<имя>_<время>.
if ($installOperation) { Write-OperationEvent $installOperation 'step' @{stage='copy';title='Копирование файлов комплекта'} }
$kitTests = Join-Path $source 'tests'
if (Test-Path -LiteralPath $kitTests) {
    foreach ($testDir in @(Get-ChildItem -LiteralPath $kitTests -Directory)) {
        $current = Join-Path (Join-Path $Target 'tests') $testDir.Name
        if (-not (Test-Path -LiteralPath $current)) { continue }
        $oldRoot = Join-Path (Join-Path $Target 'tests') '.old'
        New-Item -ItemType Directory -Path $oldRoot -Force | Out-Null
        $saved = Join-Path $oldRoot ('{0}_{1}' -f $testDir.Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
        Move-Item -LiteralPath $current -Destination $saved -Force
        Write-Host ("Прежние файлы тестов {0} - в {1}" -f $testDir.Name, $saved) -ForegroundColor DarkGray
    }
}
$copied = 0
foreach ($item in @(Get-ChildItem -LiteralPath $source -Recurse -File)) {
    $relative = $item.FullName.Substring($source.Length + 1)
    $top = $relative.Split('\')[0]
    # При распаковке поверх старого комплекта рядом может остаться каталог внешних игр.
    if ($keep -contains $top -or $relative -eq 'arcade.json') { continue }
    $destination = Join-Path $Target $relative
    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
    Copy-Item -LiteralPath $item.FullName -Destination $destination -Force
    $copied++
}
foreach ($dir in @('tools', 'inbox', 'secrets')) { New-Item -ItemType Directory -Path (Join-Path $Target $dir) -Force | Out-Null }
Write-Host ("Скопировано файлов: {0} -> {1}" -f $copied, $Target) -ForegroundColor Green
# Исходники обработок гейта (выгрузка в файлы) - в tools\src: из них run.ps1 сам собирает tools\*.epf в начале
# прогона, если обработки собраны не из этой поставки (обновление из GitHub ставит комплект без вопросов).
$epfKit = Join-Path $PSScriptRoot 'epf'
if (Test-Path -LiteralPath $epfKit) {
    $toolsSrc = Join-Path (Join-Path $Target 'tools') 'src'
    if (Test-Path -LiteralPath $toolsSrc) { Remove-Item -LiteralPath $toolsSrc -Recurse -Force }
    New-Item -ItemType Directory -Path $toolsSrc -Force | Out-Null
    Copy-Item -Path (Join-Path $epfKit '*') -Destination $toolsSrc -Recurse -Force
    Write-Host ("Исходники обработок гейта - в {0}: tools\*.epf гейт пересоберёт сам в начале следующего прогона" -f $toolsSrc) -ForegroundColor Green
}

# Настройки площадки (config.site.psd1, есть в заводской сборке): гейт берёт из них ключи, которых нет в config.psd1.
$sitePath = Join-Path $Target 'config.site.psd1'
if (Test-Path -LiteralPath (Join-Path $source 'config.site.psd1')) {
    $site = Import-PowerShellDataFile -LiteralPath $sitePath
    Write-Host ("Настройки площадки (config.site.psd1): {0}" -f (@($site.Keys | Sort-Object) -join ', ')) -ForegroundColor Green
    if (Test-Path -LiteralPath (Join-Path $Target 'config.psd1')) {
        $own = Import-PowerShellDataFile -LiteralPath (Join-Path $Target 'config.psd1')
        $shadowed = @($site.Keys | Where-Object { $own.ContainsKey($_) } | Sort-Object)
        if ($shadowed.Count -gt 0) {
            Write-Host ("  В config.psd1 уже есть {0} - действует значение оттуда. Чтобы брать из поставки, удали ключ из config.psd1." -f ($shadowed -join ', ')) -ForegroundColor Yellow
        }
    }
}

# 2. Настройки: только при первой установке.
$configPath = Join-Path $Target 'config.psd1'
$configFresh = $false
if (Test-Path -LiteralPath $configPath) {
    Write-Host 'config.psd1 уже есть - оставлен как был. Поменять настройки: settings.cmd (или ci -> Настройки).'
}
else {
    $configFresh = $true
    $text = [System.IO.File]::ReadAllText((Join-Path $Target 'config.example.psd1'), [System.Text.Encoding]::UTF8)
    Write-Host ''
    Write-Host 'Первичные настройки. Enter - значение в скобках. Всё можно поменять потом в settings.cmd.' -ForegroundColor Cyan

    $bin = Read-Answer 'Каталог bin платформы 1С' (Find-Platform)
    if ($bin -and -not (Test-Path -LiteralPath (Join-Path $bin '1cv8.exe'))) { Write-Host ("  В {0} нет 1cv8.exe - проверь путь потом в настройках." -f $bin) -ForegroundColor Yellow }
    $text = Set-ConfigValue $text 'V8Bin' (ConvertTo-Literal $bin)

    $fileBase = Read-YesNo 'Тестовая база файловая?' $false
    if ($fileBase) {
        $path = Read-Answer 'Каталог файловой тестовой базы' ''
        $text = Set-ConfigValue $text 'File' (ConvertTo-Literal $path)
        $testName = Split-Path -Leaf $path
    }
    else {
        $server = Read-Answer 'Сервер кластера 1С' 'srv-1c'
        $testName = Read-Answer 'Тестовая база в кластере (в имени должно быть temp, test, copy или stand)' 'erp_temp'
        $text = Set-ConfigValue $text 'Server' (ConvertTo-Literal $server)
        $text = Set-ConfigValue $text 'Base' (ConvertTo-Literal $testName)
    }
    if ($testName -notmatch '(?i)temp|test|copy|stand|тест|копи') {
        Write-Host ("  Имя «{0}» не похоже на тестовую базу: гейт с ней работать откажется." -f $testName) -ForegroundColor Yellow
    }

    $prod = Read-Answer 'Рабочая база (её обновляет deploy.cmd, гейт к ней не подходит; пусто - не задавать)' ''
    $text = Set-ConfigValue $text 'ProdBase' (ConvertTo-Literal $prod)
    $forbidden = @()
    if ($prod) { $forbidden = @($prod) }
    $text = Set-ConfigValue $text 'ForbiddenBases' ('@(' + (@($forbidden | ForEach-Object { ConvertTo-Literal $_ }) -join ', ') + ')')

    $extensionsText = Read-Answer 'Расширения, которые приходят комплектами, через запятую, нижний слой первым' ''
    $extensions = @($extensionsText -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $text = Set-ConfigValue $text 'Extensions' ('@(' + (@($extensions | ForEach-Object { ConvertTo-Literal $_ }) -join ', ') + ')')

    $admin = Read-Answer 'Пользователь 1С для конфигуратора (пусто - текущий пользователь Windows)' ''
    $text = Set-ConfigValue $text 'AdminUser' (ConvertTo-Literal $admin)
    if ($admin) {
        $secure = Read-Host ("Пароль пользователя {0} (хранится зашифрованным под твоей учёткой Windows)" -f $admin) -AsSecureString
        $passFile = 'secrets\admin.txt'
        [System.IO.File]::WriteAllText((Join-Path $Target $passFile), (ConvertFrom-SecureString -SecureString $secure), $utf8Bom)
        $text = Set-ConfigValue $text 'AdminPassFile' (ConvertTo-Literal $passFile)
    }
    [System.IO.File]::WriteAllText($configPath, $text, $utf8Bom)
    try { $null = Import-PowerShellDataFile -LiteralPath $configPath }
    catch { throw ("config.psd1 после записи не читается: {0}. Образец - config.example.psd1." -f $_.Exception.Message) }
    Write-Host ("Записал {0}" -f $configPath) -ForegroundColor Green
}

if ($installOperation) { Write-OperationEvent $installOperation 'step' @{stage='processors';title='Подготовка обработок'} }
# 3. Обработки: выгрузки в файлы лежат в epf рядом с install.cmd, собирает их конфигуратор тестовой базы.
$epfSource = Join-Path $PSScriptRoot 'epf'
$tools = Join-Path $Target 'tools'
$processors = @(
    @{ Xml = 'ВыполнитьПослеОбновления.xml'; Epf = 'ВыполнитьПослеОбновления.epf' },
    @{ Xml = 'Канарейка.xml'; Epf = 'Канарейка.epf' })
if ((Test-Path -LiteralPath $epfSource) -and -not $Unattended) {
    $build = Read-YesNo 'Собрать обработки самопроверки и канарейки в tools конфигуратором тестовой базы сейчас?' $true
    if ($build) {
        $cfg = Import-PowerShellDataFile -LiteralPath $configPath
        $v8 = Join-Path ([string]$cfg['V8Bin']) '1cv8.exe'
        if (-not (Test-Path -LiteralPath $v8)) { Write-Host "Нет $v8 - обработки не собраны. Собери позже: install.cmd ещё раз или руками в конфигураторе." -ForegroundColor Yellow }
        else {
            $connection = @()
            if ([string]$cfg['File']) { $connection += ('/F"{0}"' -f $cfg['File']) } else { $connection += ('/S"{0}\{1}"' -f $cfg['Server'], $cfg['Base']) }
            if ([string]$cfg['AdminUser']) {
                $connection += ('/N"{0}"' -f $cfg['AdminUser'])
                if ([string]$cfg['AdminPassFile']) {
                    $encrypted = (Get-Content -LiteralPath (Join-Path $Target $cfg['AdminPassFile']) -Raw).Trim()
                    $credential = New-Object System.Management.Automation.PSCredential('user', (ConvertTo-SecureString -String $encrypted))
                    $connection += ('/P"{0}"' -f $credential.GetNetworkCredential().Password)
                }
            }
            foreach ($processor in $processors) {
                $xml = Join-Path $epfSource $processor.Xml
                $epf = Join-Path $tools $processor.Epf
                $log = Join-Path $env:TEMP ('ci-install-' + $processor.Epf + '.log')
                $arguments = @('DESIGNER') + $connection + @('/DisableStartupDialogs', '/DisableStartupMessages',
                    '/LoadExternalDataProcessorOrReportFromFiles', ('"{0}"' -f $xml), ('"{0}"' -f $epf), '/Out', ('"{0}"' -f $log))
                $process = Start-Process -FilePath $v8 -ArgumentList ($arguments -join ' ') -PassThru -Wait
                if ($process.ExitCode -eq 0 -and (Test-Path -LiteralPath $epf)) { Write-Host ("Собрана {0}" -f $epf) -ForegroundColor Green }
                else { if ($installOperation) { Write-OperationEvent $installOperation 'warn' @{stage='processors'} }; Write-Host ("Не собралась {0} (код {1}), лог: {2}" -f $processor.Epf, $process.ExitCode, $log) -ForegroundColor Yellow }
            }
        }
    }
}

if ($installOperation) { Write-OperationEvent $installOperation 'step' @{stage='check';title='Проверка установленных скриптов'} }
# 4. PATH пользователя и проверка скриптов.
if (-not $SkipUserPath) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (@($userPath -split ';' | Where-Object { $_.TrimEnd('\') -ieq $Target.TrimEnd('\') }).Count -eq 0) {
        [Environment]::SetEnvironmentVariable('Path', (($userPath + ';' + $Target).TrimStart(';')), 'User')
        Write-Host ("Добавил {0} в PATH пользователя: в новом окне PowerShell работают ci, gate, deploy, report." -f $Target) -ForegroundColor Green
    }
}
& (Join-Path $Target 'check.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Проверка установленных скриптов завершилась ошибкой. Проверьте вывод check.ps1.' }

# Фоновое создание локальной файловой базы метаданных (state\meta-ib), если её ещё нет.
$metaIbScript = Join-Path $Target 'meta-ib.ps1'
if (Test-Path -LiteralPath $metaIbScript -PathType Leaf) {
    try {
        . $metaIbScript
        $null = Start-GateMetaIbBackgroundSync -RootDir $Target
    }
    catch {
        Write-Verbose ("meta-ib background start skipped: {0}" -f $_.Exception.Message)
    }
}

Write-Host ''
Write-Host 'Готово.' -ForegroundColor Green
if ($configFresh) { Write-Host '  Остальные настройки (канарейка, самопроверка, таймауты): settings.cmd или ci -> Настройки.' }
Write-Host '  Проверить гейт без 1С: test.cmd. Начать работу: ci (экран) или gate (консоль).'
Write-Host ("  Руководство: {0}" -f (Join-Path $Target 'readme.txt'))
$installStatus = 'completed'
} finally {
    if ($installOperation -and -not $OperationContext) {
        if ($installStatus -eq 'failed') { Write-OperationEvent $installOperation 'fail' @{status='failed'} }
        Write-OperationEvent $installOperation 'finish' @{status=$installStatus}
    }
}
