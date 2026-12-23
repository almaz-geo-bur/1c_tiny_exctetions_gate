#requires -Version 5.1

@(
    @{
        Name = 'deploy-compare-processings-match'
        Text = 'однозначные действующие карточки с разными ссылками сопоставляются, архивные Отключена не мешают, а пропущенные видны полностью'
        Run = {
            param($Name)
            $module = New-ContractDeployModule
            & $module {
                function Write-Line { param($Text, $Color) }
                function Write-RunLog { param($Text) }
                $vendorProcessings = @()
                $retainedVendorProcessings = @{}

                $refA = '10000000-0000-0000-0000-000000000001'
                $refB = '20000000-0000-0000-0000-000000000002'
                $refArchTemp = '10000000-0000-0000-0000-000000000099'
                $refArchProd = '20000000-0000-0000-0000-000000000099'
                $refExtraActive = '20000000-0000-0000-0000-000000000003'

                # 1. 1 действующая в temp (1.10.0, refA) vs 1 действующая в prod (1.9.6, refB), разные хеши.
                $t1 = [pscustomobject]@{ ObjName='Обработка1'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.10.0'; Title='Обработка 1'; File='Обработка1.epf'; Hash='AA-11'; Use='Используется'; Deleted=$false }
                $p1 = [pscustomobject]@{ ObjName='Обработка1'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.9.6'; Title='Обработка 1'; File='Обработка1.epf'; Hash='BB-22'; Use='Используется'; Deleted=$false }
                $skipped1 = New-Object System.Collections.Generic.List[string]
                $res1 = Compare-Processings @{ Items = @($t1) } @{ Items = @($p1) } -Skipped $skipped1
                if ($res1.Count -ne 1) { throw ("кейс 1: ждали 1 элемент на обновление, получили {0}" -f $res1.Count) }
                if ($skipped1.Count -ne 0) { throw ("кейс 1: не ждали пропусков, получили {0}" -f $skipped1.Count) }
                if ($res1[0].RefAtComparison -ne $refB) { throw ("кейс 1: целевой RefAtComparison должен быть {0}, получен {1}" -f $refB, $res1[0].RefAtComparison) }
                if ($res1[0].TempRef -ne $refA) { throw ("кейс 1: TempRef должен быть {0}, получен {1}" -f $refA, $res1[0].TempRef) }
                if ($res1[0].ExpectedTargetHash -ne 'bb22') { throw ("кейс 1: ExpectedTargetHash={0}, ждали bb22" -f $res1[0].ExpectedTargetHash) }
                if ($res1[0].Text -notmatch '1\.9\.6\s*→\s*1\.10\.0' -or $res1[0].Text -notmatch 'разные ссылки') {
                    throw ("кейс 1: неверное описание '{0}'" -f $res1[0].Text)
                }

                # 2. 1 действующая в temp vs 1 действующая в prod с разными ссылками, но одинаковым хешем.
                $t2 = [pscustomobject]@{ ObjName='Обработка1'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.9.6'; Title='Обработка 1'; File='Обработка1.epf'; Hash='BB-22'; Use='Используется'; Deleted=$false }
                $skipped2 = New-Object System.Collections.Generic.List[string]
                $res2 = Compare-Processings @{ Items = @($t2) } @{ Items = @($p1) } -Skipped $skipped2
                if ($res2.Count -ne 0 -or $skipped2.Count -ne 0) {
                    throw ("кейс 2: одинаковый файл не должен обновляться или попадать в пропуски (res={0}, skip={1})" -f $res2.Count, $skipped2.Count)
                }

                # 3. Действующая + дубль Отключена в temp и prod (совпадающий активный Ref), другой хеш.
                $t3a = [pscustomobject]@{ ObjName='Обработка2'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='2.0'; Title='Обработка 2'; File='Обработка2.epf'; Hash='AA-20'; Use='Используется'; Deleted=$false }
                $t3d = [pscustomobject]@{ ObjName='Обработка2'; Ref=$refArchTemp; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.0'; Title='Архив'; File='Обработка2.epf'; Hash='AA-10'; Use='Отключена'; Deleted=$false }
                $p3a = [pscustomobject]@{ ObjName='Обработка2'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.9'; Title='Обработка 2'; File='Обработка2.epf'; Hash='BB-19'; Use='Используется'; Deleted=$false }
                $p3d = [pscustomobject]@{ ObjName='Обработка2'; Ref=$refArchProd; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.0'; Title='Архив'; File='Обработка2.epf'; Hash='CC-10'; Use='Отключена'; Deleted=$false }
                $skipped3 = New-Object System.Collections.Generic.List[string]
                $res3 = Compare-Processings @{ Items = @($t3a, $t3d) } @{ Items = @($p3a, $p3d) } -Skipped $skipped3
                if ($res3.Count -ne 1 -or $skipped3.Count -ne 0 -or $res3[0].RefAtComparison -ne $refA) {
                    throw ("кейс 3: архивные дубли Отключена помешали активной карточке (res={0}, skip={1})" -f $res3.Count, $skipped3.Count)
                }

                # 4. Действующая + Отключена в temp (active refA) vs 1 действующая в prod (refB), другой хеш.
                $t4a = [pscustomobject]@{ ObjName='Обработка3'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='3.1'; Title='Обработка 3'; File='Обработка3.epf'; Hash='AA-31'; Use='Используется'; Deleted=$false }
                $t4d = [pscustomobject]@{ ObjName='Обработка3'; Ref=$refArchTemp; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.0'; Title='Архив'; File='Обработка3.epf'; Hash='AA-10'; Use='Отключена'; Deleted=$false }
                $p4a = [pscustomobject]@{ ObjName='Обработка3'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='3.0'; Title='Обработка 3'; File='Обработка3.epf'; Hash='BB-30'; Use='Используется'; Deleted=$false }
                $skipped4 = New-Object System.Collections.Generic.List[string]
                $res4 = Compare-Processings @{ Items = @($t4a, $t4d) } @{ Items = @($p4a) } -Skipped $skipped4
                if ($res4.Count -ne 1 -or $skipped4.Count -ne 0 -or $res4[0].RefAtComparison -ne $refB -or $res4[0].TempRef -ne $refA) {
                    throw ("кейс 4: активная temp с архивным дублем не сопоставилась с единственной активной prod (res={0}, skip={1})" -f $res4.Count, $skipped4.Count)
                }

                # 5. 1 действующая в temp (refA) vs 1 Отключена в prod (refB) -> НЕ перезаписывать, оставить в пропущенных с деталями.
                $t5 = [pscustomobject]@{ ObjName='ОбработкаОткл'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='5.1'; Title='Откл тест'; File='ОбработкаОткл.epf'; Hash='AA-51'; Use='Используется'; Deleted=$false }
                $p5 = [pscustomobject]@{ ObjName='ОбработкаОткл'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='5.0'; Title='Откл тест'; File='ОбработкаОткл.epf'; Hash='BB-50'; Use='Отключена'; Deleted=$false }
                $skipped5 = New-Object System.Collections.Generic.List[string]
                $res5 = Compare-Processings @{ Items = @($t5) } @{ Items = @($p5) } -Skipped $skipped5
                if ($res5.Count -ne 0 -or $skipped5.Count -ne 1) {
                    throw ("кейс 5: карточка Отключена в prod должна оставаться в пропущенных (res={0}, skip={1})" -f $res5.Count, $skipped5.Count)
                }
                if ($skipped5[0] -notmatch 'ОбработкаОткл' -or $skipped5[0] -notmatch '5\.1' -or $skipped5[0] -notmatch '5\.0' -or $skipped5[0] -notmatch $refA -or $skipped5[0] -notmatch $refB) {
                    throw ("кейс 5: в строке пропуска не хватает имени, версий или ссылок: '{0}'" -f $skipped5[0])
                }

                # 5б. 1 действующая в temp (refA) vs 1 Отключена без пометки удаления в prod (refB) с тем же хешем файла -> не пропуск и не обновление.
                $t5b = [pscustomobject]@{ ObjName='ОбработкаОтклРавн'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='5.0'; Title='Откл равн'; File='ОбработкаОтклРавн.epf'; Hash='AA-50'; Use='Используется'; Deleted=$false }
                $p5b = [pscustomobject]@{ ObjName='ОбработкаОтклРавн'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='5.0'; Title='Откл равн'; File='ОбработкаОтклРавн.epf'; Hash='AA-50'; Use='Отключена'; Deleted=$false }
                $skipped5b = New-Object System.Collections.Generic.List[string]
                $res5b = Compare-Processings @{ Items = @($t5b) } @{ Items = @($p5b) } -Skipped $skipped5b
                if ($res5b.Count -ne 0 -or $skipped5b.Count -ne 0) {
                    throw ("кейс 5б: отключённая карточка в prod с тем же хешем не должна попадать в пропущенные (res={0}, skip={1})" -f $res5b.Count, $skipped5b.Count)
                }

                # 5в. Контроль: одинаковый хеш, но в prod карточка помечена на удаление -> остаётся в пропущенных.
                $p5c = [pscustomobject]@{ ObjName='ОбработкаОтклРавн'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='5.0'; Title='Откл равн'; File='ОбработкаОтклРавн.epf'; Hash='AA-50'; Use='Отключена'; Deleted=$true }
                $skipped5c = New-Object System.Collections.Generic.List[string]
                $res5c = Compare-Processings @{ Items = @($t5b) } @{ Items = @($p5c) } -Skipped $skipped5c
                if ($res5c.Count -ne 0 -or $skipped5c.Count -ne 1) {
                    throw ("кейс 5в: помеченная на удаление карточка в prod должна оставаться в пропущенных (res={0}, skip={1})" -f $res5c.Count, $skipped5c.Count)
                }

                # 5г. Контроль: пустые хеши в обеих базах при Отключена в prod -> остаётся в пропущенных.
                $t5d = [pscustomobject]@{ ObjName='ОбработкаПустХеш'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='5.0'; Title='Пустой хеш'; File='ОбработкаПустХеш.epf'; Hash=''; Use='Используется'; Deleted=$false }
                $p5d = [pscustomobject]@{ ObjName='ОбработкаПустХеш'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='5.0'; Title='Пустой хеш'; File='ОбработкаПустХеш.epf'; Hash=''; Use='Отключена'; Deleted=$false }
                $skipped5d = New-Object System.Collections.Generic.List[string]
                $res5d = Compare-Processings @{ Items = @($t5d) } @{ Items = @($p5d) } -Skipped $skipped5d
                if ($res5d.Count -ne 0 -or $skipped5d.Count -ne 1) {
                    throw ("кейс 5г: карточки с пустым хешем должны оставаться в пропущенных (res={0}, skip={1})" -f $res5d.Count, $skipped5d.Count)
                }

                # 6. 2 действующих дубля в prod -> остаётся в пропущенных с деталями.
                $p6a = [pscustomobject]@{ ObjName='ДубльАкт'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='6.0'; Title='Дубль 1'; File='ДубльАкт.epf'; Hash='BB-60'; Use='Используется'; Deleted=$false }
                $p6b = [pscustomobject]@{ ObjName='ДубльАкт'; Ref=$refExtraActive; FileUpdatedAt=''; CardUpdatedAt=''; Version='6.1'; Title='Дубль 2'; File='ДубльАкт.epf'; Hash='BB-61'; Use='Используется'; Deleted=$false }
                $t6 = [pscustomobject]@{ ObjName='ДубльАкт'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='6.2'; Title='Дубль'; File='ДубльАкт.epf'; Hash='AA-62'; Use='Используется'; Deleted=$false }
                $skipped6 = New-Object System.Collections.Generic.List[string]
                $res6 = Compare-Processings @{ Items = @($t6) } @{ Items = @($p6a, $p6b) } -Skipped $skipped6
                if ($res6.Count -ne 0 -or $skipped6.Count -lt 1) {
                    throw ("кейс 6: 2 действующих карточки в prod должны оставаться в пропущенных (res={0}, skip={1})" -f $res6.Count, $skipped6.Count)
                }
                if ($skipped6[0] -notmatch 'ДубльАкт' -or $skipped6[0] -notmatch '6\.2') {
                    throw ("кейс 6: в строке пропуска не хватает имени или версии: '{0}'" -f $skipped6[0])
                }

                # 6б. Совпадает Ref, но в prod у этой ссылки другое имя объекта, а карточек с именем из temp нет (StrictMode 2.0).
                $t6b = [pscustomobject]@{ ObjName='НовоеИмя'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='7.1'; Title='Новое имя'; File='НовоеИмя.epf'; Hash='AA-71'; Use='Используется'; Deleted=$false }
                $p6b_other = [pscustomobject]@{ ObjName='СтароеИмя'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='7.0'; Title='Старое имя'; File='СтароеИмя.epf'; Hash='BB-70'; Use='Используется'; Deleted=$false }
                $skipped6b = New-Object System.Collections.Generic.List[string]
                $res6b = Compare-Processings @{ Items = @($t6b) } @{ Items = @($p6b_other) } -Skipped $skipped6b
                if ($res6b.Count -ne 0 -or $skipped6b.Count -ne 1 -or $skipped6b[0] -notmatch 'СтароеИмя' -or $skipped6b[0] -notmatch '7\.1') {
                    throw ("кейс 6б: совпадение Ref с другим именем объекта должно попадать в пропущенные (res={0}, skip={1})" -f $res6b.Count, $skipped6b.Count)
                }

                # 6в. Смена вида (Дополнительный отчет -> Отчет): KindChanged=$true и явное предупреждение в Text.
                $t6v = [pscustomobject]@{ ObjName='СменаВида'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt=''; Version='2.0'; Title='Отчет'; File='СменаВида.erf'; Hash='AA-80'; Use='Используется'; Deleted=$false; Kind='Отчет' }
                $p6v = [pscustomobject]@{ ObjName='СменаВида'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.0'; Title='Отчет'; File='СменаВида.erf'; Hash='BB-80'; Use='Используется'; Deleted=$false; Kind='Дополнительный отчет' }
                $skipped6v = New-Object System.Collections.Generic.List[string]
                $res6v = Compare-Processings @{ Items = @($t6v) } @{ Items = @($p6v) } -Skipped $skipped6v
                if ($res6v.Count -ne 1 -or -not [bool]$res6v[0].KindChanged -or $res6v[0].ProdKind -ne 'Дополнительный отчет' -or $res6v[0].TempKind -ne 'Отчет') {
                    throw ("кейс 6в: не распознана смена вида (count={0}, kindChanged={1})" -f $res6v.Count, $(if ($res6v.Count -gt 0) { $res6v[0].KindChanged } else { 'none' }))
                }
                if ($res6v[0].Text -notmatch 'вид Дополнительный отчет → Отчет' -or $res6v[0].Text -notmatch 'создастся новая карточка') {
                    throw ("кейс 6в: в описании нет предупреждения о смене вида: '{0}'" -f $res6v[0].Text)
                }

                # 8а. Resolve-ActionProcessingCard при tempRef ($refA) в prod (1 активная $refB + 1 архивная Отключена) выбирает активную $refB.
                $script:TempBase = 'erp_temp_test'
                $script:ProdBase = 'erp_base'
                $p8a_act = [pscustomobject]@{ ObjName='Обработка1'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.9.6'; Title='Обработка 1'; File='Обработка1.epf'; Hash='BB-22'; Use='Используется'; Deleted=$false }
                $p8a_arch = [pscustomobject]@{ ObjName='Обработка1'; Ref=$refArchProd; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.0'; Title='Архив'; File='Обработка1.epf'; Hash='CC-10'; Use='Отключена'; Deleted=$false }
                $resolved8a = Resolve-ActionProcessingCard -Items @($p8a_act, $p8a_arch) -Name 'Обработка1' -Ref $refA
                if ($null -eq $resolved8a -or $resolved8a.Ref -ne $refB) {
                    throw ("кейс 8а: Resolve-ActionProcessingCard должен вернуть активную {0}, получили {1}" -f $refB, $(if ($resolved8a) { $resolved8a.Ref } else { 'null' }))
                }

                # Контроль: при 2 активных карточках по-прежнему бросает ошибку, а при точном попадании Ref в Отключена — отказывает.
                $p8a_act2 = [pscustomobject]@{ ObjName='Обработка1'; Ref=$refExtraActive; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.9.7'; Title='Обработка 1 дубль'; File='Обработка1.epf'; Hash='BB-23'; Use='Используется'; Deleted=$false }
                $threwTwo = $false
                try { $null = Resolve-ActionProcessingCard -Items @($p8a_act, $p8a_act2) -Name 'Обработка1' -Ref $refA } catch { $threwTwo = $true }
                if (-not $threwTwo) { throw 'кейс 8а контроль: при 2 активных карточках Resolve-ActionProcessingCard обязан падать' }

                $threwDisabled = $false
                try { $null = Resolve-ActionProcessingCard -Items @($p8a_act, $p8a_arch) -Name 'Обработка1' -Ref $refArchProd } catch { $threwDisabled = $true }
                if (-not $threwDisabled) { throw 'кейс 8а контроль: при явном Ref на Отключена Resolve-ActionProcessingCard обязан падать' }

                # 8б. Get-ActionProcessingProblems: kitProcessings с tempRef ($refA) находит запись с RefAtComparison=$refB и TempRef=$refA.
                $lastRun = [pscustomobject]@{ Name = '20261207-120000'; FullName = (Join-Path $env:TEMP 'gate-test-missing-run') }
                $verdict8b = [pscustomobject]@{
                    checkedState = [pscustomobject]@{
                        processingCards = [pscustomobject]@{
                            $refA = [pscustomobject]@{ name = 'Обработка1'; version = '1.10.0'; hash = 'AA-11' }
                        }
                    }
                    kitProcessings = @([pscustomobject]@{ objectName = 'Обработка1'; targetRef = $refA; newVersion = '1.10.0' })
                }
                $prodExp8b = @{ Items = @($p8a_act, $p8a_arch) }
                $tempExp8b = @{ Items = @($t1) }
                $probsPlanned = @(Get-ActionProcessingProblems -Verdict $verdict8b -ProdExport $prodExp8b -Planned @($res1[0]) -Candidates @($res1[0]) -TempExport $tempExp8b)
                if ($probsPlanned.Count -ne 0) {
                    throw ("кейс 8б: в Planned с TempRef не должно быть ошибок, получено: {0}" -f ($probsPlanned -join '; '))
                }
                $autoAdd = New-Object System.Collections.Generic.List[object]
                $probsAuto = @(Get-ActionProcessingProblems -Verdict $verdict8b -ProdExport $prodExp8b -Planned @() -Candidates @($res1[0]) -TempExport $tempExp8b -AddToSelection $autoAdd)
                if ($probsAuto.Count -ne 0 -or $autoAdd.Count -ne 1 -or $autoAdd[0].RefAtComparison -ne $refB) {
                    throw ("кейс 8б: AddToSelection должен добавить {0} без ошибок (probs={1}, add={2})" -f $refB, $probsAuto.Count, $autoAdd.Count)
                }

                # 9а-9д. Preselect через EventLogSince рабочей базы при пустом FileUpdatedAt в prod.
                $t9 = [pscustomobject]@{ ObjName='Обработка9'; Ref=$refA; FileUpdatedAt='2026-12-07T22:00:00'; CardUpdatedAt='2026-12-07T22:00:00'; Version='1.10.0'; Title='Обработка 9'; File='Обработка9.epf'; Hash='AA-90'; Use='Используется'; Deleted=$false }
                $p9a = [pscustomobject]@{ ObjName='Обработка9'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt=''; Version='1.9.6'; Title='Обработка 9'; File='Обработка9.epf'; Hash='BB-90'; Use='Используется'; Deleted=$false }
                $r9a = Compare-Processings @{ Items = @($t9) } @{ Items = @($p9a); EventLogSince = '2026-12-03T00:00:00' }
                if ($r9a.Count -ne 1 -or -not $r9a[0].Preselect) { throw 'кейс 9а: при temp.FileUpdatedAt > EventLogSince и чистом ЖР рабочей Preselect должен быть true' }

                $p9b = [pscustomobject]@{ ObjName='Обработка9'; Ref=$refB; FileUpdatedAt=''; CardUpdatedAt='2026-12-08T01:00:00'; Version='1.9.6'; Title='Обработка 9'; File='Обработка9.epf'; Hash='BB-90'; Use='Используется'; Deleted=$false }
                $r9b = Compare-Processings @{ Items = @($t9) } @{ Items = @($p9b); EventLogSince = '2026-12-03T00:00:00' }
                if ($r9b.Count -ne 1 -or $r9b[0].Preselect) { throw 'кейс 9б: при CardUpdatedAt в prod новее temp Preselect должен быть false' }

                $t9c = [pscustomobject]@{ ObjName='Обработка9'; Ref=$refA; FileUpdatedAt='2026-12-02T10:00:00'; CardUpdatedAt='2026-12-02T10:00:00'; Version='1.10.0'; Title='Обработка 9'; File='Обработка9.epf'; Hash='AA-90'; Use='Используется'; Deleted=$false }
                $r9c = Compare-Processings @{ Items = @($t9c) } @{ Items = @($p9a); EventLogSince = '2026-12-03T00:00:00' }
                if ($r9c.Count -ne 1 -or $r9c[0].Preselect) { throw 'кейс 9в: при temp.FileUpdatedAt старее EventLogSince Preselect должен быть false' }

                $r9d = Compare-Processings @{ Items = @($t9) } @{ Items = @($p9a); EventLogSince = '' }
                if ($r9d.Count -ne 1 -or $r9d[0].Preselect) { throw 'кейс 9г: без EventLogSince и FileUpdatedAt рабочей Preselect должен быть false' }

                $t9e = [pscustomobject]@{ ObjName='Обработка9'; Ref=$refA; FileUpdatedAt=''; CardUpdatedAt='2026-12-07T22:00:00'; Version='1.10.0'; Title='Обработка 9'; File='Обработка9.epf'; Hash='AA-90'; Use='Используется'; Deleted=$false }
                $r9e = Compare-Processings @{ Items = @($t9e) } @{ Items = @($p9a); EventLogSince = '2026-12-03T00:00:00' }
                if ($r9e.Count -ne 1 -or $r9e[0].Preselect) { throw 'кейс 9д: без подтверждённого FileUpdatedAt в temp Preselect должен быть false' }
            }

            # 7. Сквозной deploy.ps1 -StatusOnly с пропущенной обработкой: видна и в консоли, и в отчёте операции, и в «ЧТО ДАЛЬШЕ», и кат в TUI сразу раскрыт.
            $sb = New-ReportingDeploySandbox ($Name + '-status')
            $tOff = New-PrintProcessing '2.0' $printNew
            $tOff.objName = 'ПропущеннаяФорма'
            $tOff.title = 'Пропущенная форма'
            $tOff.ref = '30000000-0000-0000-0000-000000000001'
            $tOff.use = 'Используется'

            $pOff = New-PrintProcessing '1.5' $printOld
            $pOff.objName = 'ПропущеннаяФорма'
            $pOff.title = 'Пропущенная форма'
            $pOff.ref = '40000000-0000-0000-0000-000000000002'
            $pOff.use = 'Отключена'

            $com = New-ComState -TempProcessings @($tOff) -ProdProcessings @($pOff)
            $r = Invoke-Script -Sandbox $sb -Script 'deploy.ps1' -Arguments '-StatusOnly' -Com $com
            Check ($r.ExitCode -eq 0 -and -not $r.TimedOut) ("deploy -StatusOnly завершился с кодом {0}" -f $r.ExitCode)
            $outText = $r.Output -join "`n"
            Check ($outText -match 'ПропущеннаяФорма' -and $outText -match '2\.0' -and $outText -match '1\.5') 'в консоли -StatusOnly нет имени или версий пропущенной обработки'
            Check ($outText -match 'НЕ войдут в обновление') 'в разделе ЧТО ДАЛЬШЕ нет предупреждения о пропущенных обработках'
            $uiEvents = @($r.Output | Where-Object { $_.StartsWith('@@ui:') } | ForEach-Object { try { $_.Substring(5) | ConvertFrom-Json } catch { $null } } | Where-Object { $null -ne $_ })
            $folds = @($uiEvents | Where-Object { $_.kind -eq 'fold' -and ([string]$_.text) -match 'Пропущены карточки \(1\)' })
            Check ($folds.Count -eq 1 -and [bool]$folds[0].expanded) 'кат пропущенных карточек должен приходить в @@ui уже раскрытым (expanded=true)'
            Check-OperationDispatch $sb 'status' 'completed' @('ПропущеннаяФорма', '2\.0', '1\.5', 'НЕ войдут в обновление')

            # 7б. Сквозной deploy.ps1 -StatusOnly: отключённая карточка в рабочей с тем же файлом не создаёт пропуск и предупреждение.
            $sbSame = New-ReportingDeploySandbox ($Name + '-status-same')
            $tSame = New-PrintProcessing '1.5' $printOld
            $tSame.objName = 'СовпадающаяФорма'
            $tSame.title = 'Совпадающая форма'
            $tSame.ref = '30000000-0000-0000-0000-000000000011'
            $tSame.use = 'Используется'

            $pSame = New-PrintProcessing '1.5' $printOld
            $pSame.objName = 'СовпадающаяФорма'
            $pSame.title = 'Совпадающая форма'
            $pSame.ref = '40000000-0000-0000-0000-000000000012'
            $pSame.use = 'Отключена'

            $comSame = New-ComState -TempProcessings @($tSame) -ProdProcessings @($pSame)
            $rSame = Invoke-Script -Sandbox $sbSame -Script 'deploy.ps1' -Arguments '-StatusOnly' -Com $comSame
            Check ($rSame.ExitCode -eq 0 -and -not $rSame.TimedOut) ("deploy -StatusOnly (кейс 7б) завершился с кодом {0}" -f $rSame.ExitCode)
            $outSame = $rSame.Output -join "`n"
            Check ($outSame -notmatch 'Пропущено карточек' -and $outSame -notmatch 'НЕ войдут в обновление') 'при совпадающем хеше отключённой карточки не должно быть пропуска или предупреждения'

            # 10. Сквозной deploy.ps1: EventLogSince через fake COM делает Preselect=$true, когда в prod за окно ЖР не было правок, а в temp файл заменён.
            $sbPre = New-Sandbox ($Name + '-preselect') -Config $deployConfig
            $t10 = New-PrintProcessing '1.10.0' $printNew
            $t10.objName = 'АвтоВыборОбработка'
            $t10.title = 'Автовыбор обработка'
            $t10.ref = '60000000-0000-0000-0000-000000000001'
            $p10 = New-PrintProcessing '1.9.6' $printOld
            $p10.objName = 'АвтоВыборОбработка'
            $p10.title = 'Автовыбор обработка'
            $p10.ref = '60000000-0000-0000-0000-000000000002'
            $com10 = New-ComState -TempProcessings @($t10) -ProdProcessings @($p10)
            $hasher10 = [Security.Cryptography.SHA256]::Create()
            $t10Hash = [BitConverter]::ToString($hasher10.ComputeHash([Text.Encoding]::UTF8.GetBytes($printNew))).Replace('-', '').ToLowerInvariant()
            $hasher10.Dispose()
            $com10.bases.erp_temp_test.processingEvents = @(@{ ref = $t10.ref; at = ([datetime]::Now.ToString('yyyy-MM-ddTHH:mm:ss')); event = 'Gate.ProcessingFileChanged'; comment = $t10Hash })
            $r10 = Invoke-Script -Sandbox $sbPre -Script 'deploy.ps1' -Com $com10 -Answers @(
                @{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Обновить все расширения' },
                @{ Kind = 'many'; Header = 'Какие внешние обработки записать'; Indexes = @() },
                @{ Kind = 'text'; Header = 'Нет действующего'; Cancel = $true }
            )
            $ui10 = @($r10.Output | Where-Object { $_.StartsWith('@@ui:') } | ForEach-Object { try { $_.Substring(5) | ConvertFrom-Json } catch { $null } } | Where-Object { $null -ne $_ })
            $many10 = @($ui10 | Where-Object { $_.kind -eq 'many' -and ([string]$_.header) -match 'Какие внешние обработки записать' })
            Check ($many10.Count -eq 1 -and (@($many10[0].preselected) -contains 0)) 'при чистом ЖР рабочей за окно EventLogSince и свежем файле в temp галочка по умолчанию должна стоять'
        }
    },
    @{
        Name = 'deploy-checked-state-duplicate-cards'
        Text = 'сверка выбранных обработок с checkedState и снимок -SnapshotTemp корректно различают отключённый и действующий дубли по TempRef и processingCards'
        Run = {
            param($Name)
            $sha256 = [Security.Cryptography.SHA256]::Create()
            try {
                $activeHash = [BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($printNew)))
                $disabledHash = [BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($printOld)))
            }
            finally {
                $sha256.Dispose()
            }
            $refDisabled = '70000000-0000-0000-0000-000000000001'
            $refActive = '70000000-0000-0000-0000-000000000002'
            $refActiveChanged = '70000000-0000-0000-0000-000000000099'
            $refProd = '80000000-0000-0000-0000-000000000009'

            $newTempDisabled = { @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '1.0'; kind = 'Дополнительный отчет'; content = $printOld; deleted = $false; use = 'Отключена'; ref = $refDisabled } }
            $newTempActive = { param($Ref = $refActive, $Content = $printNew) @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '2.0'; kind = 'Дополнительный отчет'; content = $Content; deleted = $false; use = 'Используется'; ref = $Ref } }
            $newProdActive = { @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '1.5'; kind = 'Дополнительный отчет'; content = 'prod-old'; deleted = $false; use = 'Используется'; ref = $refProd } }

            $writeVerdict = {
                param([string]$Sandbox, $Checked, [array]$KitProcessings = @(), [bool]$WithCheckedExtensionNames = $true)
                $runDir = Join-Path $Sandbox 'runs\20261223-090000'
                New-Item -ItemType Directory -Path $runDir -Force | Out-Null
                $verdict = @{
                    baseKey = 'erp_temp_test'
                    verdict = 'GREEN'
                    runId = '20261223-090000'
                    kit = ''
                    steps = @()
                    kitDecision = ''
                    gateVersion = 'test'
                    processingOnly = $false
                    kitProcessings = @($KitProcessings)
                    checkedState = $Checked
                }
                if ($WithCheckedExtensionNames) {
                    $verdict['checkedExtensionNames'] = @('*')
                }
                [IO.File]::WriteAllText((Join-Path $runDir 'verdict.json'), (ConvertTo-Json -InputObject $verdict -Depth 10), $utf8)
            }

            $deployAnswers = @(
                @{ Kind = 'one'; Header = 'Обновление erp_base'; Item = '^Обновить все расширения' },
                @{ Kind = 'many'; Header = 'Какие внешние обработки записать'; Indexes = @(0) },
                $deployNameAnswer
            )
            $deployFake = @{ regepf = @(@{ status = 'done'; old = 'prod-old'; objversion = '2.0' }) }

            # Снимки для обоих порядков карточек в temp: обе ссылки в processingCards, действующая в processings.
            $sbSnap1 = New-Sandbox ($Name + '-snap1') -Config $deployConfig
            $comOrder1 = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $snapFile1 = Join-Path $sbSnap1 'snapshot1.json'
            $snap1 = Invoke-Script -Sandbox $sbSnap1 -Script 'deploy.ps1' -Arguments ('-SnapshotTemp "{0}"' -f $snapFile1) -Com $comOrder1
            Check ($snap1.ExitCode -eq 0 -and (Test-Path -LiteralPath $snapFile1)) 'снимок порядка [отключённая, действующая] не снялся'
            $checked1 = if (Test-Path -LiteralPath $snapFile1) { [IO.File]::ReadAllText($snapFile1, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json } else { $null }
            if ($null -ne $checked1) {
                Check ([bool]$checked1.ok) 'снимок 1 должен иметь ok=true'
                Check ($null -ne $checked1.processingCards.PSObject.Properties[$refDisabled] -and $null -ne $checked1.processingCards.PSObject.Properties[$refActive]) 'снимок 1 должен содержать обе ссылки в processingCards'
                Check ([string]$checked1.processingCards.$refDisabled.use -eq 'Отключена' -and [string]$checked1.processingCards.$refActive.use -eq 'Используется') 'снимок 1 должен сохранять признак публикации use в processingCards'
                Check ([string]$checked1.processings.'ОтчётЦен'.hash -eq $activeHash) ("снимок 1: processings['ОтчётЦен'] должен указывать на действующую карточку ({0}), получили {1}" -f $activeHash, [string]$checked1.processings.'ОтчётЦен'.hash)
            }

            $sbSnap2 = New-Sandbox ($Name + '-snap2') -Config $deployConfig
            $comOrder2 = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempActive), (& $newTempDisabled)) -ProdProcessings @((& $newProdActive))
            $snapFile2 = Join-Path $sbSnap2 'snapshot2.json'
            $snap2 = Invoke-Script -Sandbox $sbSnap2 -Script 'deploy.ps1' -Arguments ('-SnapshotTemp "{0}"' -f $snapFile2) -Com $comOrder2
            Check ($snap2.ExitCode -eq 0 -and (Test-Path -LiteralPath $snapFile2)) 'снимок порядка [действующая, отключённая] не снялся'
            $checked2 = if (Test-Path -LiteralPath $snapFile2) { [IO.File]::ReadAllText($snapFile2, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json } else { $null }
            if ($null -ne $checked2) {
                Check ([bool]$checked2.ok) 'снимок 2 должен иметь ok=true'
                Check ($null -ne $checked2.processingCards.PSObject.Properties[$refDisabled] -and $null -ne $checked2.processingCards.PSObject.Properties[$refActive]) 'снимок 2 должен содержать обе ссылки в processingCards'
                Check ([string]$checked2.processings.'ОтчётЦен'.hash -eq $activeHash) ("снимок 2: processings['ОтчётЦен'] должен указывать на действующую карточку ({0}), получили {1}" -f $activeHash, [string]$checked2.processings.'ОтчётЦен'.hash)
            }

            # Снимок с разным регистром имён дублей: processings не должен содержать два ключа и обязан сохранить действующую карточку.
            $tempCaseDisabled = @{ objName = 'отчётцен'; title = 'Отчёт цен'; version = '1.0'; kind = 'Дополнительный отчет'; content = $printOld; deleted = $false; use = 'Отключена'; ref = $refDisabled }
            $sbSnapCase = New-Sandbox ($Name + '-snap-case') -Config $deployConfig
            $comSnapCase = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($tempCaseDisabled, (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $snapFileCase = Join-Path $sbSnapCase 'snapshot-case.json'
            $snapCase = Invoke-Script -Sandbox $sbSnapCase -Script 'deploy.ps1' -Arguments ('-SnapshotTemp "{0}"' -f $snapFileCase) -Com $comSnapCase
            Check ($snapCase.ExitCode -eq 0 -and (Test-Path -LiteralPath $snapFileCase)) 'снимок дублей с разным регистром имён не снялся'
            if (Test-Path -LiteralPath $snapFileCase) {
                $checkedCaseSnap = $null
                try { $checkedCaseSnap = [IO.File]::ReadAllText($snapFileCase, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json } catch { $checkedCaseSnap = $null }
                Check ($null -ne $checkedCaseSnap -and [bool]$checkedCaseSnap.ok) 'снимок с разным регистром имён должен разбираться JSON и иметь ok=true'
                if ($null -ne $checkedCaseSnap) {
                    Check (@($checkedCaseSnap.processings.PSObject.Properties).Count -eq 1) 'снимок с разным регистром имён не должен дублировать ключ в processings'
                    Check ([string]$checkedCaseSnap.processings.'ОтчётЦен'.hash -eq $activeHash) 'снимок с разным регистром имён должен оставлять в processings действующую карточку'
                }
            }

            if ($null -eq $checked1) { return }

            # Сценарий 1: отключённый дубль первым в temp — выкладка должна пройти по checked1.
            $sb1 = New-Sandbox ($Name + '-s1') -Config $deployConfig
            & $writeVerdict $sb1 $checked1
            $com1 = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com1.useRegistrationReceipt = $true
            $r1 = Invoke-Script -Sandbox $sb1 -Script 'deploy.ps1' -Com $com1 -Fake $deployFake -Answers $deployAnswers
            $out1 = $r1.Output -join "`n"
            Check ($r1.ExitCode -eq 0 -and $r1.Unexpected.Count -eq 0) ("сценарий 1: deploy завершился с кодом {0}, unexpected: {1}" -f $r1.ExitCode, ($r1.Unexpected -join ', '))
            Check ($out1 -notmatch 'в temp не та обработка') 'сценарий 1: ложное сообщение о несовпадении обработки'
            $rec1 = Get-DeployRecord $sb1
            Check ($null -ne $rec1 -and $rec1.outcome -eq 'updated') 'сценарий 1: нет итога updated'
            $prodCard1 = @($r1.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard1.Count -eq 1 -and [string]$prodCard1[0].content -ceq $printNew) 'сценарий 1: рабочая карточка не получила файл действующей карточки'

            # Сценарий 2: контроль — реальная подмена файла действующей карточки после снимка.
            $sb2 = New-Sandbox ($Name + '-s2') -Config $deployConfig
            & $writeVerdict $sb2 $checked1
            $com2 = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive -Content 'tampered-content')) -ProdProcessings @((& $newProdActive))
            $com2.useRegistrationReceipt = $true
            $r2 = Invoke-Script -Sandbox $sb2 -Script 'deploy.ps1' -Com $com2 -Fake $deployFake -Answers $deployAnswers
            $out2 = $r2.Output -join "`n"
            Check ($r2.ExitCode -ne 0) 'сценарий 2: подмена файла действующей карточки должна останавливать выкладку'
            Check ($out2 -match 'в temp не та обработка, что проверял прогон' -and $out2 -match 'Изменился проверенный комплект') 'сценарий 2: нет ожидаемого сообщения о подмене файла'

            # Сценарий 3: контроль — замена ссылки действующей карточки после снимка (даже при том же файле).
            $sb3 = New-Sandbox ($Name + '-s3') -Config $deployConfig
            & $writeVerdict $sb3 $checked1
            $com3 = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive -Ref $refActiveChanged)) -ProdProcessings @((& $newProdActive))
            $com3.useRegistrationReceipt = $true
            $r3 = Invoke-Script -Sandbox $sb3 -Script 'deploy.ps1' -Com $com3 -Fake $deployFake -Answers $deployAnswers
            $out3 = $r3.Output -join "`n"
            Check ($r3.ExitCode -ne 0) 'сценарий 3: замена ссылки карточки должна останавливать выкладку'
            Check ($out3 -match 'прогон эту обработку не проверял' -and $out3 -match 'Изменился проверенный комплект') 'сценарий 3: нет ожидаемого сообщения о непроверенной карточке'

            # Сценарий 4а: старый снимок без processingCards при единственной карточке в temp (совместимость сохранена).
            $checkedLegacySingle = [IO.File]::ReadAllText($snapFile1, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
            $checkedLegacySingle.PSObject.Properties.Remove('processingCards')
            $sb4a = New-Sandbox ($Name + '-s4a') -Config $deployConfig
            & $writeVerdict $sb4a $checkedLegacySingle
            $com4a = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com4a.useRegistrationReceipt = $true
            $r4a = Invoke-Script -Sandbox $sb4a -Script 'deploy.ps1' -Com $com4a -Fake $deployFake -Answers $deployAnswers
            Check ($r4a.ExitCode -eq 0 -and $r4a.Unexpected.Count -eq 0) ("сценарий 4а: старый снимок без processingCards при одной карточке завершился с кодом {0}, unexpected: {1}" -f $r4a.ExitCode, ($r4a.Unexpected -join ', '))
            $rec4a = Get-DeployRecord $sb4a
            Check ($null -ne $rec4a -and $rec4a.outcome -eq 'updated') 'сценарий 4а: нет итога updated'

            # Сценарий 4б: старый снимок без processingCards при двух карточках с разными хешами без kitProcessings -> fail-closed.
            $sb4b = New-Sandbox ($Name + '-s4b') -Config $deployConfig
            & $writeVerdict $sb4b $checkedLegacySingle
            $com4b = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com4b.useRegistrationReceipt = $true
            $r4b = Invoke-Script -Sandbox $sb4b -Script 'deploy.ps1' -Com $com4b -Fake $deployFake -Answers $deployAnswers
            $out4b = $r4b.Output -join "`n"
            Check ($r4b.ExitCode -ne 0) 'сценарий 4б: старый снимок без processingCards при дублях с разными хешами должен останавливать выкладку'
            Check ($out4b -match 'нет ссылок карточек при нескольких одноимённых карточках' -and $out4b -match 'Изменился проверенный комплект') 'сценарий 4б: нет ожидаемого сообщения'

            # Сценарий 4в: старый снимок без processingCards и с пустым processings при двух дублях и без checkedExtensionNames -> обязательная остановка даже при согласии с риском.
            $checkedLegacyEmpty = [IO.File]::ReadAllText($snapFile1, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
            $checkedLegacyEmpty.PSObject.Properties.Remove('processingCards')
            $checkedLegacyEmpty.processings = [pscustomobject]@{}
            $sb4c = New-Sandbox ($Name + '-s4c') -Config $deployConfig
            & $writeVerdict $sb4c $checkedLegacyEmpty @() $false
            $com4c = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com4c.useRegistrationReceipt = $true
            $r4c = Invoke-Script -Sandbox $sb4c -Script 'deploy.ps1' -Com $com4c -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
            $out4c = $r4c.Output -join "`n"
            Check ($r4c.ExitCode -ne 0) 'сценарий 4в: пустой processings без processingCards при дублях с разными хешами обязан останавливать выкладку'
            Check ($out4c -match 'нет ссылок карточек при нескольких одноимённых карточках' -and $out4c -match 'Изменился проверенный комплект') 'сценарий 4в: нет ожидаемого сообщения'
            $prodCard4c = @($r4c.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard4c.Count -eq 1 -and [string]$prodCard4c[0].content -ceq 'prod-old') 'сценарий 4в: рабочая карточка не должна была перезаписаться'

            # Сценарий 4г: старый снимок без processingCards, где processings содержит хеш отключённого дубля, но kitProcessings подтверждает действующую карточку -> проходит.
            $checkedLegacyDisabled = [IO.File]::ReadAllText($snapFile1, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
            $checkedLegacyDisabled.PSObject.Properties.Remove('processingCards')
            $checkedLegacyDisabled.processings.'ОтчётЦен'.hash = $disabledHash
            $kitProofActive = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $refActive; loadedSha256 = $activeHash.Replace('-', '').ToLowerInvariant(); registeredCard = '{"use":"Используется"}' })
            $sb4d = New-Sandbox ($Name + '-s4d') -Config $deployConfig
            & $writeVerdict $sb4d $checkedLegacyDisabled $kitProofActive
            $com4d = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com4d.useRegistrationReceipt = $true
            $r4d = Invoke-Script -Sandbox $sb4d -Script 'deploy.ps1' -Com $com4d -Fake $deployFake -Answers $deployAnswers
            Check ($r4d.ExitCode -eq 0 -and $r4d.Unexpected.Count -eq 0) ("сценарий 4г: старый снимок без processingCards с валидным kitProcessings для действующей карточки завершился с кодом {0}, unexpected: {1}" -f $r4d.ExitCode, ($r4d.Unexpected -join ', '))
            $rec4d = Get-DeployRecord $sb4d
            Check ($null -ne $rec4d -and $rec4d.outcome -eq 'updated') 'сценарий 4г: нет итога updated'
            $prodCard4d = @($r4d.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard4d.Count -eq 1 -and [string]$prodCard4d[0].content -ceq $printNew) 'сценарий 4г: рабочая карточка не получила файл действующей карточки'

            # Сценарий 4д: старый снимок без processingCards (processings хранит хеш отключённого дубля), но файл действующей карточки заменён на содержимое отключённого — оба текущих хеша совпадают, но противоречат kitProcessings -> обязательная остановка.
            $sb4e = New-Sandbox ($Name + '-s4e') -Config $deployConfig
            & $writeVerdict $sb4e $checkedLegacyDisabled $kitProofActive $false
            $com4e = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive -Content $printOld)) -ProdProcessings @((& $newProdActive))
            $com4e.useRegistrationReceipt = $true
            $r4e = Invoke-Script -Sandbox $sb4e -Script 'deploy.ps1' -Com $com4e -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
            $out4e = $r4e.Output -join "`n"
            Check ($r4e.ExitCode -ne 0) 'сценарий 4д: совпадение текущих хешей дублей не должно обходить подтверждённый kitProcessings'
            Check ($out4e -match 'в temp не та обработка, что проверял прогон' -and $out4e -match 'Изменился проверенный комплект') 'сценарий 4д: нет ожидаемого сообщения о подмене файла'
            $prodCard4e = @($r4e.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard4e.Count -eq 1 -and [string]$prodCard4e[0].content -ceq 'prod-old') 'сценарий 4д: рабочая карточка не должна была перезаписаться'

            # Сценарий 5: перестановка статусов двух существующих карточек при неизменных ссылках и файлах.
            $swappedA = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '1.0'; kind = 'Дополнительный отчет'; content = $printOld; deleted = $false; use = 'Используется'; ref = $refDisabled }
            $swappedB = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '2.0'; kind = 'Дополнительный отчет'; content = $printNew; deleted = $false; use = 'Отключена'; ref = $refActive }
            $sb5 = New-Sandbox ($Name + '-s5') -Config $deployConfig
            & $writeVerdict $sb5 $checked1
            $com5 = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($swappedA, $swappedB) -ProdProcessings @((& $newProdActive))
            $com5.useRegistrationReceipt = $true
            $r5 = Invoke-Script -Sandbox $sb5 -Script 'deploy.ps1' -Com $com5 -Fake $deployFake -Answers $deployAnswers
            $out5 = $r5.Output -join "`n"
            Check ($r5.ExitCode -ne 0) 'сценарий 5: переключение на отключённый дубль после прогона должно останавливать выкладку'
            Check ($out5 -match 'карточка была отключена во время прогона' -and $out5 -match 'Изменился проверенный комплект') 'сценарий 5: нет ожидаемого сообщения об отключённом дубле'

            # Сценарий 5б: исчезновение действующей карточки A после снимка — остаётся отключённая B с той же ссылкой, что действующая карточка в prod.
            $prodSameRef = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '1.5'; kind = 'Дополнительный отчет'; content = 'prod-old'; deleted = $false; use = 'Используется'; ref = $refDisabled }
            $sb5b = New-Sandbox ($Name + '-s5b') -Config $deployConfig
            & $writeVerdict $sb5b $checked1 @() $false
            $com5b = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled)) -ProdProcessings @($prodSameRef)
            $com5b.useRegistrationReceipt = $true
            $r5b = Invoke-Script -Sandbox $sb5b -Script 'deploy.ps1' -Com $com5b -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
            $out5b = $r5b.Output -join "`n"
            Check ($r5b.ExitCode -ne 0) 'сценарий 5б: выпуск оставшейся отключённой карточки после исчезновения действующей обязан останавливаться'
            Check ($out5b -match 'карточка была отключена во время прогона' -and $out5b -match 'Изменился проверенный комплект') 'сценарий 5б: нет ожидаемого сообщения об отключённой карточке'
            $prodCard5b = @($r5b.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refDisabled })
            Check ($prodCard5b.Count -eq 1 -and [string]$prodCard5b[0].content -ceq 'prod-old') 'сценарий 5б: рабочая карточка не должна была перезаписаться'

            # Сценарий 5в: единственная карточка действовала во время прогона, после снимка переведена в «Отключена» при тех же ссылке и файле.
            $sbSnapSingle = New-Sandbox ($Name + '-snap-single') -Config $deployConfig
            $comSnapSingle = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $snapFileSingle = Join-Path $sbSnapSingle 'snapshot-single.json'
            $snapSingle = Invoke-Script -Sandbox $sbSnapSingle -Script 'deploy.ps1' -Arguments ('-SnapshotTemp "{0}"' -f $snapFileSingle) -Com $comSnapSingle
            Check ($snapSingle.ExitCode -eq 0 -and (Test-Path -LiteralPath $snapFileSingle)) 'снимок единственной действующей карточки не снялся'
            if (Test-Path -LiteralPath $snapFileSingle) {
                $checkedSingleActive = [IO.File]::ReadAllText($snapFileSingle, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
                $tempTurnedOff = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '2.0'; kind = 'Дополнительный отчет'; content = $printNew; deleted = $false; use = 'Отключена'; ref = $refActive }
                $prodActiveSameRef = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '1.5'; kind = 'Дополнительный отчет'; content = 'prod-old'; deleted = $false; use = 'Используется'; ref = $refActive }
                $sb5c = New-Sandbox ($Name + '-s5c') -Config $deployConfig
                & $writeVerdict $sb5c $checkedSingleActive @() $false
                $com5c = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($tempTurnedOff) -ProdProcessings @($prodActiveSameRef)
                $com5c.useRegistrationReceipt = $true
                $r5c = Invoke-Script -Sandbox $sb5c -Script 'deploy.ps1' -Com $com5c -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
                $out5c = $r5c.Output -join "`n"
                Check ($r5c.ExitCode -ne 0) 'сценарий 5в: карточка, отключённая после прогона, обязана останавливать выкладку'
                Check ($out5c -match 'отключена или помечена на удаление после прогона' -and $out5c -match 'Изменился проверенный комплект') 'сценарий 5в: нет ожидаемого сообщения об отключении после прогона'
                $prodCard5c = @($r5c.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refActive })
                Check ($prodCard5c.Count -eq 1 -and [string]$prodCard5c[0].content -ceq 'prod-old') 'сценарий 5в: рабочая карточка не должна была перезаписаться'

                # Сценарий 5г: старый снимок одной карточки без checkedExtensionNames — после прогона A отключена и добавлен новый действующий дубль B -> обязательная остановка даже при согласии с риском.
                $checkedSingleOld = [IO.File]::ReadAllText($snapFileSingle, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
                $checkedSingleOld.processingCards.$refActive.PSObject.Properties.Remove('use')
                $tempNewActiveDup = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '2.1'; kind = 'Дополнительный отчет'; content = 'tampered-new-duplicate'; deleted = $false; use = 'Используется'; ref = $refActiveChanged }
                $sb5d = New-Sandbox ($Name + '-s5d') -Config $deployConfig
                & $writeVerdict $sb5d $checkedSingleOld @() $false
                $com5d = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($tempTurnedOff, $tempNewActiveDup) -ProdProcessings @($prodActiveSameRef)
                $com5d.useRegistrationReceipt = $true
                $r5d = Invoke-Script -Sandbox $sb5d -Script 'deploy.ps1' -Com $com5d -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
                $out5d = $r5d.Output -join "`n"
                Check ($r5d.ExitCode -ne 0) 'сценарий 5г: появление нового действующего дубля после старого снимка одной карточки обязано останавливать выкладку'
                Check ($out5d -match 'прогон эту обработку не проверял' -and $out5d -match 'Изменился проверенный комплект') 'сценарий 5г: нет ожидаемого сообщения о непроверенной обработке'
                $prodCard5d = @($r5d.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refActive })
                Check ($prodCard5d.Count -eq 1 -and [string]$prodCard5d[0].content -ceq 'prod-old') 'сценарий 5г: рабочая карточка не должна была перезаписаться'
            }

            # Сценарий 6а: старый снимок без use, где processings содержит хеш ОТКЛЮЧЁННОЙ карточки + перестановка статусов -> fail-closed.
            $checkedNoUseDisabled = [IO.File]::ReadAllText($snapFile1, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
            foreach ($prop in $checkedNoUseDisabled.processingCards.PSObject.Properties) {
                $prop.Value.PSObject.Properties.Remove('use')
            }
            $checkedNoUseDisabled.processings.'ОтчётЦен'.hash = $disabledHash
            $sb6a = New-Sandbox ($Name + '-s6a') -Config $deployConfig
            & $writeVerdict $sb6a $checkedNoUseDisabled
            $com6a = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($swappedA, $swappedB) -ProdProcessings @((& $newProdActive))
            $com6a.useRegistrationReceipt = $true
            $r6a = Invoke-Script -Sandbox $sb6a -Script 'deploy.ps1' -Com $com6a -Fake $deployFake -Answers $deployAnswers
            $out6a = $r6a.Output -join "`n"
            Check ($r6a.ExitCode -ne 0) 'сценарий 6а: старый снимок без use с хешем отключённого дубля обязан отклонять переключение'
            Check ($out6a -match 'несколько карточек без признака публикации' -and $out6a -match 'Изменился проверенный комплект') 'сценарий 6а: нет ожидаемого сообщения'

            # Сценарий 6б: тот же старый снимок без use и без kitProcessings даже без перестановки статусов -> fail-closed.
            $sb6b = New-Sandbox ($Name + '-s6b') -Config $deployConfig
            & $writeVerdict $sb6b $checkedNoUseDisabled
            $com6b = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com6b.useRegistrationReceipt = $true
            $r6b = Invoke-Script -Sandbox $sb6b -Script 'deploy.ps1' -Com $com6b -Fake $deployFake -Answers $deployAnswers
            $out6b = $r6b.Output -join "`n"
            Check ($r6b.ExitCode -ne 0) 'сценарий 6б: старый снимок без use и без kitProcessings при разных хешах должен останавливать выкладку'
            Check ($out6b -match 'несколько карточек без признака публикации' -and $out6b -match 'Изменился проверенный комплект') 'сценарий 6б: нет ожидаемого сообщения'

            # Сценарий 6в: старый снимок без use с независимым подтверждением в kitProcessings -> проходит.
            $kitProof = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $refActive; loadedSha256 = $activeHash.Replace('-', '').ToLowerInvariant() })
            $sb6c = New-Sandbox ($Name + '-s6c') -Config $deployConfig
            & $writeVerdict $sb6c $checkedNoUseDisabled $kitProof
            $com6c = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com6c.useRegistrationReceipt = $true
            $r6c = Invoke-Script -Sandbox $sb6c -Script 'deploy.ps1' -Com $com6c -Fake $deployFake -Answers $deployAnswers
            Check ($r6c.ExitCode -eq 0 -and $r6c.Unexpected.Count -eq 0) ("сценарий 6в: старый снимок с подтверждением kitProcessings завершился с кодом {0}, unexpected: {1}" -f $r6c.ExitCode, ($r6c.Unexpected -join ', '))
            $rec6c = Get-DeployRecord $sb6c
            Check ($null -ne $rec6c -and $rec6c.outcome -eq 'updated') 'сценарий 6в: нет итога updated'

            # Сценарий 6г: старый verdict.json без checkedExtensionNames — даже при согласии с риском выкладка обязана остановиться.
            $sb6d = New-Sandbox ($Name + '-s6d') -Config $deployConfig
            & $writeVerdict $sb6d $checkedNoUseDisabled @() $false
            $com6d = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($swappedA, $swappedB) -ProdProcessings @((& $newProdActive))
            $com6d.useRegistrationReceipt = $true
            $r6d = Invoke-Script -Sandbox $sb6d -Script 'deploy.ps1' -Com $com6d -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
            $out6d = $r6d.Output -join "`n"
            Check ($r6d.ExitCode -ne 0) 'сценарий 6г: старый verdict.json без checkedExtensionNames обязан останавливать выкладку при неоднозначных дублях'
            Check ($out6d -match 'несколько карточек без признака публикации' -and $out6d -match 'Изменился проверенный комплект') 'сценарий 6г: нет ожидаемого сообщения об обязательной остановке'
            $prodCard6d = @($r6d.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard6d.Count -eq 1 -and [string]$prodCard6d[0].content -ceq 'prod-old') 'сценарий 6г: рабочая карточка не должна была перезаписаться'

            # Сценарий 6д: старый снимок без use + kitProcessings без loadedSha256 -> fail-closed.
            $kitNoSha = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $refActive })
            $sb6e = New-Sandbox ($Name + '-s6e') -Config $deployConfig
            & $writeVerdict $sb6e $checkedNoUseDisabled $kitNoSha
            $com6e = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive)) -ProdProcessings @((& $newProdActive))
            $com6e.useRegistrationReceipt = $true
            $r6e = Invoke-Script -Sandbox $sb6e -Script 'deploy.ps1' -Com $com6e -Fake $deployFake -Answers $deployAnswers
            $out6e = $r6e.Output -join "`n"
            Check ($r6e.ExitCode -ne 0) 'сценарий 6д: kitProcessings без loadedSha256 не должен подтверждать дубль'
            Check ($out6e -match 'несколько карточек без признака публикации' -and $out6e -match 'Изменился проверенный комплект') 'сценарий 6д: нет ожидаемого сообщения'

            # Сценарий 6е: старый снимок без use и без checkedExtensionNames + замена ссылки + согласие с риском -> обязательная остановка.
            $sb6f = New-Sandbox ($Name + '-s6f') -Config $deployConfig
            & $writeVerdict $sb6f $checkedNoUseDisabled @() $false
            $com6f = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive -Ref $refActiveChanged)) -ProdProcessings @((& $newProdActive))
            $com6f.useRegistrationReceipt = $true
            $r6f = Invoke-Script -Sandbox $sb6f -Script 'deploy.ps1' -Com $com6f -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
            $out6f = $r6f.Output -join "`n"
            Check ($r6f.ExitCode -ne 0) 'сценарий 6е: замена ссылки на старом снимке с дублями без use и checkedExtensionNames обязана останавливать выкладку'
            Check ($out6f -match 'несколько карточек без признака публикации' -and $out6f -match 'Изменился проверенный комплект') 'сценарий 6е: нет ожидаемого сообщения'
            $prodCard6f = @($r6f.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard6f.Count -eq 1 -and [string]$prodCard6f[0].content -ceq 'prod-old') 'сценарий 6е: рабочая карточка не должна была перезаписаться'

            # Сценарий 6ж: старый снимок без use и без checkedExtensionNames с дублями, различающимися только регистром имени -> обязательная остановка.
            $checkedCaseDiff = [IO.File]::ReadAllText($snapFile1, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
            foreach ($prop in $checkedCaseDiff.processingCards.PSObject.Properties) {
                $prop.Value.PSObject.Properties.Remove('use')
            }
            $checkedCaseDiff.processingCards.$refDisabled.name = 'отчётцен'
            $checkedCaseDiff.processings.'ОтчётЦен'.hash = $disabledHash
            $swappedCaseA = @{ objName = 'отчётцен'; title = 'Отчёт цен'; version = '1.0'; kind = 'Дополнительный отчет'; content = $printOld; deleted = $false; use = 'Используется'; ref = $refDisabled }
            $swappedCaseB = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '2.0'; kind = 'Дополнительный отчет'; content = $printNew; deleted = $false; use = 'Отключена'; ref = $refActive }
            $sb6g = New-Sandbox ($Name + '-s6g') -Config $deployConfig
            & $writeVerdict $sb6g $checkedCaseDiff @() $false
            $com6g = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($swappedCaseA, $swappedCaseB) -ProdProcessings @((& $newProdActive))
            $com6g.useRegistrationReceipt = $true
            $r6g = Invoke-Script -Sandbox $sb6g -Script 'deploy.ps1' -Com $com6g -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
            $out6g = $r6g.Output -join "`n"
            Check ($r6g.ExitCode -ne 0) 'сценарий 6ж: дубли с разным регистром имени на старом снимке без use обязаны останавливать выкладку'
            Check ($out6g -match 'несколько карточек без признака публикации' -and $out6g -match 'Изменился проверенный комплект') 'сценарий 6ж: нет ожидаемого сообщения'
            $prodCard6g = @($r6g.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard6g.Count -eq 1 -and [string]$prodCard6g[0].content -ceq 'prod-old') 'сценарий 6ж: рабочая карточка не должна была перезаписаться'

            # Сценарий 6з: старый снимок без use с валидным kitProcessings, но без checkedExtensionNames и с изменённым файлом действующей карточки -> обязательная остановка даже при согласии с риском.
            $sb6h = New-Sandbox ($Name + '-s6h') -Config $deployConfig
            & $writeVerdict $sb6h $checkedNoUseDisabled $kitProof $false
            $com6h = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @((& $newTempDisabled), (& $newTempActive -Content 'tampered-content')) -ProdProcessings @((& $newProdActive))
            $com6h.useRegistrationReceipt = $true
            $r6h = Invoke-Script -Sandbox $sb6h -Script 'deploy.ps1' -Com $com6h -Fake $deployFake -Answers ($deployAnswers + @($deployRiskAnswer))
            $out6h = $r6h.Output -join "`n"
            Check ($r6h.ExitCode -ne 0) 'сценарий 6з: подмена файла действующей карточки на старом снимке с kitProcessings без checkedExtensionNames обязана останавливать выкладку'
            Check ($out6h -match 'в temp не та обработка, что проверял прогон' -and $out6h -match 'Изменился проверенный комплект') 'сценарий 6з: нет ожидаемого сообщения о подмене файла'
            $prodCard6h = @($r6h.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
            Check ($prodCard6h.Count -eq 1 -and [string]$prodCard6h[0].content -ceq 'prod-old') 'сценарий 6з: рабочая карточка не должна была перезаписаться'

            # Сценарий 7а: смена вида внешней обработки — в kitProcessings targetRef указывает на прежнюю карточку, ref на новую.
            $tempKindNew = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '2.0'; kind = 'Отчет'; content = $printNew; deleted = $false; use = 'Используется'; ref = $refActiveChanged }
            $sbSnapKind = New-Sandbox ($Name + '-snap-kind') -Config $deployConfig
            $comSnapKind = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($tempKindNew) -ProdProcessings @((& $newProdActive))
            $snapFileKind = Join-Path $sbSnapKind 'snapshot-kind.json'
            $snapKind = Invoke-Script -Sandbox $sbSnapKind -Script 'deploy.ps1' -Arguments ('-SnapshotTemp "{0}"' -f $snapFileKind) -Com $comSnapKind
            Check ($snapKind.ExitCode -eq 0 -and (Test-Path -LiteralPath $snapFileKind)) 'сценарий 7а: снимок после смены вида не снялся'
            if (Test-Path -LiteralPath $snapFileKind) {
                $checkedKind = [IO.File]::ReadAllText($snapFileKind, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
                $kitKindChange = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $refProd; ref = $refActiveChanged; loadedSha256 = $activeHash.Replace('-', '').ToLowerInvariant(); registeredCard = ('{"use":"Используется","ref":"' + $refActiveChanged + '"}') })
                $deployFakeKind = @{ regepf = @(@{ status = 'done'; isnew = '1'; ref = $refActiveChanged; old = 'prod-old'; objversion = '2.0'; oldversion = '1.5'; replacedref = $refProd; replacedkind = 'Дополнительный отчет'; replaceduse = 'Используется' }) }
                $sb7a = New-Sandbox ($Name + '-s7a') -Config $deployConfig
                & $writeVerdict $sb7a $checkedKind $kitKindChange
                $com7a = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($tempKindNew) -ProdProcessings @((& $newProdActive))
                $r7a = Invoke-Script -Sandbox $sb7a -Script 'deploy.ps1' -Com $com7a -Fake $deployFakeKind -Answers $deployAnswers
                Check ($r7a.ExitCode -eq 0 -and $r7a.Unexpected.Count -eq 0) ("сценарий 7а: выкладка после смены вида завершилась с кодом {0}, unexpected: {1}" -f $r7a.ExitCode, ($r7a.Unexpected -join ', '))
                $rec7a = Get-DeployRecord $sb7a
                Check ($null -ne $rec7a -and $rec7a.outcome -eq 'updated' -and $rec7a.processings.Count -eq 1 -and $rec7a.processings[0].replacedRef -eq $refProd) 'сценарий 7а: нет итога updated или replacedRef после смены вида'

                # Сценарий 7б: подмена файла новой карточки после смены вида без checkedExtensionNames -> обязательная остановка даже при согласии с риском.
                $tempKindTampered = @{ objName = 'ОтчётЦен'; title = 'Отчёт цен'; version = '2.0'; kind = 'Отчет'; content = 'tampered-kind-change'; deleted = $false; use = 'Используется'; ref = $refActiveChanged }
                $sb7b = New-Sandbox ($Name + '-s7b') -Config $deployConfig
                & $writeVerdict $sb7b $checkedKind $kitKindChange $false
                $com7b = New-ComState -TempHash 'h2' -ProdHash 'h1' -TempProcessings @($tempKindTampered) -ProdProcessings @((& $newProdActive))
                $r7b = Invoke-Script -Sandbox $sb7b -Script 'deploy.ps1' -Com $com7b -Fake $deployFakeKind -Answers ($deployAnswers + @($deployRiskAnswer))
                $out7b = $r7b.Output -join "`n"
                Check ($r7b.ExitCode -ne 0) 'сценарий 7б: подмена файла новой карточки после смены вида обязана останавливать выкладку'
                Check ($out7b -match 'в temp не та обработка, что проверял прогон' -and $out7b -match 'Изменился проверенный комплект') 'сценарий 7б: нет ожидаемого сообщения о подмене файла'
                $prodCard7b = @($r7b.ComState.bases.erp_base.processings | Where-Object { $_.ref -eq $refProd })
                Check ($prodCard7b.Count -eq 1 -and [string]$prodCard7b[0].content -ceq 'prod-old') 'сценарий 7б: рабочая карточка не должна была перезаписаться'
            }

            # Модульная проверка общей функции Resolve-CheckedProcessingCard (PSCustomObject, как из ConvertFrom-Json).
            $module = New-ContractDeployModule
            $modResult = & $module {
                param($CheckedNew, $CheckedOld, $RefDisabled, $RefActive, $RefNewDup, $DisabledHash, $ActiveHash)
                $toObj = { param($Data) (ConvertTo-Json -InputObject $Data -Depth 8) | ConvertFrom-Json }
                $nowAct = [pscustomobject]@{ ObjName = 'ОтчётЦен'; Ref = $RefActive; Use = 'Используется'; Deleted = $false; Hash = $ActiveHash }
                $nowActTampered = [pscustomobject]@{ ObjName = 'ОтчётЦен'; Ref = $RefActive; Use = 'Используется'; Deleted = $false; Hash = '00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00-00' }
                $nowNewDup = [pscustomobject]@{ ObjName = 'ОтчётЦен'; Ref = $RefNewDup; Use = 'Используется'; Deleted = $false; Hash = $nowActTampered.Hash }
                $nowActSameAsDis = [pscustomobject]@{ ObjName = 'ОтчётЦен'; Ref = $RefActive; Use = 'Используется'; Deleted = $false; Hash = $DisabledHash }
                $nowDisSwapped = [pscustomobject]@{ ObjName = 'ОтчётЦен'; Ref = $RefDisabled; Use = 'Используется'; Deleted = $false; Hash = $DisabledHash }
                $checkedSingleMod = & $toObj @{ ok = $true; processingCards = @{ $RefActive = @{ name = 'ОтчётЦен'; version = '2.0'; hash = $ActiveHash } }; processings = @{ 'ОтчётЦен' = @{ version = '2.0'; hash = $ActiveHash } } }
                $checkedKindMod = & $toObj @{ ok = $true; processingCards = @{ $RefNewDup = @{ name = 'ОтчётЦен'; version = '2.0'; hash = $ActiveHash; use = 'Используется' } }; processings = @{ 'ОтчётЦен' = @{ version = '2.0'; hash = $ActiveHash } } }
                $nowKindOk = [pscustomobject]@{ ObjName = 'ОтчётЦен'; Ref = $RefNewDup; Use = 'Используется'; Deleted = $false; Hash = $ActiveHash }
                $nowKindTamper = [pscustomobject]@{ ObjName = 'ОтчётЦен'; Ref = $RefNewDup; Use = 'Используется'; Deleted = $false; Hash = $nowActTampered.Hash }
                $vKitKindChange = & $toObj @{ kitProcessings = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $RefDisabled; ref = $RefNewDup; loadedSha256 = $ActiveHash.Replace('-', '').ToLowerInvariant(); registeredCard = ('{"use":"Используется","ref":"' + $RefNewDup + '"}') }) }
                $checkedNoCards = & $toObj @{ ok = $true; processings = @{ 'ОтчётЦен' = @{ version = '1.0'; hash = $DisabledHash } } }
                $vEmpty = & $toObj @{ kitProcessings = @() }
                $vNoSha = & $toObj @{ kitProcessings = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $RefActive }) }
                $vKitDis = & $toObj @{ kitProcessings = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $RefDisabled; loadedSha256 = $DisabledHash.Replace('-', '').ToLowerInvariant(); registeredCard = '{"use":"Отключена"}' }) }
                $vKitAct = & $toObj @{ kitProcessings = @(@{ objectName = 'ОтчётЦен'; loaded = $true; targetRef = $RefActive; loadedSha256 = $ActiveHash.Replace('-', '').ToLowerInvariant(); registeredCard = '{"use":"Используется"}' }) }
                $rNewDis = Resolve-CheckedProcessingCard -Checked $CheckedNew -Verdict $vEmpty -TempExport @{ Items = @($nowDisSwapped, $nowAct) } -ObjName 'ОтчётЦен' -TempRef $RefDisabled -NowItem $nowDisSwapped
                $rOldDis = Resolve-CheckedProcessingCard -Checked $CheckedOld -Verdict $vEmpty -TempExport @{ Items = @($nowDisSwapped, $nowAct) } -ObjName 'ОтчётЦен' -TempRef $RefDisabled -NowItem $nowDisSwapped
                $rOldKitNoSha = Resolve-CheckedProcessingCard -Checked $CheckedOld -Verdict $vNoSha -TempExport @{ Items = @($nowDisSwapped, $nowAct) } -ObjName 'ОтчётЦен' -TempRef $RefActive -NowItem $nowAct
                $rOldKitDisabled = Resolve-CheckedProcessingCard -Checked $CheckedOld -Verdict $vKitDis -TempExport @{ Items = @($nowDisSwapped, $nowAct) } -ObjName 'ОтчётЦен' -TempRef $RefDisabled -NowItem $nowDisSwapped
                $rOldKitActive = Resolve-CheckedProcessingCard -Checked $CheckedOld -Verdict $vKitAct -TempExport @{ Items = @($nowDisSwapped, $nowAct) } -ObjName 'ОтчётЦен' -TempRef $RefActive -NowItem $nowAct
                $rOldKitTamper = Resolve-CheckedProcessingCard -Checked $CheckedOld -Verdict $vKitAct -TempExport @{ Items = @($nowDisSwapped, $nowActTampered) } -ObjName 'ОтчётЦен' -TempRef $RefActive -NowItem $nowActTampered
                $rNoCardsAct = Resolve-CheckedProcessingCard -Checked $checkedNoCards -Verdict $vKitAct -TempExport @{ Items = @($nowDisSwapped, $nowAct) } -ObjName 'ОтчётЦен' -TempRef $RefActive -NowItem $nowAct
                $rNoCardsSwap = Resolve-CheckedProcessingCard -Checked $checkedNoCards -Verdict $vKitAct -TempExport @{ Items = @($nowDisSwapped, $nowAct) } -ObjName 'ОтчётЦен' -TempRef $RefDisabled -NowItem $nowDisSwapped
                $rNoCardsTamper = Resolve-CheckedProcessingCard -Checked $checkedNoCards -Verdict $vKitAct -TempExport @{ Items = @($nowDisSwapped, $nowActTampered) } -ObjName 'ОтчётЦен' -TempRef $RefActive -NowItem $nowActTampered
                $rNoCardsSameHashTamper = Resolve-CheckedProcessingCard -Checked $checkedNoCards -Verdict $vKitAct -TempExport @{ Items = @($nowDisSwapped, $nowActSameAsDis) } -ObjName 'ОтчётЦен' -TempRef $RefActive -NowItem $nowActSameAsDis
                $rNoCardsSingleContradict = Resolve-CheckedProcessingCard -Checked $checkedNoCards -Verdict $vKitAct -TempExport @{ Items = @($nowDisSwapped) } -ObjName 'ОтчётЦен' -TempRef $RefDisabled -NowItem $nowDisSwapped
                $rSingleNewDup = Resolve-CheckedProcessingCard -Checked $checkedSingleMod -Verdict $vEmpty -TempExport @{ Items = @($nowAct, $nowNewDup) } -ObjName 'ОтчётЦен' -TempRef $RefNewDup -NowItem $nowNewDup
                $rKindOk = Resolve-CheckedProcessingCard -Checked $checkedKindMod -Verdict $vKitKindChange -TempExport @{ Items = @($nowKindOk) } -ObjName 'ОтчётЦен' -TempRef $RefNewDup -NowItem $nowKindOk
                $rKindTamper = Resolve-CheckedProcessingCard -Checked $checkedKindMod -Verdict $vKitKindChange -TempExport @{ Items = @($nowKindTamper) } -ObjName 'ОтчётЦен' -TempRef $RefNewDup -NowItem $nowKindTamper
                [pscustomobject]@{ NewDis = $rNewDis; OldDis = $rOldDis; OldKitNoSha = $rOldKitNoSha; OldKitDis = $rOldKitDisabled; OldKitAct = $rOldKitActive; OldKitTamper = $rOldKitTamper; NoCardsAct = $rNoCardsAct; NoCardsSwap = $rNoCardsSwap; NoCardsTamper = $rNoCardsTamper; NoCardsSameHashTamper = $rNoCardsSameHashTamper; NoCardsSingleContradict = $rNoCardsSingleContradict; SingleNewDup = $rSingleNewDup; KindOk = $rKindOk; KindTamper = $rKindTamper }
            } $checked1 $checkedNoUseDisabled $refDisabled $refActive $refActiveChanged $disabledHash $activeHash
            Check ($null -eq $modResult.NewDis.Item -and [bool]$modResult.NewDis.HardStop -and $modResult.NewDis.Reason -match 'отключена') 'модульная проверка: use=Отключена должна отклоняться с HardStop'
            Check ($null -eq $modResult.OldDis.Item -and [bool]$modResult.OldDis.HardStop -and $modResult.OldDis.Reason -match 'несколько карточек без признака публикации') 'модульная проверка: старый снимок без use с хешем отключённой должен отклоняться с HardStop'
            Check ($null -eq $modResult.OldKitNoSha.Item -and [bool]$modResult.OldKitNoSha.HardStop) 'модульная проверка: kitProcessings без loadedSha256 должен отклоняться с HardStop'
            Check ($null -eq $modResult.OldKitDis.Item -and [bool]$modResult.OldKitDis.HardStop) 'модульная проверка: kitProcessings с registeredCard.use=Отключена должен отклоняться с HardStop'
            Check ($null -ne $modResult.OldKitAct.Item -and [string]$modResult.OldKitAct.Item.hash -eq $activeHash -and -not [bool]$modResult.OldKitAct.HardStop) 'модульная проверка: kitProcessings с валидным loadedSha256 и registeredCard.use=Используется должен подтверждать карточку'
            Check ($null -eq $modResult.OldKitTamper.Item -and [bool]$modResult.OldKitTamper.HardStop -and $modResult.OldKitTamper.Reason -match 'в temp не та обработка') 'модульная проверка: старый снимок с kitProcessings и изменённым файлом должен отклоняться с HardStop'
            Check ($null -ne $modResult.NoCardsAct.Item -and [string]$modResult.NoCardsAct.Item.hash -eq $activeHash -and -not [bool]$modResult.NoCardsAct.HardStop) 'модульная проверка: без processingCards валидный kitProcessings должен подтверждать действующий NowItem'
            Check ($null -eq $modResult.NoCardsSwap.Item -and [bool]$modResult.NoCardsSwap.HardStop) 'модульная проверка: без processingCards подменённый дубль должен отклоняться с HardStop'
            Check ($null -eq $modResult.NoCardsTamper.Item -and [bool]$modResult.NoCardsTamper.HardStop) 'модульная проверка: без processingCards изменённый файл действующей карточки должен отклоняться с HardStop'
            Check ($null -eq $modResult.NoCardsSameHashTamper.Item -and [bool]$modResult.NoCardsSameHashTamper.HardStop -and $modResult.NoCardsSameHashTamper.Reason -match 'в temp не та обработка') 'модульная проверка: без processingCards совпадение текущих хешей дублей не должно обходить kitProcessings'
            Check ($null -eq $modResult.NoCardsSingleContradict.Item -and [bool]$modResult.NoCardsSingleContradict.HardStop -and $modResult.NoCardsSingleContradict.Reason -match 'в temp не та обработка') 'модульная проверка: без processingCards противоречие единственной карточки с kitProcessings должно отклоняться с HardStop'
            Check ($null -eq $modResult.SingleNewDup.Item -and [bool]$modResult.SingleNewDup.HardStop -and $modResult.SingleNewDup.Reason -match 'прогон эту обработку не проверял') 'модульная проверка: новый действующий дубль после снимка одной карточки должен отклоняться с HardStop'
            Check ($null -ne $modResult.KindOk.Item -and [string]$modResult.KindOk.Item.hash -eq $activeHash -and -not [bool]$modResult.KindOk.HardStop) 'модульная проверка: после смены вида ref должен иметь приоритет над targetRef'
            Check ($null -eq $modResult.KindTamper.Item -and [bool]$modResult.KindTamper.HardStop -and $modResult.KindTamper.Reason -match 'в temp не та обработка') 'модульная проверка: подмена файла новой карточки после смены вида должна отклоняться с HardStop'
        }
    }
)