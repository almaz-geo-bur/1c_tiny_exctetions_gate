#requires -Version 5.1
@{
    Name = 'extension-dump-clean'
    Text = 'Invoke-ExtensionDumps очищает кеш дампа перед полной /DumpConfigToFiles без -update, удаляет осиротевшие файлы из дампа и папку пропавшего расширения'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        . (Join-Path $sb 'common.ps1')

        $runAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $sb 'run.ps1'), [ref]$null, [ref]$null)
        foreach ($fnName in @('Invoke-ExtensionDumps', 'Remove-OrphanedDumpObjects', 'Read-SelfCheckPiece', 'Read-SelfCheckSnapshots', 'Read-ExchangeSnapshotKeys', 'Write-ExchangeSetFile', 'Get-MaskedSnapshotLine', 'Compare-SelfCheckSnapshots')) {
            $astFn = $runAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName }, $false)
            if ($null -ne $astFn) { . ([scriptblock]::Create($astFn.Extent.Text)) }
        }
        $Utf8Bom = New-Object System.Text.UTF8Encoding($true)
        function Get-Setting { param($Table, [string]$Key, $Default) if ($null -ne $Table -and $Table.ContainsKey($Key)) { return $Table[$Key] }; return $Default }

        $utf8 = New-Object System.Text.UTF8Encoding($false)
        $baselineDir = Join-Path $sb 'baseline\erp_temp_test'
        $timeoutLoadSec = 60
        $kitItems = @()

        $designerCalls = New-Object System.Collections.Generic.List[object]
        $script:MockDesignerMode = 'normal'
        function Write-RunLog { param([string]$Line) }
        function Invoke-Designer {
            param([string[]]$Command, [string]$LogName, [int]$TimeoutSec, [string]$Title)
            $designerCalls.Add([pscustomobject]@{
                Command = @($Command)
                Line    = ($Command -join ' ')
                LogName = $LogName
                Title   = $Title
            })
            if ($script:MockDesignerMode -eq 'missing') {
                return [pscustomobject]@{ ExitCode = 1; TimedOut = $false; Lines = @('Расширение ПропавшееРасширение не найден') }
            }
            $dumpTarget = [string]$Command[1]
            $dumpTarget = $dumpTarget.Trim('"')
            if (-not (Test-Path -LiteralPath $dumpTarget)) {
                New-Item -ItemType Directory -Path $dumpTarget -Force | Out-Null
            }
            # Имитация /DumpConfigToFiles: записывает актуальные файлы без удаления посторонних старых файлов.
            [System.IO.File]::WriteAllText((Join-Path $dumpTarget 'Configuration.xml'), '<new/>', $utf8)
            [System.IO.File]::WriteAllText((Join-Path $dumpTarget 'ConfigDumpInfo.xml'), '<cdi/>', $utf8)
            return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Lines = @() }
        }

        # 1. Старые файлы от Git-копии (без ConfigDumpInfo.xml) должны быть удалены перед полной выгрузкой.
        $dumpRoot = Join-Path $baselineDir 'dump'
        $extDir = Join-Path $dumpRoot 'ТестовоеРасширение'
        $staleDir = Join-Path $extDir 'CommonModules\ТестМодульСервер\Ext'
        New-Item -ItemType Directory -Path $staleDir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $extDir 'Configuration.xml'), '<old/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $extDir 'CommonModules\ТестМодульСервер.xml'), '<stale/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $staleDir 'Module.bsl'), '// stale', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $extDir 'dump-hash.txt'), 'old-hash', $utf8)

        $knownExtensions = @('ТестовоеРасширение')
        $script:KnownExtensionHashes = @{ 'ТестовоеРасширение' = 'new-hash' }
        $res1 = Invoke-ExtensionDumps

        Check ($designerCalls.Count -eq 1) ('ожидался 1 вызов Invoke-Designer, получено: {0}' -f $designerCalls.Count)
        Check ($designerCalls[0].Command -notcontains '-update') 'при отсутствии ConfigDumpInfo.xml не должен передаваться -update'
        Check (-not (Test-Path -LiteralPath (Join-Path $extDir 'CommonModules\ТестМодульСервер.xml'))) 'устаревший XML должен быть удалён до полной выгрузки'
        Check (-not (Test-Path -LiteralPath (Join-Path $staleDir 'Module.bsl'))) 'устаревший модуль должен быть удалён до полной выгрузки'
        Check (Test-Path -LiteralPath (Join-Path $extDir 'Configuration.xml')) 'актуальный Configuration.xml должен существовать'
        Check (Test-Path -LiteralPath (Join-Path $extDir 'ConfigDumpInfo.xml')) 'актуальный ConfigDumpInfo.xml должен существовать'
        Check (([System.IO.File]::ReadAllText((Join-Path $extDir 'dump-hash.txt'))).Trim() -eq 'new-hash') 'хеш выгрузки должен обновиться'
        Check ($res1.Dirs.Contains('ТестовоеРасширение') -and @($res1.Problems).Count -eq 0) 'ТестовоеРасширение должно попасть в Dirs без ошибок'

        # 2. При наличии ConfigDumpInfo.xml используется -update и папка предварительно не очищается.
        $designerCalls.Clear()
        [System.IO.File]::WriteAllText((Join-Path $extDir 'KeepMarker.txt'), 'keep', $utf8)
        $script:KnownExtensionHashes = @{ 'ТестовоеРасширение' = 'hash-2' }
        $res2 = Invoke-ExtensionDumps

        Check ($designerCalls.Count -eq 1) ('при обновлении дампа ожидался 1 вызов Invoke-Designer, получено: {0}' -f $designerCalls.Count)
        Check ($designerCalls[0].Command -contains '-update') 'при наличии ConfigDumpInfo.xml должен передаваться -update'
        Check (Test-Path -LiteralPath (Join-Path $extDir 'KeepMarker.txt')) 'при инкрементальном -update папка не должна очищаться заранее'
        Check ($res2.Dirs.Contains('ТестовоеРасширение') -and @($res2.Problems).Count -eq 0) 'после -update ТестовоеРасширение должно остаться в Dirs без ошибок'

        # 3. Если расширение пропало из базы («не найден»), папка кэша должна быть удалена, ошибка не фиксируется.
        $designerCalls.Clear()
        $script:MockDesignerMode = 'missing'
        $missingDir = Join-Path $dumpRoot 'ПропавшееРасширение'
        New-Item -ItemType Directory -Path $missingDir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $missingDir 'Configuration.xml'), '<old/>', $utf8)
        $knownExtensions = @('ПропавшееРасширение')
        $script:KnownExtensionHashes = @{}
        $res3 = Invoke-ExtensionDumps

        Check (-not (Test-Path -LiteralPath $missingDir)) 'папка отсутствующего в базе расширения должна быть удалена'
        Check (-not $res3.Dirs.Contains('ПропавшееРасширение')) 'отсутствующее расширение не должно попадать в Dirs'
        Check (@($res3.Problems).Count -eq 0) 'отсутствующее расширение не должно добавляться в Problems'

        # 4. Осиротевшие файлы вне Configuration.xml (ChildObjects) удаляются при -update и при совпавшем хеше.
        $designerCalls.Clear()
        $script:MockDesignerMode = 'normal'
        $orphanExtDir = Join-Path $dumpRoot 'ЧастичноеРасширение'
        $keptModExt = Join-Path $orphanExtDir 'CommonModules\АктуальныйМодуль\Ext'
        $oldModExt = Join-Path $orphanExtDir 'CommonModules\СтарыйМодуль\Ext'
        $oldRegDir = Join-Path $orphanExtDir 'InformationRegisters\СтарыйРегистр'
        New-Item -ItemType Directory -Path $keptModExt -Force | Out-Null
        New-Item -ItemType Directory -Path $oldModExt -Force | Out-Null
        New-Item -ItemType Directory -Path $oldRegDir -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $orphanExtDir 'ScheduledJobs') -Force | Out-Null
        $cfgWithChildren = @'
<?xml version="1.0" encoding="UTF-8"?>
<MetaDataObject xmlns="http://v8.1c.ru/8.3/MDClasses" version="2.20">
	<Configuration>
		<Properties><Name>ЧастичноеРасширение</Name></Properties>
		<ChildObjects>
			<CommonModule>АктуальныйМодуль</CommonModule>
		</ChildObjects>
	</Configuration>
</MetaDataObject>
'@
        [System.IO.File]::WriteAllText((Join-Path $orphanExtDir 'ConfigDumpInfo.xml'), '<cdi/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $orphanExtDir 'CommonModules\АктуальныйМодуль.xml'), '<keep/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $keptModExt 'Module.bsl'), '// keep', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $orphanExtDir 'CommonModules\СтарыйМодуль.xml'), '<orphan/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $oldModExt 'Module.bsl'), '// orphan', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $orphanExtDir 'InformationRegisters\СтарыйРегистр.xml'), '<orphan/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $orphanExtDir 'ScheduledJobs\СтароеЗадание.xml'), '<orphan/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $orphanExtDir 'dump-hash.txt'), 'hash-orphan-1', $utf8)

        function Invoke-Designer {
            param([string[]]$Command, [string]$LogName, [int]$TimeoutSec, [string]$Title)
            $designerCalls.Add([pscustomobject]@{ Command = @($Command); Line = ($Command -join ' ') })
            $dumpTarget = ([string]$Command[1]).Trim('"')
            if (-not (Test-Path -LiteralPath $dumpTarget)) { New-Item -ItemType Directory -Path $dumpTarget -Force | Out-Null }
            [System.IO.File]::WriteAllText((Join-Path $dumpTarget 'Configuration.xml'), $cfgWithChildren, $utf8)
            [System.IO.File]::WriteAllText((Join-Path $dumpTarget 'ConfigDumpInfo.xml'), '<cdi/>', $utf8)
            return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Lines = @() }
        }
        $knownExtensions = @('ЧастичноеРасширение')
        $script:KnownExtensionHashes = @{ 'ЧастичноеРасширение' = 'hash-orphan-2' }
        $res4 = Invoke-ExtensionDumps

        Check (Test-Path -LiteralPath (Join-Path $orphanExtDir 'CommonModules\АктуальныйМодуль.xml')) 'объект из ChildObjects должен сохраниться после -update'
        Check (-not (Test-Path -LiteralPath (Join-Path $orphanExtDir 'CommonModules\СтарыйМодуль.xml'))) 'осиротевший XML общего модуля должен удаляться при -update'
        Check (-not (Test-Path -LiteralPath (Join-Path $oldModExt 'Module.bsl'))) 'осиротевший каталог модуля должен удаляться при -update'
        Check (-not (Test-Path -LiteralPath (Join-Path $orphanExtDir 'InformationRegisters\СтарыйРегистр.xml'))) 'осиротевший регистр должен удаляться при -update'
        Check (-not (Test-Path -LiteralPath (Join-Path $orphanExtDir 'ScheduledJobs\СтароеЗадание.xml'))) 'осиротевшее регламентное задание должно удаляться при -update'

        # Теперь при переиспользовании по совпавшему хешу осиротевший файл тоже должен вычищаться.
        $designerCalls.Clear()
        [System.IO.File]::WriteAllText((Join-Path $orphanExtDir 'CommonModules\СтарыйМодуль.xml'), '<orphan-cache/>', $utf8)
        $res4b = Invoke-ExtensionDumps
        Check ($designerCalls.Count -eq 0) 'при совпадении хеша конфигуратор не должен вызываться'
        Check (-not (Test-Path -LiteralPath (Join-Path $orphanExtDir 'CommonModules\СтарыйМодуль.xml'))) 'осиротевший XML должен удаляться и при переиспользовании кеша по хешу'
        Check (Test-Path -LiteralPath (Join-Path $orphanExtDir 'CommonModules\АктуальныйМодуль.xml')) 'актуальный объект при переиспользовании кеша должен сохраниться'

        # 5. Контрольный: минимальный Configuration.xml без <ChildObjects> не трогает существующие каталоги.
        $minDir = Join-Path $dumpRoot 'МинимальноеРасширение'
        New-Item -ItemType Directory -Path (Join-Path $minDir 'CommonModules') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $minDir 'Configuration.xml'), '<new/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $minDir 'CommonModules\Оставить.xml'), '<keep/>', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $minDir 'dump-hash.txt'), 'hash-min', $utf8)
        $knownExtensions = @('МинимальноеРасширение')
        $script:KnownExtensionHashes = @{ 'МинимальноеРасширение' = 'hash-min' }
        $null = Invoke-ExtensionDumps
        Check (Test-Path -LiteralPath (Join-Path $minDir 'CommonModules\Оставить.xml')) 'при Configuration.xml без ChildObjects ничего лишнего не удаляется'

        # 6. Сравнение снимков движений|...: парная перестановка строк с масками игнорируется, реальное изменение количества ловится.
        $cfg = @{
            SnapshotMasks = @(
                '(?<=ИдентификаторФинЗаписи=)[0-9a-fA-F-]{36}'
                '(?<=РегистрНакопления\.СебестоимостьТоваров \| Период=\d+; НомерСтроки=)\d+'
            )
        }
        $snapKey = 'движения|Документ.ТестДвижений|11111111-2222-3333-4444-555555555555'
        $refFile = Join-Path $sb 'ref.snapshots.txt'
        $refLines = @(
            ('@@snap ' + $snapKey)
            '|РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=8; Номенклатура=ДетальА; Количество=1; ИдентификаторФинЗаписи=aaaaaaaa-1111-2222-3333-444444444444'
            '|РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=9; Номенклатура=ДетальА; Количество=2; ИдентификаторФинЗаписи=bbbbbbbb-1111-2222-3333-444444444444'
            '@@snap-end'
        )
        [System.IO.File]::WriteAllLines($refFile, $refLines, $Utf8Bom)

        $reorderedCurrent = @{
            $snapKey = @(
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=8; Номенклатура=ДетальА; Количество=2; ИдентификаторФинЗаписи=cccccccc-1111-2222-3333-444444444444'
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=9; Номенклатура=ДетальА; Количество=1; ИдентификаторФинЗаписи=dddddddd-1111-2222-3333-444444444444'
            )
        }
        $cmpSame = Compare-SelfCheckSnapshots -Current $reorderedCurrent -ReferenceFile $refFile -DiffPath (Join-Path $sb 'diff1.txt')
        Check ($cmpSame.Changed.Count -eq 0) 'перестановка строк в движениях с совпадающими суммами и масками не должна считаться изменением снимка'

        $changedCurrent = @{
            $snapKey = @(
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=8; Номенклатура=ДетальА; Количество=5; ИдентификаторФинЗаписи=cccccccc-1111-2222-3333-444444444444'
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=9; Номенклатура=ДетальА; Количество=1; ИдентификаторФинЗаписи=dddddddd-1111-2222-3333-444444444444'
            )
        }
        $cmpDiff = Compare-SelfCheckSnapshots -Current $changedCurrent -ReferenceFile $refFile -DiffPath (Join-Path $sb 'diff2.txt')
        Check ($cmpDiff.Changed.Count -eq 1) 'реальное изменение количества в движениях должно фиксироваться как изменение снимка'

        # 7. Снимки с суффиксом |v=<hex>: та же версия ловит регресс, новая версия даёт +1/-1 ключ в keys.txt,
        # старые Base64-суффиксы сравниваются с учётом регистра (Ordinal).
        $snapKeyV1 = 'движения|Документ.ТестДвижений|11111111-2222-3333-4444-555555555555|v=0000000000000001'
        $snapKeyV2 = 'движения|Документ.ТестДвижений|11111111-2222-3333-4444-555555555555|v=0000000000000002'
        $refVerFile = Join-Path $sb 'refVer.snapshots.txt'
        $refVerLines = @(
            ('@@snap ' + $snapKeyV1)
            '|РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=8; Номенклатура=ДетальА; Количество=1; ИдентификаторФинЗаписи=aaaaaaaa-1111-2222-3333-444444444444'
            '|РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=9; Номенклатура=ДетальА; Количество=2; ИдентификаторФинЗаписи=bbbbbbbb-1111-2222-3333-444444444444'
            '@@snap-end'
        )
        [System.IO.File]::WriteAllLines($refVerFile, $refVerLines, $Utf8Bom)

        $reorderedV1 = @{
            $snapKeyV1 = @(
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=8; Номенклатура=ДетальА; Количество=2; ИдентификаторФинЗаписи=cccccccc-1111-2222-3333-444444444444'
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=9; Номенклатура=ДетальА; Количество=1; ИдентификаторФинЗаписи=dddddddd-1111-2222-3333-444444444444'
            )
        }
        $cmpV1Same = Compare-SelfCheckSnapshots -Current $reorderedV1 -ReferenceFile $refVerFile -DiffPath (Join-Path $sb 'diffV1Same.snapshots.diff.txt')
        Check ($cmpV1Same.Changed.Count -eq 0 -and $cmpV1Same.Added.Count -eq 0 -and $cmpV1Same.Gone.Count -eq 0) 'перестановка строк при той же ВерсияДанных не должна считаться изменением снимка'

        $changedV1 = @{
            $snapKeyV1 = @(
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=8; Номенклатура=ДетальА; Количество=5; ИдентификаторФинЗаписи=cccccccc-1111-2222-3333-444444444444'
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=9; Номенклатура=ДетальА; Количество=1; ИдентификаторФинЗаписи=dddddddd-1111-2222-3333-444444444444'
            )
        }
        $cmpV1Diff = Compare-SelfCheckSnapshots -Current $changedV1 -ReferenceFile $refVerFile -DiffPath (Join-Path $sb 'diffV1Diff.snapshots.diff.txt')
        Check ($cmpV1Diff.Changed.Count -eq 1) 'изменение движений при той же ВерсияДанных должно фиксироваться как изменение снимка'

        $editedV2 = @{
            $snapKeyV2 = @(
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=8; Номенклатура=ДетальА; Количество=9; ИдентификаторФинЗаписи=eeeeeeee-1111-2222-3333-444444444444'
                'РегистрНакопления.СебестоимостьТоваров | Период=20261203095235; НомерСтроки=9; Номенклатура=ДетальА; Количество=1; ИдентификаторФинЗаписи=ffffffff-1111-2222-3333-444444444444'
            )
        }
        $diff3Path = Join-Path $sb 'diff3.snapshots.diff.txt'
        $keys3Path = Join-Path $sb 'diff3.snapshots.keys.txt'
        $cmpV2 = Compare-SelfCheckSnapshots -Current $editedV2 -ReferenceFile $refVerFile -DiffPath $diff3Path
        Check ($cmpV2.Changed.Count -eq 0 -and $cmpV2.Added.Count -eq 1 -and $cmpV2.Gone.Count -eq 1) 'правка исходного документа со сменой ВерсияДанных должна давать +1/-1 ключ вместо изменения снимка'
        Check (Test-Path -LiteralPath $keys3Path) 'для смены ВерсияДанных должен создаваться файл diff3.snapshots.keys.txt'
        $keys3Text = [System.IO.File]::ReadAllText($keys3Path, $utf8)
        Check ($keys3Text.Contains("+`t" + $snapKeyV2) -and $keys3Text.Contains("-`t" + $snapKeyV1)) 'в diff3.snapshots.keys.txt должны быть оба ключа (+v2 и -v1)'

        $caseKeyUpper = 'движения|Документ.ТестДвижений|11111111-2222-3333-4444-555555555555|v=AAAAAAAAAAE='
        $caseKeyLower = 'движения|Документ.ТестДвижений|11111111-2222-3333-4444-555555555555|v=AAAAAAAAAaE='
        $refCaseFile = Join-Path $sb 'refCase.snapshots.txt'
        $refCaseLines = @(
            ('@@snap ' + $caseKeyUpper)
            '|Строка=1'
            '@@snap-end'
        )
        [System.IO.File]::WriteAllLines($refCaseFile, $refCaseLines, $Utf8Bom)
        $currentCase = New-Object 'System.Collections.Hashtable' ([System.StringComparer]::Ordinal)
        $currentCase[$caseKeyLower] = @('Строка=2')
        $cmpCase = Compare-SelfCheckSnapshots -Current $currentCase -ReferenceFile $refCaseFile -DiffPath (Join-Path $sb 'diffCase.snapshots.diff.txt')
        Check ($cmpCase.Changed.Count -eq 0 -and $cmpCase.Added.Count -eq 1 -and $cmpCase.Gone.Count -eq 1) 'Base64-суффиксы с разным регистром должны различаться (Ordinal) и давать +1/-1 ключ'

        $pieceFile = Join-Path $sb 'piece-case.txt'
        $pieceLines = @(
            '@@journal'
            '[ОК] тест'
            '@@snapshots'
            ('@@snap ' + $caseKeyUpper)
            '|A'
            '@@snap-end'
            ('@@snap ' + $caseKeyLower)
            '|B'
            '@@snap-end'
        )
        [System.IO.File]::WriteAllLines($pieceFile, $pieceLines, $Utf8Bom)
        $pieceParsed = Read-SelfCheckPiece $pieceFile
        Check ($pieceParsed.Snapshots.Count -eq 2) ('Read-SelfCheckPiece должен сохранять оба Base64-ключа с разным регистром, получено: {0}' -f $pieceParsed.Snapshots.Count)

        # 8. Read-ExchangeSnapshotKeys снимает суффикс |v=..., чтобы Write-ExchangeSetFile ставил колонку «снимок» для новых и старых эталонов.
        $exSnapFile = Join-Path $sb 'exchange.snapshots.txt'
        $exSnapLines = @(
            '@@snap обмен|Узел1|Документ.ТестА|11111111-1111-1111-1111-111111111111|v=0000000000000001'
            '|<Message/>'
            '@@snap-end'
            '@@snap обмен|Узел1|Документ.ТестБ|22222222-2222-2222-2222-222222222222'
            '|<Message/>'
            '@@snap-end'
        )
        [System.IO.File]::WriteAllLines($exSnapFile, $exSnapLines, $Utf8Bom)
        $exSnapKeys = Read-ExchangeSnapshotKeys $exSnapFile
        $exResults = [ordered]@{
            'Узел1|Документ.ТестА|11111111-1111-1111-1111-111111111111' = [pscustomobject]@{ State = 'ok'; Text = '' }
            'Узел1|Документ.ТестБ|22222222-2222-2222-2222-222222222222' = [pscustomobject]@{ State = 'ok'; Text = '' }
            'Узел1|Документ.ТестВ|33333333-3333-3333-3333-333333333333' = [pscustomobject]@{ State = 'ok'; Text = '' }
        }
        $exSetFile = Join-Path $sb 'exchange-set.txt'
        Write-ExchangeSetFile -Results $exResults -Path $exSetFile -SnapshotKeys $exSnapKeys
        $exSetRows = @([System.IO.File]::ReadAllLines($exSetFile, [System.Text.Encoding]::UTF8) | ForEach-Object { $_.TrimStart([char]0xFEFF) })
        Check ($exSetRows.Count -eq 3) ('ожидалось 3 строки в наборе обмена, получено: {0}' -f $exSetRows.Count)
        Check ($exSetRows[0] -eq "Узел1`tДокумент.ТестА`t11111111-1111-1111-1111-111111111111`tснимок") 'для объекта со снимком |v=<hex> должна ставиться четвёртая колонка «снимок»'
        Check ($exSetRows[1] -eq "Узел1`tДокумент.ТестБ`t22222222-2222-2222-2222-222222222222`tснимок") 'для объекта со старым снимком без |v= должна ставиться четвёртая колонка «снимок»'
        Check ($exSetRows[2] -eq "Узел1`tДокумент.ТестВ`t33333333-3333-3333-3333-333333333333") 'для объекта без снимка четвёртая колонка «снимок» не должна ставиться'
    }
}
