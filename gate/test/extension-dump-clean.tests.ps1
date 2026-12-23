#requires -Version 5.1
@{
    Name = 'extension-dump-clean'
    Text = 'Invoke-ExtensionDumps очищает кеш дампа перед полной /DumpConfigToFiles без -update, удаляет осиротевшие файлы из дампа и папку пропавшего расширения'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        . (Join-Path $sb 'common.ps1')

        $runAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $sb 'run.ps1'), [ref]$null, [ref]$null)
        foreach ($fnName in @('Invoke-ExtensionDumps', 'Remove-OrphanedDumpObjects', 'Add-SelfCheckSnapshot', 'Read-SelfCheckPiece', 'Read-SelfCheckSnapshots', 'Read-ExchangeSnapshotKeys', 'Write-ExchangeSetFile', 'Get-MaskedSnapshotLine', 'Get-SelfCheckSnapshotIndex', 'Compare-SelfCheckSnapshots')) {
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

        # ** Хлебников С.Ю. 20261223 Снимок не может получить версию, которую прочитали только после операции.
        $objPath = Join-Path (Split-Path -Parent $ciRoot) 'epf\ВыполнитьПослеОбновления\Ext\ObjectModule.bsl'
        if (-not (Test-Path -LiteralPath $objPath)) { $objPath = Join-Path $ciRoot 'tools\src\ВыполнитьПослеОбновления\Ext\ObjectModule.bsl' }
        $obj = [IO.File]::ReadAllText($objPath, $utf8)
        $exchange = [regex]::Match($obj, '(?s)Процедура ВыгрузитьСнимокОбмена\(.*?КонецПроцедуры').Value
        $prints = [regex]::Match($obj, '(?s)Процедура ПроверитьПечатныеФормыДокумента\(.*?КонецПроцедуры').Value
        $posting = [regex]::Match($obj, '(?s)Функция ПерепровестиДокументВТранзакции\(.*?КонецФункции').Value
        Check ($exchange -match '(?s)Если .+СнимкиВключены\(\) Тогда.*?СуффиксВерсииДанныхСнимка\(СсылкаОбъекта\).*?ВыгрузитьДокументВТранзакции\(.*?ПроверенныйСуффиксСнимка\(СсылкаОбъекта,') 'обмену нужны обе границы чтения и проверка флага'
        Check ($prints -match '(?s)Если СнимкиВключены\(\) Тогда.*?Получить\(СсылкаКоманды\).*?Если ГруппаСнимков = Неопределено Тогда.*?СуффиксВерсииДанныхСнимка\(СсылкаКоманды\).*?ПроверитьПечатнуюФорму\(.*?КонецЦикла;.*?ПроверенныйСуффиксСнимка\(') 'формы одной ссылки должны использовать одно чтение до и одно после всех команд'
        Check ($posting -match '(?s)СниматьДвиженияДокумента\(.*?ФорматироватьСуффиксВерсииДанных\(ДокументОбъект\.ВерсияДанных\).*?Исключение.*?ОшибкаВерсииСнимка\(.*?ДокументОбъект\.Записать\(.*?КлючДокумента \+ СуффиксВерсииДо') 'для движений нужна версия именно перепроводимого объекта до записи'
        Check ($obj -match '(?s)Функция ПроверенныйСуффиксСнимка\(.*?СуффиксВерсииДанныхСнимка\(Ссылка\).*?СуффиксДо <> СуффиксПосле.*?Возврат "\|v=!changed"') 'смена версии в ходе формирования должна блокировать сравнение'
        Check ($obj -match '(?s)Функция ОшибкаВерсииСнимка\(.*?ЗаписьЖурналаРегистрации\(.*?ПодробноеПредставлениеОшибки\(.*?Возврат "\|v=!error"') 'сбой чтения версии нужно отличить от отсутствия реквизита и записать причину в журнал'
        # ** Хлебников С.Ю. 20261223 конец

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

        # 7. Смена формата или версии не отменяет сравнение. Для Base64 важен регистр.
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
        Check ($cmpV2.Changed.Count -eq 1 -and $cmpV2.Added.Count -eq 0 -and $cmpV2.Gone.Count -eq 0) 'смена версии не должна прятать изменённые строки'
        Check ($cmpV2.VersionChanges.Count -eq 1 -and $cmpV2.Changed[0] -ceq $snapKey) 'версия входа учитывается отдельно от постоянного ключа'
        Check (-not (Test-Path -LiteralPath $keys3Path)) 'изменение версии того же объекта не является сменой состава'
        $diff3 = [IO.File]::ReadAllText($diff3Path, $utf8)
        Check ($diff3.Contains('Количество=9') -and $diff3.Contains('Количество=2')) 'в разнице нет изменившихся количеств'

        $altFile = Join-Path $sb 'before-alternate.snapshots.txt'
        $otherKey = $snapKey.Replace('11111111-', '88888888-')
        [IO.File]::WriteAllLines($altFile, [string[]]@(('@@snap ' + $otherKey), '|Кол=5', '@@snap-end'), $Utf8Bom)
        $restored = Compare-SelfCheckSnapshots -Current $editedV2 -ReferenceFile $altFile -HistoricalFile $refFile -DiffPath ''
        Check ($restored.Changed.Count -eq 1 -and $restored.Added.Count -eq 0) 'при возврате исходной ссылки после выбора другой для «до» нужен контроль прежнего снимка'

        $reportOnly = Compare-SelfCheckSnapshots -Current @{ 'отчет|Пример' = @('итог') } -ReferenceFile $refFile -DiffPath ''
        Check ($reportOnly.Invalid.Count -eq 0 -and $reportOnly.Added.Count -eq 1) 'для отчёта УИД не требуется'
        $otherSize = @{ ($snapKey + '|v=0001') = @('строка') }
        $firstSize = Compare-SelfCheckSnapshots -Current $otherSize -ReferenceFile $altFile -DiffPath ''
        Check ($firstSize.Invalid.Count -eq 0) 'первая версия объекта не должна зависеть от длины версии другого объекта'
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
        Check ($cmpCase.Changed.Count -eq 1 -and $cmpCase.VersionChanges.Count -eq 1) 'различный регистр старых Base64-версий должен учитываться при сравнении тела'
        $currentCase[$caseKeyUpper] = @('Строка=1')
        $ambiguous = Compare-SelfCheckSnapshots -Current $currentCase -ReferenceFile $refCaseFile -DiffPath ''
        Check ($ambiguous.Invalid.Count -eq 1) 'две версии одной ссылки в наборе нельзя считать достоверным снимком'
        $other = @{ ('печать|другой объект|Команда|Макет|ffffffff-2222-3333-4444-555555555555|v=0000000000000001') = @('тест') }
        $different = Compare-SelfCheckSnapshots -Current $other -ReferenceFile $refVerFile -DiffPath ''
        Check ($different.Added.Count -eq 1 -and $different.Gone.Count -eq 1 -and $different.Changed.Count -eq 0 -and $different.Invalid.Count -eq 0) 'новый объект должен остаться справочной сменой состава'
        $missing = Compare-SelfCheckSnapshots -Current $reorderedCurrent -ReferenceFile $refVerFile -DiffPath ''
        Check ($missing.Invalid.Count -eq 1) 'потеря имевшейся версии должна останавливать обновление эталона'

        $formKey = 'печать|Документ.Вид|Печать|Макет|11111111-2222-3333-4444-555555555555'
        $otherForms = New-Object 'System.Collections.Hashtable' ([System.StringComparer]::Ordinal)
        $otherForms[$formKey] = @('Первый')
        $otherForms[$formKey.Replace('Макет', 'Другой')] = @('Второй')
        $otherForms[$formKey.Replace('Печать', 'Акт')] = @('Третий')
        $separate = Compare-SelfCheckSnapshots -Current $otherForms -ReferenceFile $refCaseFile -DiffPath ''
        Check ($separate.Added.Count -eq 3 -and $separate.Invalid.Count -eq 0) 'различные команды и макеты нельзя объединять'
        $otherForms[$formKey.Replace('Макет', 'МАКЕТ')] = @('Четвёртый')
        $collision = Compare-SelfCheckSnapshots -Current $otherForms -ReferenceFile $refCaseFile -DiffPath ''
        Check ($collision.Invalid.Count -eq 1) 'неоднозначное совпадение имён в одном замере должно блокировать положительный результат'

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
        $repeated = Join-Path $sb 'repeated.txt'
        $wire = '@@snap ' + $caseKeyUpper
        $payload = [string[]]@($wire, '|Строка=9', '@@snap-end', $wire, '|Строка=1', '@@snap-end')
        [IO.File]::WriteAllLines($repeated, $payload, $Utf8Bom)
        $filePair = Compare-SelfCheckSnapshots -Current (Read-SelfCheckSnapshots $repeated) -ReferenceFile $refCaseFile -DiffPath ''
        Check ($filePair.Invalid.Count -gt 0 -and $filePair.Changed.Count -eq 1) 'одинаковые ключи в файле скрыли первое отличие'
        [IO.File]::WriteAllLines($repeated, [string[]](@('@@journal', '@@snapshots') + $payload), $Utf8Bom)
        $piecePair = Compare-SelfCheckSnapshots -Current (Read-SelfCheckPiece $repeated).Snapshots -ReferenceFile $refCaseFile -DiffPath ''
        Check ($piecePair.Invalid.Count -gt 0 -and $piecePair.Changed.Count -eq 1) 'одинаковые ключи в части журнала скрыли первое отличие'

        foreach ($broken in @("invalid", "empty", "nested", "open")) {
            $incomplete = switch ($broken) {
                'invalid' { @('@@snap-end') }
                'empty' { @('@@snap ', '|строка', '@@snap-end') }
                'nested' { @($wire, '|строка', $wire, '|строка', '@@snap-end') }
                'open' { @($wire, '|строка') }
            }
            [IO.File]::WriteAllLines($repeated, [string[]]$incomplete, $Utf8Bom)
            $filePair = Compare-SelfCheckSnapshots -Current (Read-SelfCheckSnapshots $repeated) -ReferenceFile $refCaseFile -DiffPath ''
            Check ($filePair.Invalid.Count -gt 0) ("не распознан повреждённый блок в файле {0}" -f $broken)
            [IO.File]::WriteAllLines($repeated, [string[]](@('@@journal', '@@snapshots') + $incomplete), $Utf8Bom)
            $piecePair = Compare-SelfCheckSnapshots -Current (Read-SelfCheckPiece $repeated).Snapshots -ReferenceFile $refCaseFile -DiffPath ''
            Check ($piecePair.Invalid.Count -gt 0) ("не распознан повреждённый блок в журнале {0}" -f $broken)
        }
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

# ** Хлебников С.Ю. 20261223 Проверяем итог запуска и файлы эталона через настоящий run.ps1 с подставной 1С.
foreach ($mode in @('kit', 'asis')) {
    foreach ($case in @('legacy', 'changed', 'same', 'equal', 'unstable', 'error', 'suffix', 'repeat', 'substitute', 'remove', 'tail', 'truncated', 'uid', 'short')) {
        if ($mode -eq 'kit' -and $case -in @('suffix', 'repeat', 'substitute', 'remove', 'tail', 'truncated', 'uid')) { continue }
        @{
            Name = "gate-snapshot-version-$mode-$case"
            Text = 'различия тела, сбой или смена версии во время чтения блокируют принятие эталона'
            Run = {
                param($Name)
                $sb = New-Sandbox $Name
                $withKit = $Name.Contains('-kit-')
                $scenario = $Name.Split('-')[-1]
                $root = Join-Path $sb 'baseline\erp_temp_test'
                $reference = Join-Path $root 'selfcheck.snapshots.txt'
                $norm = Join-Path $root 'selfcheck.norm.txt'
                $key = 'движения|Документ.ТестДвижений|11111111-2222-3333-4444-555555555555'
                $prior = if ($scenario -eq 'legacy') { $key } else { $key + '|v=0000000000000001' }
                $current = switch ($scenario) {
                    'same' { $prior }
                    'unstable' { $key + '|v=!changed' }
                    'suffix' { $key + '|v=0000000000000002|' }
                    'repeat' { $key + '|v=!error|v=0000000000000002' }
                    'tail' { $key + '|v0000000000000002' }
                    'truncated' { $key + '|v' }
                    'uid' { $key.Substring(0, $key.Length - 1) + '|v=0000000000000002' }
                    'short' { $key + '|v=00000000000002' }
                    'error' { $key + '|v=!error' }
                    default { $key + '|v=0000000000000002' }
                }
                $oldBody = 'Количество=1'
                $newBody = if ($scenario -in @('equal', 'unstable', 'error')) { $oldBody } else { 'Количество=9' }
                $fake = @{ selfcheck = @() }
                $runArgs = '-OnNotGreen Keep'
                $step = 'Самопроверка'
                if ($withKit) {
                    $step += ' после загрузки'
                    $runArgs += (' -Kit "{0}" -FreshBefore' -f (Add-InboxFile $sb $cfeName))
                    $beforeTasks = New-ExchangeTasks ''
                    $beforeTasks[1].snapshots = @{ $prior = $oldBody }
                    if ($scenario -eq 'short') {
                        [void][IO.Directory]::CreateDirectory($root)
                        [IO.File]::WriteAllLines($norm, [string[]]@('[ОК] эталон'), $utf8Bom)
                        [IO.File]::WriteAllLines($reference, [string[]]@(('@@snap ' + $prior), ('|' + $oldBody), '@@snap-end'), $utf8Bom)
                        # Оба новых замера укорочены одинаково относительно исходного эталона.
                        $beforeTasks[1].snapshots = @{ $current = $oldBody }
                    }
                    $fake.selfcheck += @{ tasks = $beforeTasks }
                }
                elseif ($scenario -ne 'error') {
                    [void][IO.Directory]::CreateDirectory($root)
                    [IO.File]::WriteAllLines($norm, [string[]]@('[ОК] эталон'), $utf8Bom)
                    [IO.File]::WriteAllLines($reference, [string[]]@(('@@snap ' + $prior), ('|' + $oldBody), '@@snap-end'), $utf8Bom)
                }
                $afterTasks = New-ExchangeTasks ''
                $afterTasks[1].snapshots = @{ $current = $newBody }
                $fake.selfcheck += @{ tasks = $afterTasks; fingerprint = 'после' }
                $r = Invoke-Script -Sandbox $sb -Arguments $runArgs -Fake $fake
                Check-Common $r
                if ($scenario -eq 'equal') {
                    Check-Verdict $r 'GREEN' 0
                    Check-Step $r $step 'OK'
                    Check ((Get-Step $r $step).detail -match 'изменилась версия входа') 'переход версии не показан'
                }
                else {
                    Check-Verdict $r 'YELLOW' 2
                    Check-Step $r $step 'WARN'
                    if ($withKit -and $scenario -eq 'short') { Check-Step $r 'Самопроверка до загрузки' 'WARN' }
                    if ($scenario -in @('suffix', 'repeat', 'substitute', 'remove', 'tail', 'truncated', 'uid', 'short')) {
                        if ($scenario -in @('substitute', 'remove')) {
                            # Файл меняется после первоначальной проверки и до первой записи эталона.
                            $file = Join-Path $sb 'run.ps1'
                            $code = [IO.File]::ReadAllText($file, $utf8)
                            $where = $code.IndexOf('Assert-AcceptedSnapshotVersions -RunPath $acceptDir')
                            Check ($where -ge 0) 'не найдена предварительная проверка'
                            $where = $code.IndexOf([Environment]::NewLine, $where)
                            $alter = '$sample = Join-Path $acceptDir "selfcheck-after.snapshots.txt"; '
                            if ($scenario -eq 'remove') { $alter += 'Rename-Item -LiteralPath $sample -NewName "lost.txt"' }
                            else { $alter += '[IO.File]::AppendAllText($sample, "подмена")' }
                            [IO.File]::WriteAllText($file, $code.Insert($where, [Environment]::NewLine + $alter), $utf8Bom)
                        }
                        $saved = @(Get-ChildItem -LiteralPath $root -File | Sort-Object Name | ForEach-Object { $_.Name + (Get-FileHash -LiteralPath $_.FullName).Hash })
                        [IO.File]::WriteAllText((Join-Path $r.RunDir 'unittests.txt'), 'тесты прогона', $utf8Bom)
                        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
                        Check ($LASTEXITCODE -ne 0) 'разрешено принять недостоверный снимок'
                        $actual = @(Get-ChildItem -LiteralPath $root -File | Sort-Object Name | ForEach-Object { $_.Name + (Get-FileHash -LiteralPath $_.FullName).Hash })
                        Check (($actual -join '|') -ceq ($saved -join '|')) 'при отказе изменён эталон'
                    }
                    if (-not $withKit -and $scenario -eq 'error') {
                        Check (-not (Test-Path -LiteralPath $reference) -and -not (Test-Path -LiteralPath $norm)) 'создан эталон при ошибке чтения'
                    }
                    else {
                        $content = [IO.File]::ReadAllLines($reference, $utf8)
                        Check ($content[0] -ceq ('@@snap ' + $prior) -and $content[1] -ceq ('|' + $oldBody)) 'эталон снимков сдвинулся при предупреждении'
                    }
                }
            }
        }
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 Равенство новой пары не должно скрывать уже случившееся расхождение.
foreach ($sourceCase in @('changed', 'error', 'casing', 'interrupted', 'accepted', 'lost')) {
    @{
        Name = "gate-snapshot-version-before-$sourceCase"
        Text = 'проверка до загрузки сохраняет прошлый эталон при расхождении или нестабильном входе'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $root = Join-Path $sb 'baseline\erp_temp_test'
            [void][IO.Directory]::CreateDirectory($root)
            $reference = Join-Path $root 'selfcheck.snapshots.txt'
            $norm = Join-Path $root 'selfcheck.norm.txt'
            $key = 'печать|Документ.Тест|Команда|Макет|11111111-2222-3333-4444-555555555555'
            [IO.File]::WriteAllLines($norm, [string[]]@('[ОК] эталон'), $utf8Bom)
            [IO.File]::WriteAllLines($reference, [string[]]@(('@@snap ' + $key), '|Количество=1', '@@snap-end'), $utf8Bom)
            $original = [IO.File]::ReadAllText($reference, $utf8)
            $beforeTasks = New-ExchangeTasks ''
            $afterTasks = New-ExchangeTasks ''
            $beforeKey = if ($Name.EndsWith('-error')) { $key + '|v=!error' } else { $key + '|v=0000000000000002' }
            $body = if ($Name.EndsWith('-error')) { 'Количество=1' } else { 'Количество=9' }
            if ($Name.EndsWith('-casing')) { $beforeKey = $beforeKey.Replace('Макет', 'МАКЕТ') }
            $beforeTasks[1].snapshots = @{ $beforeKey = $body }
            $afterKey = if ($Name.EndsWith('-casing')) { $beforeKey } else { $key + '|v=0000000000000002' }
            $afterTasks[1].snapshots = @{ $afterKey = $body }
            $fake = @{ selfcheck = @(@{ tasks = $beforeTasks }, @{ tasks = $afterTasks; fingerprint = 'после' }) }
            if ($Name.EndsWith('-lost')) {
                $file = Join-Path $sb 'run.ps1'
                $code = [IO.File]::ReadAllText($file, $utf8)
                $where = $code.IndexOf('$beforeCheck = Compare-SelfCheckSnapshots')
                Check ($where -ge 0) 'не найдено место сверки старого эталона'
                $alter = 'Rename-Item -LiteralPath $selfCheckSnapshotsFile -NewName "lost.txt"'
                [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
            }
            $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake $fake
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            Check-Step $r 'Самопроверка до загрузки' 'WARN'
            if ($Name.EndsWith('-lost')) {
                Check (-not (Test-Path -LiteralPath $reference)) 'изменённый снимок стал эталоном при утрате прежнего'
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
                Check ($LASTEXITCODE -ne 0) 'после потери исходного снимка разрешено ручное принятие'
                return
            }
            Check ([IO.File]::ReadAllText($reference, $utf8) -ceq $original) 'перезаписан снимок исходного состояния'
            Check ([IO.File]::ReadAllText($norm, $utf8).Trim() -ceq '[ОК] эталон') 'перезаписан эталон самопроверки'
            if ($Name.EndsWith('-accepted')) {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir | Out-Null
                Check ($LASTEXITCODE -eq 0) 'проверенное изменение не принято'
                Reset-FakeState $sb
                $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $afterTasks; fingerprint = 'повтор' })
                }
                Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'новый полный прогон') 'разрешено продолжение после ручного принятия'
                Check ((Get-Calls $repeat @('selfcheck')).Count -eq 0) 'после принятия повтор запущен'
                $oldVerdict = [IO.File]::ReadAllText((Join-Path $r.RunDir 'verdict.json'), $utf8) | ConvertFrom-Json
                Check ($oldVerdict.verdict -eq 'YELLOW') 'предупреждение старой цепочки потеряно'
                Check-Step $r 'Самопроверка до загрузки' 'WARN'
                Check ([IO.File]::ReadAllText($reference, $utf8).Contains('Количество=9')) 'после повторной проверки потеряно принятое изменение'
                Reset-FakeState $sb
                $fresh = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake $fake
                Check-Common $fresh
                Check-Verdict $fresh 'GREEN' 0
                Check-Step $fresh 'Самопроверка до загрузки' 'OK'
                Check-Step $fresh 'Самопроверка после загрузки' 'OK'
            }
            if ($Name.EndsWith('-changed') -or $Name.EndsWith('-casing')) {
                Check (Test-Path -LiteralPath (Join-Path $r.RunDir 'selfcheck-before.snapshots.diff.txt')) 'не сохранена разница исходного состояния'
            }
            if ($Name.EndsWith('-interrupted')) {
                Rename-Item -LiteralPath (Join-Path $r.RunDir 'verdict.json') -NewName 'interrupted.json'
                $steps = Join-Path $r.RunDir 'steps.jsonl'
                $remaining = @([IO.File]::ReadAllLines($steps, $utf8) | Where-Object { ($_ | ConvertFrom-Json).name -ne 'Самопроверка до загрузки' })
                [IO.File]::WriteAllLines($steps, [string[]]$remaining, $utf8Bom)
                Reset-FakeState $sb
                $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $afterTasks; fingerprint = 'повтор' })
                }
                Check-Common $repeat
                Check-Verdict $repeat 'YELLOW' 2
                Check-Step $repeat 'Самопроверка после загрузки' 'WARN'
                Check ([IO.File]::ReadAllText($reference, $utf8) -ceq $original) 'при потере предупреждения нельзя обновлять эталон'
            }
        }
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 Возврат ошибки сверяем с полным «до» и при отсутствии снимков.
foreach ($mode in @('fresh', 'cached', 'unstamped', 'interrupted', 'lost', 'reset')) {
    @{
        Name = "gate-snapshot-version-records-$mode"
        Text = 'выбор эталона записей при нуле снимков зависит от факта полного замера и сохраняется в продолжении'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $root = Join-Path $sb 'baseline\erp_temp_test'
            [void][IO.Directory]::CreateDirectory($root)
            $reference = Join-Path $root 'selfcheck.snapshots.txt'
            $norm = Join-Path $root 'selfcheck.norm.txt'
            $knownError = '[ОШИБКА] ' + $errorTasks[1].key + ' :: ' + $errorTasks[1].lines[0].Substring('[ОШИБКА] '.Length)
            [IO.File]::WriteAllLines($norm, [string[]]@($knownError), $utf8Bom)
            [IO.File]::WriteAllLines($reference, [string[]]@('@@snap печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555', '|Количество=1', '@@snap-end'), $utf8Bom)
            $oldRecord = [IO.File]::ReadAllText($norm, $utf8)
            $oldSnapshot = [IO.File]::ReadAllText($reference, $utf8)
            $file = Add-InboxFile $sb $cfeName
            $fake = @{ selfcheck = @(@{ fingerprint = 'sample' }, @{ tasks = $errorTasks; fingerprint = 'после' }) }
            if ($Name -match '-(cached|unstamped)$') {
                $hash = [System.Security.Cryptography.SHA256]::Create()
                try {
                    $known = [BitConverter]::ToString($hash.ComputeHash($utf8.GetBytes('sample'))).Replace('-', '').ToLowerInvariant()
                    $stamp = foreach ($part in @($norm, $reference)) {
                        [BitConverter]::ToString($hash.ComputeHash([IO.File]::ReadAllBytes($part))).Replace('-', '').ToLowerInvariant()
                    }
                }
                finally { $hash.Dispose() }
                foreach ($namePart in @('last', 'info')) {
                    $rows = @(('fingerprint=' + $known), 'run=sample')
                    if ($namePart -eq 'info' -and $Name.EndsWith('-cached')) {
                        $rows += ('sampleStamp=' + ($stamp -join '|') + '|нет файла')
                    }
                    [IO.File]::WriteAllLines((Join-Path $root ("selfcheck.{0}.txt" -f $namePart)), [string[]]$rows, $utf8Bom)
                }
                $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f $file) -Fake $fake
                Check-Common $r
                if ($Name.EndsWith('-unstamped')) {
                    Check-Verdict $r 'RED' 1
                    Check ((Get-Step $r 'Самопроверка до загрузки').detail -notmatch 'не запускалась') 'старый эталон без контрольной суммы использован для пропуска замера'
                    return
                }
                Check-Verdict $r 'GREEN' 0
                Check ((Get-Step $r 'Самопроверка до загрузки').detail -match 'не запускалась') 'прежний отпечаток не был использован'
                Check ((Get-Step $r 'Самопроверка после загрузки').detail -match 'известных ошибок: 1') 'при совпадении отпечатка ошибку из эталона нужно считать известной'
                return
            }
            $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f $file) -Fake $fake
            Check-Common $r
            Check-Verdict $r 'RED' 1
            Check-Step $r 'Самопроверка после загрузки' 'FAIL'
            Check ([IO.File]::ReadAllText($norm, $utf8) -ceq $oldRecord -and [IO.File]::ReadAllText($reference, $utf8) -ceq $oldSnapshot) 'исходный эталон сдвинулся при возврате ошибки'
            if ($Name -match '-(interrupted|lost|reset)$') {
                Rename-Item -LiteralPath (Join-Path $r.RunDir 'verdict.json') -NewName 'interrupted.json'
                $resume = Join-Path $r.RunDir 'resume.json'
                $state = [IO.File]::ReadAllText($resume, $utf8) | ConvertFrom-Json
                if ($Name.EndsWith('-reset')) {
                    $state.fullBefore = $false
                    $state.beforeStamp = ''
                }
                else { $state.PSObject.Properties.Remove('fullBefore') }
                if ($Name.EndsWith('-lost')) {
                    $state.PSObject.Properties.Remove('beforeStamp')
                    $state.PSObject.Properties.Remove('afterStamp')
                }
                [IO.File]::WriteAllText($resume, (ConvertTo-Json $state -Depth 10), $utf8Bom)
            }
            Reset-FakeState $sb
            $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $errorTasks; fingerprint = 'повтор' })
            }
            if ($Name -match '-(interrupted|lost|reset)$') {
                Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'сведения полного замера') 'утрачен признак полного замера, продолжение нужно запретить'
                Check ([IO.File]::ReadAllText($norm, $utf8) -ceq $oldRecord -and [IO.File]::ReadAllText($reference, $utf8) -ceq $oldSnapshot) 'исходный эталон изменился'
                return
            }
            Check-Common $repeat
            Check-Verdict $repeat 'RED' 1
            Check-Step $repeat 'Самопроверка после загрузки' 'FAIL'
            Check ([IO.File]::ReadAllText($norm, $utf8) -ceq $oldRecord -and [IO.File]::ReadAllText($reference, $utf8) -ceq $oldSnapshot) 'продолжение не сохранило прежний эталон'
        }
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 Самопроверка могла иметь эталон записей и обменов без снимков.
@{
    Name = 'gate-snapshot-version-reference-without-snapshots'
    Text = 'нестабильный вход после установки сохраняет прежние записи и обмены, даже если у них не было снимков'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        [void][IO.Directory]::CreateDirectory($root)
        $saved = @{
            'selfcheck.norm.txt' = '[ОК] эталон'
            'selfcheck.info.txt' = 'run=previous'
            'selfcheck.exchange.txt' = "ok`tУзел|Документ.Тест|11111111-2222-3333-4444-555555555555`t"
        }
        foreach ($item in $saved.GetEnumerator()) { [IO.File]::WriteAllText((Join-Path $root $item.Key), $item.Value, $utf8Bom) }
        $afterTasks = New-ExchangeTasks ''
        $afterTasks[1].snapshots = @{ 'печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555|v=!error' = 'Форма' }
        $fake = @{ selfcheck = @(@{}, @{ tasks = $afterTasks; fingerprint = 'после' }) }
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake $fake
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка после загрузки' 'WARN'
        foreach ($path in @($root, (Join-Path $r.RunDir 'before-selfcheck'))) {
            foreach ($item in $saved.GetEnumerator()) {
                $file = Join-Path $path $item.Key
                Check ((Test-Path -LiteralPath $file) -and [IO.File]::ReadAllText($file, $utf8) -ceq $item.Value) ("изменился файл {0}" -f $file)
            }
            Check (-not (Test-Path -LiteralPath (Join-Path $path 'selfcheck.snapshots.txt'))) 'появился недостоверный эталон снимков'
        }
    }
}

@{
    Name = 'gate-snapshot-version-accept'
    Text = 'ручное принятие недостоверного снимка запрещено до записи любого файла, исправная повторная проверка проходит'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        [void][IO.Directory]::CreateDirectory($root)
        $key = 'движения|Документ.Тест|11111111-2222-3333-4444-555555555555'
        $wire = $key + '|v=0000000000000001'
        $norm = Join-Path $root 'selfcheck.norm.txt'
        $snap = Join-Path $root 'selfcheck.snapshots.txt'
        $unit = Join-Path $root 'unittests.txt'
        [IO.File]::WriteAllText($norm, '[ОК] эталон', $utf8Bom)
        [IO.File]::WriteAllText($unit, 'прежние тесты', $utf8Bom)
        [IO.File]::WriteAllLines($snap, [string[]]@(('@@snap ' + $wire), '|Количество=1', '@@snap-end'), $utf8Bom)
        $original = [IO.File]::ReadAllText($snap, $utf8)
        $tasks = New-ExchangeTasks ''
        $tasks[1].snapshots = @{ ($key + '|v=!error') = 'Количество=1' }
        $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{ selfcheck = @(@{ tasks = $tasks }) }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        $runSnap = Join-Path $r.RunDir 'selfcheck-after.snapshots.txt'
        [IO.File]::WriteAllText((Join-Path $r.RunDir 'unittests.txt'), 'тесты прогона', $utf8Bom)
        foreach ($kind in @('error', 'changed', 'lost', 'duplicate')) {
            if ($kind -eq 'changed') { [IO.File]::WriteAllText($runSnap, $original.Replace('|v=0000000000000001', '|v=!changed'), $utf8Bom) }
            if ($kind -eq 'lost') { [IO.File]::WriteAllText($runSnap, $original.Replace($wire, $key), $utf8Bom) }
            if ($kind -eq 'duplicate') { [IO.File]::WriteAllText($runSnap, ($original + $original.Replace('|v=0000000000000001', '|v=0000000000000002')), $utf8Bom) }
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
            Check ($LASTEXITCODE -ne 0) ("недостоверный снимок принят вручную, случай {0}" -f $kind)
            Check ([IO.File]::ReadAllText($snap, $utf8) -ceq $original -and [IO.File]::ReadAllText($norm, $utf8) -ceq '[ОК] эталон') 'изменён эталон самопроверки при отказе'
            Check ([IO.File]::ReadAllText($unit, $utf8) -ceq 'прежние тесты') 'до проверки снимка запись других эталонов запрещена'
        }
        Reset-FakeState $sb
        $tasks[1].snapshots = @{ $wire = 'Количество=1' }
        $repeat = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{ selfcheck = @(@{ tasks = $tasks }) }
        Check-Common $repeat
        Check-Verdict $repeat 'GREEN' 0
        $tasks[1].snapshots = @{ $wire = 'Количество=2' }
        Reset-FakeState $sb
        $valid = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{ selfcheck = @(@{ tasks = $tasks }) }
        Check-Common $valid
        Check-Verdict $valid 'YELLOW' 2
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $valid.RunDir | Out-Null
        Check ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText($snap, $utf8).Contains('Количество=2')) 'подтверждённое изменение содержимого должно приниматься вручную'
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 После отката нельзя пропускать полный замер по отпечатку от других записей.
@{
    Name = 'gate-snapshot-version-rollback'
    Text = 'повтор установки без явного замера после отката выявляет вернувшуюся ошибку'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        [void][IO.Directory]::CreateDirectory($root)
        $knownError = '[ОШИБКА] ' + $errorTasks[1].key + ' :: ' + $errorTasks[1].lines[0].Substring('[ОШИБКА] '.Length)
        [IO.File]::WriteAllLines((Join-Path $root 'selfcheck.norm.txt'), [string[]]@($knownError), $utf8Bom)
        $fake = @{ selfcheck = @(@{ fingerprint = 'sample' }, @{ tasks = $errorTasks; fingerprint = 'после' }) }
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Rollback' -f (Add-InboxFile $sb $cfeName)) -Fake $fake
        Check-Common $r
        Check-Verdict $r 'RED' 1
        Check ($r.Verdict.kitDecision -eq 'rolledBack') 'не выполнен откат тестового комплекта'
        Reset-FakeState $sb
        $repeat = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake $fake
        Check-Common $repeat
        Check-Verdict $repeat 'RED' 1
        Check-Step $repeat 'Самопроверка после загрузки' 'FAIL'
        Check ((Get-Step $repeat 'Самопроверка до загрузки').detail -notmatch 'не запускалась') 'отпечаток другого набора отменил нужную проверку'
    }
}

foreach ($fault in @('missing', 'changed', 'copy')) {
    @{
        Name = "gate-snapshot-version-rollback-$fault"
        Text = 'повреждённая копия до отката не может заменить действующий эталон'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $root = Join-Path $sb 'baseline\erp_temp_test'
            [void][IO.Directory]::CreateDirectory($root)
            $norm = Join-Path $root 'selfcheck.norm.txt'
            [IO.File]::WriteAllText($norm, '[ОК] оригинал', $utf8Bom)
            $file = Join-Path $sb 'run.ps1'
            $code = [IO.File]::ReadAllText($file, $utf8)
            if ($Name.EndsWith('-copy')) {
                $where = $code.IndexOf('$copyStamp = Get-SelfCheckSampleStamp $referenceSnapshotDir')
                Check ($where -ge 0) 'не найдено место сверки копии'
                $alter = 'Rename-Item -LiteralPath (Join-Path $referenceSnapshotDir "selfcheck.norm.txt") -NewName "lost.txt"'
                [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
                $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Rollback' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                    selfcheck = @(@{}, @{ tasks = $errorTasks; fingerprint = 'после' })
                }
                Check ($r.ExitCode -ne 0 -and ($r.Output -join ' ') -match 'исходный эталон') 'нет отказа в загрузке при неполной копии'
                Check ((Get-Calls $r @('/LoadCfg')).Count -eq 0) 'начата загрузка с неполной копией'
                Check ((Test-Path -LiteralPath $norm) -and [IO.File]::ReadAllText($norm, $utf8) -ceq '[ОК] оригинал') 'неполная копия затёрла оригинал'
                return
            }
            $where = $code.IndexOf('try { $outcome = Invoke-KitRollback')
            Check ($where -ge 0) 'не найдено место начала отката'
            $alter = '[IO.File]::WriteAllText((Join-Path $referenceSnapshotDir "selfcheck.norm.txt"), "повреждено", $Utf8Bom)'
            if ($Name.EndsWith('-missing')) { $alter = 'Rename-Item -LiteralPath (Join-Path $referenceSnapshotDir "selfcheck.norm.txt") -NewName "lost.txt"' }
            [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
            $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Rollback' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                selfcheck = @(@{}, @{ tasks = $errorTasks; fingerprint = 'после' })
            }
            Check-Common $r
            Check-Verdict $r 'RED' 1
            Check ($r.Verdict.kitDecision -eq 'rolledBack') 'не выполнен откат тестового комплекта'
            Check ((Test-Path -LiteralPath $norm) -and [IO.File]::ReadAllText($norm, $utf8) -ceq '[ОК] оригинал') 'действующий эталон изменился'
            Check (($r.Output -join ' ') -match 'копия эталона') 'нет причины отказа от замены эталона'
            Check (-not (Test-Path -LiteralPath (Join-Path $root 'selfcheck.last.txt'))) 'после неполного восстановления остался отпечаток'
        }
    }
}

foreach ($defect in @('missing', 'incomplete', 'after', 'empty', 'legacy', 'source', 'restart')) {
    @{
        Name = "gate-snapshot-version-resume-$defect"
        Text = 'потерянный или повреждённый файл полного замера при продолжении не даёт перейти на старый эталон'
        Run = {
            param($Name)
            $sb = if ($Name -match '-(after|empty|legacy|source|restart)$') { New-Sandbox $Name -Config $unitConfig } else { New-Sandbox $Name }
            $root = Join-Path $sb 'baseline\erp_temp_test'
            [void][IO.Directory]::CreateDirectory($root)
            $norm = Join-Path $root 'selfcheck.norm.txt'
            $snap = Join-Path $root 'selfcheck.snapshots.txt'
            [IO.File]::WriteAllText($norm, '[ОК] эталон', $utf8Bom)
            [IO.File]::WriteAllLines($snap, [string[]]@('@@snap печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555', '|Количество=1', '@@snap-end'), $utf8Bom)
            $original = [IO.File]::ReadAllText($snap, $utf8)
            $before = New-ExchangeTasks 'Количество=1'
            $after = New-ExchangeTasks 'Количество=2'
            if ($Name -match '-(empty|legacy|source|restart)$') { $after = $before }
            $fake = @{ selfcheck = @(@{ tasks = $before }, @{ tasks = $after; fingerprint = 'после' }) }
            if ($Name -match '-(after|empty|legacy|source|restart)$') { $fake.unittests = @($unitAllOk); $fake.absent = @('Тесты') }
            $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake $fake
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            if ($Name -match '-(empty|legacy|source|restart)$') { Check-Step $r 'Самопроверка после загрузки' 'OK' }
            if ($Name.EndsWith('-restart')) {
                Reset-FakeState $sb
                $changed = @('Адаптация|1|active|hashПравка', 'Доработки|1|active|hashB')
                $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep unittests -OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ ext = $changed }, @{ tasks = $after; ext = $changed; fingerprint = 'новый'; writeErrors = 1 })
                    unittests = @($unitAllOk)
                } -Answers @(@{ Kind = 'one'; Header = 'База изменилась после прогона'; Item = '^Продолжить с «Проверки конфигуратором»' })
                Check-Common $repeat
                Check-Verdict $repeat 'YELLOW' 2
                Check ($repeat.Verdict.resume.start -eq 'checks') 'после изменения базы проверки не начаты заново'
                Check-Step $repeat 'Самопроверка после загрузки' 'WARN'
                Check (-not $repeat.Verdict.sampleStamps.afterStamp) 'использовано подтверждение прежнего замера'
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $repeat.RunDir *> $null
                Check ($LASTEXITCODE -ne 0) 'принят неполный повторный журнал'
                return
            }
            if ($Name -match '-(legacy|source)$') {
                $known = @{}
                foreach ($file in Get-ChildItem -LiteralPath $root -File -Filter 'selfcheck.*.txt') {
                    $known[$file.Name] = [IO.File]::ReadAllText($file.FullName, $utf8)
                }
                Check ($known['selfcheck.info.txt'].Contains('label=after')) 'не обновился эталон после успешного замера'
                if ($Name.EndsWith('-source')) {
                    [IO.File]::WriteAllText((Join-Path $r.RunDir 'selfcheck-before.norm.txt'), 'повреждённый замер', $utf8Bom)
                }
                else {
                    $resume = Join-Path $r.RunDir 'resume.json'
                    $state = [IO.File]::ReadAllText($resume, $utf8) | ConvertFrom-Json
                    $state.version = 1
                    foreach ($key in @('beforeStamp', 'afterStamp', 'fullBefore', 'beforeComplete', 'referenceStamp')) { $state.PSObject.Properties.Remove($key) }
                    [IO.File]::WriteAllText($resume, (ConvertTo-Json $state -Depth 10), $utf8Bom)
                    $verdictPath = Join-Path $r.RunDir 'verdict.json'
                    $oldVerdict = [IO.File]::ReadAllText($verdictPath, $utf8) | ConvertFrom-Json
                    $oldVerdict.PSObject.Properties.Remove('sampleStamps')
                    [IO.File]::WriteAllText($verdictPath, (ConvertTo-Json $oldVerdict -Depth 10), $utf8Bom)
                }
                Reset-FakeState $sb
                $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $after; fingerprint = 'повтор' })
                }
                Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'нужен новый прогон') 'при недостоверном замере надо остановиться до восстановления эталона'
                Check ((Get-Calls $repeat @('selfcheck')).Count -eq 0) 'проверка запущена вопреки потере замера'
                foreach ($key in $known.Keys) {
                    $file = Join-Path $root $key
                    Check ((Test-Path -LiteralPath $file) -and [IO.File]::ReadAllText($file, $utf8) -ceq $known[$key]) ("изменился файл {0}" -f $key)
                }
                return
            }
            if ($Name -match '-(after|empty)$') {
                Rename-Item -LiteralPath (Join-Path $r.RunDir 'verdict.json') -NewName 'interrupted.json'
                if ($Name.EndsWith('-empty')) {
                    $resume = Join-Path $r.RunDir 'resume.json'
                    $state = [IO.File]::ReadAllText($resume, $utf8) | ConvertFrom-Json
                    $state.afterStamp = ''
                    [IO.File]::WriteAllText($resume, (ConvertTo-Json $state -Depth 10), $utf8Bom)
                    Rename-Item -LiteralPath (Join-Path $r.RunDir 'selfcheck-after.snapshots.txt') -NewName 'sample-missing.txt'
                }
                else {
                    $steps = Join-Path $r.RunDir 'steps.jsonl'
                    $remaining = @([IO.File]::ReadAllLines($steps, $utf8) | Where-Object { ($_ | ConvertFrom-Json).name -ne 'Самопроверка после загрузки' })
                    [IO.File]::WriteAllLines($steps, [string[]]$remaining, $utf8Bom)
                }
                Reset-FakeState $sb
                $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep unittests -OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ fingerprint = 'проверка' }); unittests = @($unitAllOk)
                }
                Check-Common $repeat
                Check-Verdict $repeat 'YELLOW' 2
                if ($Name.EndsWith('-empty')) {
                    Check-Step $repeat 'Проверка файлов самопроверки' 'WARN'
                }
                else {
                    Check-Step $repeat 'Самопроверка после загрузки' 'WARN'
                    Check ([IO.File]::ReadAllText($snap, $utf8) -ceq $original) 'перезаписан снимок при потере предупреждения'
                }
                return
            }
            $sample = Join-Path $r.RunDir 'selfcheck-before.snapshots.txt'
            if ($Name.EndsWith('-missing')) {
                Rename-Item -LiteralPath $sample -NewName 'sample-missing.txt'
            }
            else {
                [IO.File]::WriteAllText($sample, [IO.File]::ReadAllText($sample, $utf8).Replace('Количество=1', 'Количество=2'), $utf8Bom)
            }
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
            Check ($LASTEXITCODE -ne 0) 'повреждённые файлы полного замера нельзя принять вручную'
            Reset-FakeState $sb
            $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $after; fingerprint = 'повтор' })
            }
            Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'полного замера') 'нет причины отказа от сравнения'
            Check ((Get-Calls $repeat @('selfcheck')).Count -eq 0) 'неподтверждённый замер использован'
            Check ([IO.File]::ReadAllText($snap, $utf8) -ceq $original -and [IO.File]::ReadAllText($norm, $utf8) -ceq '[ОК] эталон') 'изменён прежний эталон'
        }
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 Приёмка и продолжение проверяют состояние обоих замеров.
foreach ($defect in @('state', 'stamp')) {
    @{
        Name = "gate-snapshot-version-accept-missing-$defect"
        Text = 'пропажа сведений о замере не разрешает принять подменённые движения'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $root = Join-Path $sb 'baseline\erp_temp_test'
            $before = New-ExchangeTasks ''
            $after = New-ExchangeTasks ''
            $key = 'движения|Документ.Тест|11111111-2222-3333-4444-555555555555|v=0000000000000001'
            $before[1].snapshots = @{ $key = 'Количество=1' }
            $after[1].snapshots = @{ $key = 'Количество=2' }
            $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                selfcheck = @(@{ tasks = $before }, @{ tasks = $after; fingerprint = 'после' })
            }
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            $snap = Join-Path $root 'selfcheck.snapshots.txt'
            $original = [IO.File]::ReadAllText($snap, $utf8)
            $sample = Join-Path $r.RunDir 'selfcheck-after.snapshots.txt'
            [IO.File]::WriteAllText($sample, [IO.File]::ReadAllText($sample, $utf8).Replace('Количество=2', 'Количество=3'), $utf8Bom)
            $resume = Join-Path $r.RunDir 'resume.json'
            if ($Name.EndsWith('-state')) {
                Rename-Item -LiteralPath $resume -NewName 'sample-missing.json'
            }
            else {
                $saved = [IO.File]::ReadAllText($resume, $utf8) | ConvertFrom-Json
                $saved.PSObject.Properties.Remove('afterStamp')
                [IO.File]::WriteAllText($resume, (ConvertTo-Json $saved -Depth 10), $utf8Bom)
            }
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
            Check ($LASTEXITCODE -ne 0) 'изменённый после проверки снимок принят вручную'
            Check ([IO.File]::ReadAllText($snap, $utf8) -ceq $original) 'перезаписан эталон движений'
        }
    }
}

@{
    Name = 'gate-snapshot-version-accepted-exchange'
    Text = 'после ручного принятия продолжение выявляет повреждение исходного набора обменов'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $before = New-ExchangeResultTasks 'ok'
        $after = New-ExchangeResultTasks 'ok'
        $key = 'обмен|Бухгалтерия|Документ.СписаниеДС|' + $exchangeUid
        $before[1].snapshots[$key] = 'Количество=1'
        $after[1].snapshots[$key] = 'Количество=2'
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
            selfcheck = @(@{ tasks = $before }, @{ tasks = $after; fingerprint = 'после' })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir | Out-Null
        Check ($LASTEXITCODE -eq 0) 'не принято проверенное изменение'
        $info = Join-Path $sb 'baseline\erp_temp_test\selfcheck.info.txt'
        $accepted = [IO.File]::ReadAllText($info, $utf8)
        Check ($accepted.Contains('sampleStamp=') -and $accepted -match '(?m)^fingerprint=\s*$') 'у принятого эталона должна остаться проверка файлов без разрешения пропустить замер'
        $sample = Join-Path $r.RunDir 'selfcheck-before.exchange.txt'
        Check ([IO.File]::ReadAllText($sample, $utf8).Contains($exchangeUid)) 'в выгрузке отсутствует объект проверки'
        [IO.File]::WriteAllText($sample, [IO.File]::ReadAllText($sample, $utf8).Replace($exchangeUid, 'bbbbbbbb-1111-2222-3333-444444444444'), $utf8Bom)
        Reset-FakeState $sb
        $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
            selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $after; fingerprint = 'повтор' })
        }
        Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'полного замера') 'нет причины отказа от сравнения'
        Check ([IO.File]::ReadAllText($info, $utf8) -ceq $accepted) 'принятый эталон изменился'
        Check ((Get-Calls $repeat @('selfcheck', 'exch=')).Count -eq 0) 'повреждённый набор обменов передан в проверку'
        Check ((Get-Calls $repeat @('selfcheck')).Count -eq 0) 'повтор начат с повреждённым набором'
        Check ((Get-Calls $repeat @('selfcheck', 'caption=Самопроверка после загрузки комплекта')).Count -eq 0) 'запущена проверка с неполным входом'
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 Равный эталону повтор одного ключа не должен скрывать предыдущий результат.
@{
    Name = 'gate-snapshot-version-exact-duplicate'
    Text = 'повтор одного ключа в разных частях журнала блокирует автоматическую и ручную запись'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        [void][IO.Directory]::CreateDirectory($root)
        $key = 'движения|Документ.Тест|11111111-2222-3333-4444-555555555555|v=0000000000000001'
        $snap = Join-Path $root 'selfcheck.snapshots.txt'
        [IO.File]::WriteAllText((Join-Path $root 'selfcheck.norm.txt'), '[ОК] эталон', $utf8Bom)
        [IO.File]::WriteAllLines($snap, [string[]]@(('@@snap ' + $key), '|Количество=1', '@@snap-end'), $utf8Bom)
        $original = [IO.File]::ReadAllText($snap, $utf8)
        $tasks = New-ExchangeTasks ''
        $tasks[0].snapshots = @{ $key = 'Количество=9' }
        $tasks[1].snapshots = @{ $key = 'Количество=1' }
        $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{ selfcheck = @(@{ tasks = $tasks }) }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка' 'WARN'
        Check ([IO.File]::ReadAllText((Join-Path $r.RunDir 'selfcheck-after.snapshots.txt'), $utf8).Contains('Количество=9')) 'первый результат потерян'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
        Check ($LASTEXITCODE -ne 0) 'дублированный снимок принят вручную'
        Check ([IO.File]::ReadAllText($snap, $utf8) -ceq $original) 'перезаписан эталон движений'
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 Формальное завершение обработки не подтверждает полноту журнала.
@{
    Name = 'gate-snapshot-version-incomplete-log'
    Text = 'первый прогон без комплекта с ошибкой записи журнала не становится эталоном'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
            selfcheck = @(@{ status = 'done'; tasks = (New-ExchangeTasks 'Количество=1'); writeErrors = 1 })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка' 'WARN'
        Check ((Get-Step $r 'Самопроверка').detail -match 'журнал записан не полностью') 'нет причины неполноты'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
        Check ($LASTEXITCODE -ne 0) 'неполный журнал принят вручную'
        foreach ($kind in @('norm', 'info', 'last', 'snapshots', 'exchange')) {
            Check (-not (Test-Path -LiteralPath (Join-Path $root ("selfcheck.{0}.txt" -f $kind)))) ("неполный журнал принят в {0}" -f $kind)
        }
    }
}
# ** Хлебников С.Ю. 20261223 конец

# ** Хлебников С.Ю. 20261223 Незакрытый снимок и подмена сохранённого набора обменов.
@{
    Name = 'gate-snapshot-version-open'
    Text = 'части журнала в наличии, но последний снимок оборван'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $before = New-ExchangeTasks 'Количество=1'
        $after = New-ExchangeTasks 'Количество=2'
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
            selfcheck = @(@{ tasks = $before }, @{ tasks = $after; fingerprint = 'после'; openSnap = $true })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка после загрузки' 'WARN'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
        Check ($LASTEXITCODE -ne 0) 'незакрытый блок принят вручную'
        $snap = Join-Path $sb 'baseline\erp_temp_test\selfcheck.snapshots.txt'
        Check ([IO.File]::ReadAllText($snap, $utf8).Contains('Количество=1')) 'потерян прежний снимок'
    }
}
@{
    Name = 'gate-snapshot-version-incomplete-before'
    Text = 'повреждённый журнал до загрузки нельзя принять даже при успешной проверке после'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $tasks = New-ExchangeTasks 'Количество=1'
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
            selfcheck = @(@{ tasks = $tasks; writeErrors = 1 }, @{ tasks = $tasks; fingerprint = 'после' })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка до загрузки' 'WARN'
        Check ((Get-Step $r 'Самопроверка до загрузки').detail -match 'журнал записан не полностью') 'нет причины неполноты'
        $root = Join-Path $sb 'baseline\erp_temp_test'
        $file = Join-Path $root 'selfcheck.info.txt'
        Check (-not (Test-Path -LiteralPath $file)) 'принято автоматически при неполном замере до загрузки'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
        Check (-not (Test-Path -LiteralPath $file)) 'неполный журнал до загрузки позволил записать эталон вручную'
        Check ($LASTEXITCODE -ne 0) 'разрешено принятие при неполном журнале до загрузки'
    }
}
@{
    Name = 'gate-snapshot-version-incomplete-exchange'
    Text = 'остаток списка объектов из неполного журнала не должен ограничивать повторную проверку'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $tasks = New-ExchangeResultTasks 'ok'
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
            selfcheck = @(@{ tasks = $tasks; writeErrors = 1 }, @{ tasks = $tasks; fingerprint = 'после' })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка до загрузки' 'WARN'
        Check (Test-Path -LiteralPath (Join-Path $r.RunDir 'selfcheck-before.exchange.txt')) 'не воспроизведено частичное чтение списка'
        Check (-not (Test-Path -LiteralPath (Join-Path $r.RunDir 'exchange-set.txt'))) 'частичный список передан на повторную выгрузку'
        Check ((Get-Calls $r @('selfcheck')).Count -eq 1) 'при недостоверном списке начат повтор'
        Check ((Get-Calls $r @('selfcheck', 'exch=')).Count -eq 0) 'ограничение выборки применено в 1С'
    }
}
foreach ($scope in @('empty', 'legacy')) {
    @{
        Name = "gate-snapshot-version-accept-$scope"
        Text = 'при подтверждённо пустой выборке новая контрольная сумма не должна удостоверять старые файлы'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $root = Join-Path $sb 'baseline\erp_temp_test'
            $tasks = New-ExchangeResultTasks 'ok'
            $tasks[1].snapshots[('обмен|Бухгалтерия|Документ.СписаниеДС|' + $exchangeUid)] = 'Количество=1'
            $first = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ tasks = $tasks; fingerprint = 'исходный' })
            }
            Check-Common $first
            Check-Verdict $first 'GREEN' 0
            Reset-FakeState $sb
            $tasks[1].snapshots = @{}
            $tasks[1].lines = @('[ВНИМАНИЕ] Пустая выборка для проверки')
            $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ tasks = $tasks; fingerprint = 'новый' })
            }
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            foreach ($kind in @('snapshots','exchange')) {
                Check (Test-Path -LiteralPath (Join-Path $root "selfcheck.$kind.txt")) 'отсутствует исходный эталон'
                Check (-not (Test-Path -LiteralPath (Join-Path $r.RunDir "selfcheck-after.$kind.txt"))) 'выборка должна быть пустой'
            }
            if ($Name.EndsWith('-legacy')) {
                $resume = Join-Path $r.RunDir 'resume.json'
                $state = [IO.File]::ReadAllText($resume, $utf8) | ConvertFrom-Json
                $state.version = 1
                foreach ($key in @('beforeStamp', 'afterStamp', 'fullBefore', 'beforeComplete', 'referenceStamp')) { $state.PSObject.Properties.Remove($key) }
                [IO.File]::WriteAllText($resume, (ConvertTo-Json $state -Depth 10), $utf8Bom)
                $verdictPath = Join-Path $r.RunDir 'verdict.json'
                $oldVerdict = [IO.File]::ReadAllText($verdictPath, $utf8) | ConvertFrom-Json
                $oldVerdict.PSObject.Properties.Remove('sampleStamps')
                [IO.File]::WriteAllText($verdictPath, (ConvertTo-Json $oldVerdict -Depth 10), $utf8Bom)
            }
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
            Check ($LASTEXITCODE -eq 0) 'отказ в принятии целого журнала'
            if ($Name.EndsWith('-legacy')) {
                $info = [IO.File]::ReadAllText((Join-Path $root 'selfcheck.info.txt'), $utf8)
                Check (-not $info.Contains('sampleStamp=')) 'неподтверждённое сочетание старых файлов получило контрольную сумму'
                return
            }
            foreach ($kind in @('snapshots','exchange')) {
                Check (-not (Test-Path -LiteralPath (Join-Path $root "selfcheck.$kind.txt"))) ("в новый эталон попал старый файл {0}" -f $kind)
            }
        }
    }
}
@{
    Name = 'gate-snapshot-version-accept-checks'
    Text = 'принятие журналов конфигуратора отдельно от самопроверки не скрывает возврат ошибки'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        [void][IO.Directory]::CreateDirectory($root)
        $knownError = '[ОШИБКА] ' + $errorTasks[1].key + ' :: ' + $errorTasks[1].lines[0].Substring('[ОШИБКА] '.Length)
        [IO.File]::WriteAllLines((Join-Path $root 'selfcheck.norm.txt'), [string[]]@($knownError), $utf8Bom)
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
            canary = @(@{ status = 'fail' })
        }
        Check-Common $r
        Check-Verdict $r 'RED' 1
        Check-Step $r 'Канареечный вход' 'FAIL'
        Check (-not (Test-Path -LiteralPath (Join-Path $r.RunDir 'selfcheck-after.norm.txt'))) 'после отказа входа замера быть не должно'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
        Check ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $r.RunDir 'accepted.txt'))) 'остальные проверки не приняты'
        Reset-FakeState $sb
        $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -OnNotGreen Keep' -Fake @{
            selfcheck = @(@{ tasks = $errorTasks; fingerprint = 'повтор' })
        } -Answers @(@{ Kind = 'confirm'; Header = 'Проверить базу не с чем'; Yes = $true })
        Check-Common $repeat
        Check-Verdict $repeat 'RED' 1
        Check-Step $repeat 'Самопроверка после загрузки' 'FAIL'
        Check ((Get-Step $repeat 'Самопроверка после загрузки').detail -match 'новых ошибок: 1') 'возврат ошибки скрыт после принятия других проверок'
    }
}
@{
    Name = 'gate-snapshot-version-incomplete-block'
    Text = 'обрыв второго блока обмена не разрешает повторную выгрузку по первому объекту'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $tasks = New-ExchangeResultTasks 'ok'
        $tasks[1].snapshots['выгрузка|Бухгалтерия|Документ.СписаниеДС|bbbbbbbb-1111-2222-3333-444444444444'] = 'ok'
        $file = Join-Path $sb 'run.ps1'
        $code = [IO.File]::ReadAllText($file, $utf8)
        $where = $code.IndexOf('# Журнал и записи собираются из частей всех сеансов.')
        Check ($where -ge 0) 'не найдено место итогового чтения журнала'
        $alter = 'if ($Label -eq "before") { $last = @(Get-SelfCheckPieceFiles $sessions[0].Dir)[-1]; $text = [IO.File]::ReadAllText($last.FullName); [IO.File]::WriteAllText($last.FullName, $text.Substring(0,$text.LastIndexOf("@@snap-end")), $Utf8Bom) }'
        [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
        $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
            selfcheck = @(@{ tasks = $tasks }, @{ tasks = $tasks; fingerprint = 'после' })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка до загрузки' 'WARN'
        Check (Test-Path -LiteralPath (Join-Path $r.RunDir 'selfcheck-before.exchange.txt')) 'не сохранился первый блок'
        Check (-not (Test-Path -LiteralPath (Join-Path $r.RunDir 'exchange-set.txt'))) 'обрыв блока не помешал подготовке набора'
        Check ((Get-Calls $r @('selfcheck')).Count -eq 1) 'выполнялась повторная выгрузка по остатку списка'
    }
}
foreach ($fault in @('truncated','missingcounts')) {
    @{
        Name = "gate-snapshot-version-$fault"
        Text = 'часть журнала с сохранённым маркером, но пропавшей ошибкой не даёт подтвердить успех'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $file = Join-Path $sb 'run.ps1'
            $code = [IO.File]::ReadAllText($file, $utf8)
            $where = $code.IndexOf('# Журнал и записи собираются из частей всех сеансов.')
            Check ($where -ge 0) 'не найдено место итогового чтения журнала'
            $alter = '$last = @(Get-SelfCheckPieceFiles $sessions[0].Dir)[-1]; [IO.File]::WriteAllText($last.FullName, "@@journal", $Utf8Bom)'
            if ($Name.EndsWith('-missingcounts')) {
                $alter += '; $sessions[0].Result.Remove("errors")'
            }
            [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
            $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ tasks = $errorTasks })
            }
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            Check-Step $r 'Самопроверка' 'WARN'
            Check ((Get-Step $r 'Самопроверка').detail -match 'журнал записан не полностью') 'нет причины неполноты'
            $info = Join-Path $sb 'baseline\erp_temp_test\selfcheck.info.txt'
            Check (-not (Test-Path -LiteralPath $info)) 'потеря ошибки не помешала автоматической записи'
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
            Check ($LASTEXITCODE -ne 0 -and -not (Test-Path -LiteralPath $info)) 'потеря ошибки не помешала ручной записи'
        }
    }
    }
    @{
        Name = 'gate-snapshot-version-piece'
        Text = 'часть журнала без маркера не даёт принять неполный результат при совпадении числа файлов'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $file = Join-Path $sb 'run.ps1'
            $code = [IO.File]::ReadAllText($file, $utf8)
            $where = $code.IndexOf('# Журнал и записи собираются из частей всех сеансов.')
            Check ($where -ge 0) 'не найдено место итогового чтения журнала'
            $alter = '$last = @(Get-SelfCheckPieceFiles $sessions[0].Dir)[-1]; [IO.File]::WriteAllText($last.FullName, "@@n=1", $Utf8Bom)'
            [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
            $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ tasks = (New-ExchangeTasks 'Количество=1') })
            }
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            Check-Step $r 'Самопроверка' 'WARN'
            Check ((Get-Step $r 'Самопроверка').detail -match 'журнал записан не полностью') 'нет причины неполноты'
            $info = Join-Path $sb 'baseline\erp_temp_test\selfcheck.info.txt'
            Check (-not (Test-Path -LiteralPath $info)) 'неполный журнал принят автоматически'
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
            Check ($LASTEXITCODE -ne 0 -and -not (Test-Path -LiteralPath $info)) 'неполный журнал принят вручную'
        }
}
@{
    Name = 'gate-snapshot-version-asis-continue'
    Text = 'принятие самопроверки без комплекта не разрешает пропустить возврат изменённого объекта'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        [void][IO.Directory]::CreateDirectory($root)
        $ref = Join-Path $root 'selfcheck.snapshots.txt'
        [IO.File]::WriteAllLines((Join-Path $root 'selfcheck.norm.txt'), [string[]]@('[ОК] эталон'), $utf8Bom)
        [IO.File]::WriteAllLines($ref, [string[]]@('@@snap движения|А|11111111-2222-3333-4444-555555555555|v=0000000000000001', '|Количество=1', '@@snap-end', '@@snap движения|Б|22222222-2222-3333-4444-555555555555|v=0000000000000001', '|Количество=1', '@@snap-end'), $utf8Bom)
        $tasks = New-ExchangeTasks ''
        $tasks[1].snapshots = @{ 'движения|Б|22222222-2222-3333-4444-555555555555|v=0000000000000002' = 'Количество=2' }
        $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
            selfcheck = @(@{ tasks = $tasks; fingerprint = 'после' })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
        Check ($LASTEXITCODE -eq 0) 'проверенный результат не принят'
        Reset-FakeState $sb
        $tasks[1].snapshots['движения|А|11111111-2222-3333-4444-555555555555|v=0000000000000002'] = 'Количество=9'
        $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
            selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $tasks; fingerprint = 'новый' })
        }
        Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'новый полный прогон') 'без исходной копии разрешено продолжение после принятия'
        Check (-not [IO.File]::ReadAllText($ref, $utf8).Contains('Количество=9')) 'возврат изменённого объекта перезаписал эталон'
    }
}
@{
    Name = 'gate-snapshot-version-asis-written'
    Text = 'исчезновение снимков при сохранении не удостоверяет неполный эталон'
    Run = {
        param($Name)
        $sb = New-Sandbox $Name
        $root = Join-Path $sb 'baseline\erp_temp_test'
        $file = Join-Path $sb 'run.ps1'
        $code = [IO.File]::ReadAllText($file, $utf8)
        $where = $code.IndexOf('$info = @(', $code.IndexOf('function Save-SelfCheckReference'))
        Check ($where -ge 0) 'не найдено место сохранения сведений'
        $alter = 'Rename-Item -LiteralPath $selfCheckSnapshotsFile -NewName "lost.txt"'
        [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
        $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
            selfcheck = @(@{ tasks = (New-ExchangeTasks 'Количество=1'); fingerprint = 'после' })
        }
        Check-Common $r
        Check-Verdict $r 'YELLOW' 2
        Check-Step $r 'Самопроверка' 'WARN'
        Check (-not (Test-Path -LiteralPath (Join-Path $root 'selfcheck.last.txt'))) 'после утраты снимка остался отпечаток'
        $info = [IO.File]::ReadAllText((Join-Path $root 'selfcheck.info.txt'), $utf8)
        Check ($info.Contains('sampleStamp=' + $r.Verdict.sampleStamps.afterStamp)) 'повторно вычислена сумма уже неполного эталона'
    }
}
foreach ($point in @('before', 'after', 'return', 'version', 'compare', 'asis')) {
    @{
        Name = "gate-snapshot-version-stamp-$point"
        Text = 'Сравнение с полным замером при потере файла сразу после записи и при возврате объекта в выборку'
        Run = {
            param($Name)
            $sb = New-Sandbox $Name
            $root = Join-Path $sb 'baseline\erp_temp_test'
            [void][IO.Directory]::CreateDirectory($root)
            $ref = Join-Path $root 'selfcheck.snapshots.txt'
            [IO.File]::WriteAllLines((Join-Path $root 'selfcheck.norm.txt'), [string[]]@('[ОК] эталон'), $utf8Bom)
            [IO.File]::WriteAllLines($ref, [string[]]@('@@snap движения|А|11111111-2222-3333-4444-555555555555|v=0000000000000001', '|Количество=1', '@@snap-end'), $utf8Bom)
            $before = New-ExchangeTasks ''
            $before[1].snapshots = @{ 'движения|Б|22222222-2222-3333-4444-555555555555|v=0000000000000001' = 'Количество=1' }
            $after = New-ExchangeTasks ''
            $after[1].snapshots = @{ 'движения|Б|22222222-2222-3333-4444-555555555555|v=0000000000000002' = 'Количество=2' }
            $version = $Name.EndsWith('-version')
            $asIs = $Name.EndsWith('-asis')
            if ($version -or $Name.EndsWith('-return')) {
                # Другой общий объект даёт подтверждаемое замечание, объект Б виден только в полном «до».
                $before[1].snapshots['печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555'] = 'Строка=1'
                $after[1].snapshots = @{ 'движения|В|33333333-2222-3333-4444-555555555555' = 'Количество=1'; 'печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555' = 'Строка=2' }
            }
            else {
                $label = $Name.Split('-')[-1]
                $file = Join-Path $sb 'run.ps1'
                $code = [IO.File]::ReadAllText($file, $utf8)
                if ($label -in @('compare', 'asis')) {
                    $where = $code.IndexOf('$snapshotComparison = Compare-SelfCheckSnapshots -Current $after.Snapshots')
                    $alter = 'Rename-Item -LiteralPath $snapshotSource -NewName "lost.txt"'
                }
                else {
                    $where = $code.IndexOf('$' + $label + " = Invoke-SelfCheck -Label '$label'")
                    $where = $code.IndexOf([Environment]::NewLine, $where)
                    $alter = 'Rename-Item -LiteralPath (Join-Path $RunDir "selfcheck-' + $label + '.snapshots.txt") -NewName "lost.txt"'
                }
                Check ($where -ge 0) 'не найдено место имитации потери файла'
                [IO.File]::WriteAllText($file, $code.Insert($where, [Environment]::NewLine + $alter + [Environment]::NewLine), $utf8Bom)
            }
            if ($asIs) {
                $after[1].snapshots = @{ 'движения|А|11111111-2222-3333-4444-555555555555|v=0000000000000002' = 'Количество=2' }
                $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ tasks = $after; fingerprint = 'после' })
                }
            }
            else {
                $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -FreshBefore -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                    selfcheck = @(@{ tasks = $before }, @{ tasks = $after; fingerprint = 'после' })
                }
            }
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            if (-not $version -and -not $Name.EndsWith('-return')) {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
                Check ($LASTEXITCODE -ne 0) 'принят замер с потерянным файлом'
                if ($asIs) {
                    Check (-not (Test-Path -LiteralPath $ref)) 'изменённый снимок стал эталоном при утрате прежнего'
                    return
                }
                Check ((Test-Path -LiteralPath $ref) -and [IO.File]::ReadAllText($ref, $utf8).Contains('движения|А|11111111-2222-3333-4444-555555555555')) 'эталон изменился после потери файла'
                return
            }
            $back = New-ExchangeTasks ''
            $back[1].snapshots = @{ 'движения|Б|22222222-2222-3333-4444-555555555555|v=0000000000000002' = 'Количество=2'; 'печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555' = 'Строка=1' }
            if ($version) { $back[1].snapshots = @{ 'движения|А|11111111-2222-3333-4444-555555555555' = 'Количество=1'; 'печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555' = 'Строка=1' } }
            Reset-FakeState $sb
            $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $back; fingerprint = 'повтор' })
            }
            Check-Common $repeat
            Check-Verdict $repeat 'YELLOW' 2
            Check-Step $repeat 'Самопроверка после загрузки' 'WARN'
            if ($version) {
                $saved = @(Get-ChildItem -LiteralPath $root -File | Sort-Object Name | ForEach-Object { $_.Name + (Get-FileHash -LiteralPath $_.FullName).Hash })
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $repeat.RunDir *> $null
                Check ($LASTEXITCODE -ne 0) 'после продолжения принят снимок без версии из первого замера'
                $actual = @(Get-ChildItem -LiteralPath $root -File | Sort-Object Name | ForEach-Object { $_.Name + (Get-FileHash -LiteralPath $_.FullName).Hash })
                Check (($actual -join '|') -ceq ($saved -join '|')) 'при потере версии файлы эталона изменились'
                return
            }
            Check ([IO.File]::ReadAllText($ref, $utf8).Contains('движения|А|11111111-2222-3333-4444-555555555555')) 'возврат изменённого объекта затёр исходный снимок'
            $diff = Join-Path $repeat.RunDir 'selfcheck-after.snapshots.diff.txt'
            Check ((Test-Path -LiteralPath $diff) -and [IO.File]::ReadAllText($diff, $utf8).Contains('движения|Б|22222222-2222-3333-4444-555555555555') -and
                -not [IO.File]::ReadAllText($diff, $utf8).Contains('печать|Образец|Команда|Макет|eeeeeeee-2222-3333-4444-555555555555')) 'нет точной разницы по вернувшемуся объекту'
        }
    }
}

foreach ($fault in @('altered', 'missing', 'keys', 'lostkind', 'wrongkind', 'current', 'snapshot', 'lostsnap', 'lostset', 'lostnorm', 'asis', 'beforecopy', 'acceptedlost', 'emptymarker', 'lostmarker', 'beforestop', 'fullstop', 'sameerror', 'acceptedupdate', 'acceptedgone')) {
    @{
        Name = "gate-snapshot-version-cached-$fault"
        Text = 'защита исходного набора обменов в продолжении проверки по сохранённому отпечатку'
        Run = {
            param($Name)
            $gone = $Name.EndsWith('-acceptedgone')
            $update = $Name.EndsWith('-acceptedupdate') -or $gone
            $sb = if ($update) { New-Sandbox $Name -Config $unitConfig } else { New-Sandbox $Name }
            $root = Join-Path $sb 'baseline\erp_temp_test'
            $before = New-ExchangeResultTasks 'ok'
            $after = New-ExchangeResultTasks 'ok'
            $key = 'обмен|Бухгалтерия|Документ.СписаниеДС|' + $exchangeUid
            $before[1].snapshots[$key] = 'Количество=1'
            $after[1].snapshots[$key] = 'Количество=2'
            $fake = @{ selfcheck = @(@{ tasks = $before; fingerprint = 'sample' }) }
            if ($update) { $fake.unittests = @($unitAllOk) }
            $init = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake $fake
            Check-Common $init
            Check-Verdict $init 'GREEN' 0
            Reset-FakeState $sb
            if ($Name.EndsWith('-sameerror')) {
                $file = Join-Path $sb 'run.ps1'
                $code = [IO.File]::ReadAllText($file, $utf8)
                $where = $code.IndexOf('# Журнал и записи собираются из частей всех сеансов.')
                Check ($where -ge 0) 'не найдено место сверки сведений о записи'
                $alter = 'if ($state -eq "same") { $sessions[0].Result["writeerrors"] = "1" }'
                [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
                $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                    selfcheck = @(@{ fingerprint = 'sample' }, @{ tasks = $before; fingerprint = 'после' })
                }
                Check-Common $r
                Check-Verdict $r 'YELLOW' 2
                Check-Step $r 'Самопроверка до загрузки' 'WARN'
                Check ([IO.File]::ReadAllText((Join-Path $root 'selfcheck.info.txt'), $utf8).Contains($init.Verdict.runId)) 'эталон изменился после ошибки записи'
                return
            }
            if ($Name.EndsWith('-beforestop') -or $Name.EndsWith('-fullstop')) {
                $file = Join-Path $sb 'run.ps1'
                $code = [IO.File]::ReadAllText($file, $utf8)
                $hook = "Set-PhaseState 'before' 'done'"
                Check ($code.Contains($hook)) 'не найдено завершение замера'
                [IO.File]::WriteAllText($file, $code.Replace($hook, $hook + '; exit 3'), $utf8Bom)
                $full = $Name.EndsWith('-fullstop')
                $case = @{ fingerprint = 'sample' }
                if ($full) {
                    # Старый эталон содержит первый объект, а в новом замере только второй.
                    Rename-Item -LiteralPath (Join-Path $root 'selfcheck.info.txt') -NewName 'legacy.txt'
                    $other = New-ExchangeResultTasks 'ok'
                    $other[1].snapshots = @{ $key.Replace($exchangeUid, 'bbbbbbbb-1111-2222-3333-444444444444') = 'Количество=1' }
                    $case = @{ tasks = $other; fingerprint = 'новый' }
                }
                $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                    selfcheck = @($case)
                }
                Check ($r.ExitCode -eq 3) 'не воспроизведена остановка до сохранения копии'
                [IO.File]::WriteAllText($file, $code, $utf8Bom)
                Reset-FakeState $sb
                if ($full) {
                    Rename-Item -LiteralPath (Join-Path $root 'selfcheck.snapshots.txt') -NewName 'lost.txt'
                    $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -OnNotGreen Keep' -Fake @{
                        selfcheck = @(@{ tasks = $after; fingerprint = 'после' })
                    }
                    Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'копия эталона') 'продолжен полный замер без исходной копии'
                    Check ((Get-Calls $repeat @('/LoadCfg')).Count -eq 0) 'загрузка началась без сохранённого источника'
                    Check (-not (Test-Path -LiteralPath (Join-Path $root 'selfcheck.snapshots.txt'))) 'утраченный эталон перезаписан'
                    return
                }
                $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ fingerprint = 'sample' }, @{ tasks = $before; fingerprint = 'после' })
                }
                Check-Common $repeat
                Check-Verdict $repeat 'GREEN' 0
                Check ($repeat.Verdict.resume.start -eq 'before') 'ожидалась повторная проверка отпечатка'
                return
            }
            if ($Name.EndsWith('marker')) {
                $file = Join-Path $sb 'run.ps1'
                $code = [IO.File]::ReadAllText($file, $utf8)
                $where = $code.IndexOf('# Журнал и записи собираются из частей всех сеансов.')
                Check ($where -ge 0) 'не найдено место итогового чтения журнала'
                $alter = '$last = @(Get-SelfCheckPieceFiles $sessions[0].Dir)[-1]; $text = [IO.File]::ReadAllText($last.FullName); '
                if ($Name.EndsWith('-lostmarker')) { $alter += '$text = $text.Replace("@@snapshots","")' }
                else { $alter += '$text = $text.Substring(0,$text.IndexOf("@@snap "))' }
                $alter += '; [IO.File]::WriteAllText($last.FullName, $text, $Utf8Bom)'
                [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
                $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ tasks = $after; fingerprint = 'после' })
                }
                Check-Common $r
                Check-Verdict $r 'YELLOW' 2
                Check-Step $r 'Самопроверка' 'WARN'
                $saved = Join-Path $root 'selfcheck.snapshots.txt'
                Check ((Test-Path -LiteralPath $saved) -and [IO.File]::ReadAllText($saved, $utf8).Contains('Количество=1')) 'неполный блок стёр прежний снимок'
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
                Check ($LASTEXITCODE -ne 0) 'принят неполный набор после повреждения маркера'
                Check ((Test-Path -LiteralPath $saved) -and [IO.File]::ReadAllText($saved, $utf8).Contains('Количество=1')) 'ручная команда заменила прежний снимок'
                return
            }
            if ($Name.EndsWith('-asis')) {
                $saved = Join-Path $root 'selfcheck.snapshots.txt'
                Rename-Item -LiteralPath $saved -NewName 'sample-missing.txt'
                $r = Invoke-Script -Sandbox $sb -Arguments '-OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ tasks = $after; fingerprint = 'после' })
                }
                Check-Common $r
                Check-Verdict $r 'YELLOW' 2
                Check-Step $r 'Самопроверка' 'WARN'
                Check (-not (Test-Path -LiteralPath $saved)) 'потерянный снимок заменён без исходных данных'
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir *> $null
                Check ($LASTEXITCODE -ne 0 -and -not (Test-Path -LiteralPath $saved)) 'после утраты эталона принят несопоставимый замер'
                return
            }
            if ($Name -match '-lost(snap|set|norm)$') {
                $kind = if ($Name.EndsWith('snap')) { 'snapshots' } elseif ($Name.EndsWith('set')) { 'exchange' } else { 'norm' }
                Rename-Item -LiteralPath (Join-Path $root ("selfcheck.{0}.txt" -f $kind)) -NewName 'sample-missing.txt'
                $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                    selfcheck = @(@{ tasks = $before; fingerprint = 'sample' }, @{ tasks = $after; fingerprint = 'после' })
                }
                Check-Common $r
                Check-Verdict $r 'YELLOW' 2
                Check ((Get-Step $r 'Самопроверка до загрузки').detail -notmatch 'не запускалась') 'пропущен замер при неполном составе эталона'
                $set = Join-Path $r.RunDir 'exchange-set.txt'
                Check ((Test-Path -LiteralPath $set) -and [IO.File]::ReadAllText($set, $utf8).Contains($exchangeUid)) 'исходный набор обменов утрачен'
                Check (-not (Test-Path -LiteralPath (Join-Path $root ("selfcheck.{0}.txt" -f $kind)))) 'потерянный файл эталона автоматически заменён'
                return
            }
            if ($Name.EndsWith('-beforecopy')) {
                $file = Join-Path $sb 'run.ps1'
                $code = [IO.File]::ReadAllText($file, $utf8)
                $where = $code.IndexOf('New-Item -ItemType Directory -Path $referenceSnapshotDir')
                Check ($where -ge 0) 'не найдено место копирования эталона'
                $alter = '[IO.File]::WriteAllText($selfCheckExchangeFile, [IO.File]::ReadAllText($selfCheckExchangeFile).Replace("' + $exchangeUid + '", "bbbbbbbb-1111-2222-3333-444444444444"), $Utf8Bom)'
                [IO.File]::WriteAllText($file, $code.Insert($where, $alter + [Environment]::NewLine), $utf8Bom)
                $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake @{
                    selfcheck = @(@{ fingerprint = 'sample' }, @{ tasks = $after; fingerprint = 'после' })
                }
                Check ($r.ExitCode -ne 0 -and ($r.Output -join ' ') -match 'исходный эталон') 'нет причины остановки до загрузки'
                Check ((Get-Calls $r @('selfcheck')).Count -eq 1) 'после подмены началась повторная проверка'
                Check ((Get-Calls $r @('selfcheck', 'exch=')).Count -eq 0) 'подменённый перечень передан на повторную выгрузку'
                Check ((Get-Calls $r @('/LoadCfg')).Count -eq 0) 'выполнена загрузка при подмене'
                return
            }
            if ($Name -match '-(current|snapshot)$') {
                # Меняем действующий файл в песочнице сразу после сохранения копии эталона.
                $file = Join-Path $sb 'run.ps1'
                $code = [IO.File]::ReadAllText($file, $utf8)
                $hook = '$script:RunState.referenceStamp = $copyStamp'
                $where = $code.IndexOf($hook)
                Check ($where -ge 0) 'не найдено место сохранения копии'
                $where = $code.IndexOf([Environment]::NewLine, $where)
                $alter = '[IO.File]::WriteAllText($selfCheckExchangeFile, [IO.File]::ReadAllText($selfCheckExchangeFile).Replace("' + $exchangeUid + '", "bbbbbbbb-1111-2222-3333-444444444444"), $Utf8Bom)'
                if ($Name.EndsWith('-snapshot')) {
                    $alter = '[IO.File]::WriteAllText($selfCheckSnapshotsFile, [IO.File]::ReadAllText($selfCheckSnapshotsFile).Replace("Количество=1", "Количество=2"), $Utf8Bom)'
                    $alter += [Environment]::NewLine + '[IO.File]::WriteAllText($selfCheckReferenceFile, "подмена", $Utf8Bom)'
                }
                [IO.File]::WriteAllText($file, $code.Insert($where, [Environment]::NewLine + $alter), $utf8Bom)
            }
            $fake.selfcheck = @(@{ fingerprint = 'sample' }, @{ tasks = $after; fingerprint = 'после' })
            $r = Invoke-Script -Sandbox $sb -Arguments ('-Kit "{0}" -OnNotGreen Keep' -f (Add-InboxFile $sb $cfeName)) -Fake $fake
            Check-Common $r
            Check-Verdict $r 'YELLOW' 2
            Check ((Get-Step $r 'Самопроверка до загрузки').detail -match 'не запускалась') 'прежний отпечаток не был использован'
            if ($Name -match '-(missing|acceptedlost|acceptedupdate|acceptedgone)$') {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb 'run.ps1') -AcceptBaseline $r.RunDir | Out-Null
                Check ($LASTEXITCODE -eq 0) 'корректный результат не принят'
            }
            if ($update) {
                if ($gone) {
                    Rename-Item -LiteralPath (Join-Path $r.RunDir 'accepted.txt') -NewName 'lost.txt'
                    $after = $before
                }
                else { Rename-Item -LiteralPath (Join-Path $root 'selfcheck.info.txt') -NewName 'lost.txt' }
                Reset-FakeState $sb
                $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
                    selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $after; fingerprint = 'повтор' })
                    unittests = @($unitAllOk)
                }
                Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'новый полный прогон') 'при потере одной из отметок продолжение разрешено'
                Check ((Get-Calls $repeat @('selfcheck')).Count -eq 0) 'при потере отметки начат повтор'
                Check ([IO.File]::ReadAllText((Join-Path $root 'selfcheck.snapshots.txt'), $utf8).Contains('Количество=2')) 'утрачено принятое значение'
                return
            }
            $stored = Join-Path $root 'selfcheck.exchange.txt'
            $known = [IO.File]::ReadAllText($stored, $utf8)
            $copy = Join-Path $r.RunDir 'before-selfcheck\selfcheck.exchange.txt'
            if ($Name.EndsWith('-snapshot')) {
                Check ([IO.File]::ReadAllText((Join-Path $r.RunDir 'reference\selfcheck.norm.txt'), $utf8) -ceq [IO.File]::ReadAllText((Join-Path $r.RunDir 'before-selfcheck\selfcheck.norm.txt'), $utf8)) 'изменённый текущий журнал стал точкой сравнения'
                Check ([IO.File]::ReadAllText((Join-Path $r.RunDir 'reference\selfcheck.snapshots.txt'), $utf8).Contains('Количество=1')) 'изменённый текущий снимок замаскировал расхождение'
                return
            }
            if ($Name.EndsWith('-current')) {
                $exch = [IO.File]::ReadAllText((Join-Path $r.RunDir 'exchange-set.txt'), $utf8)
                Check ($known.Contains('bbbbbbbb-1111-2222-3333-444444444444')) 'изменение действующего файла не воспроизведено'
                Check ($exch.Contains($exchangeUid) -and -not $exch.Contains('bbbbbbbb-1111-2222-3333-444444444444')) 'список обменов получен из изменённого файла'
                return
            }
            if ($Name.EndsWith('-acceptedlost')) {
                Rename-Item -LiteralPath (Join-Path $root 'selfcheck.snapshots.txt') -NewName 'sample-missing.txt'
                $after = $before
            }
            elseif ($Name.EndsWith('kind')) {
                $resume = Join-Path $r.RunDir 'resume.json'
                $state = [IO.File]::ReadAllText($resume, $utf8) | ConvertFrom-Json
                Check ($state.exchangeBefore -eq 'baseline') 'ожидалась копия эталона'
                if ($Name.EndsWith('-lostkind')) { $state.PSObject.Properties.Remove('exchangeBefore') }
                else { $state.exchangeBefore = 'run' }
                [IO.File]::WriteAllText($resume, (ConvertTo-Json $state -Depth 10), $utf8Bom)
                $after = $before
            }
            elseif ($Name.EndsWith('-missing')) {
                Rename-Item -LiteralPath $copy -NewName 'sample-missing.txt'
            }
            else {
                if ($Name.EndsWith('-keys')) { $copy = Join-Path $r.RunDir 'before-selfcheck\selfcheck.snapshots.txt' }
                [IO.File]::WriteAllText($copy, [IO.File]::ReadAllText($copy, $utf8).Replace($exchangeUid, 'bbbbbbbb-1111-2222-3333-444444444444'), $utf8Bom)
            }
            Reset-FakeState $sb
            $repeat = Invoke-Script -Sandbox $sb -Arguments '-Resume last -FromStep selfcheck -OnNotGreen Keep' -Fake @{
                selfcheck = @(@{ fingerprint = 'проверка' }, @{ tasks = $after; fingerprint = 'повтор' })
            }
            if ($Name.EndsWith('-acceptedlost')) {
                Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'новый полный прогон') ("нет отказа после потери принятого эталона, код {0}" -f $repeat.ExitCode)
                Check (-not (Test-Path -LiteralPath (Join-Path $root 'selfcheck.snapshots.txt'))) 'исходный снимок восстановлен вместо принятого'
                Check ((Get-Calls $repeat @('selfcheck')).Count -eq 0) 'повтор начат при потере принятого эталона'
                return
            }
            Check ($repeat.ExitCode -ne 0 -and ($repeat.Output -join ' ') -match 'сведения полного замера') ("использована повреждённая копия исходного набора, код {0}" -f $repeat.ExitCode)
            Check ((Get-Calls $repeat @('selfcheck', 'exch=')).Count -eq 0) 'повреждённый набор обменов передан в проверку'
            Check ([IO.File]::ReadAllText($stored, $utf8) -ceq $known) 'утрачены исходные данные обмена'
        }
    }
}
# ** Хлебников С.Ю. 20261223 конец
