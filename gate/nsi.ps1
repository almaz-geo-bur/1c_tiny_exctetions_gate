#requires -Version 5.1
# ** Хлебников С.Ю. 20261217 Отдельная операция оператора. В общий выпуск и очередь действий не входит.
function Get-NsiHash {
    param([string]$Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Get-NsiPlanHash {
    param([string[]]$Rows)
    # Два флага XMLСтрока(Истина) и отсортированные сервером ключи с ПС.
    return Get-NsiHash ('truetrue' + $(if ($Rows.Count) { ($Rows -join [char]10) + [char]10 }))
}

function Read-NsiPlan {
    param([string[]]$Rows, $Rules, [string]$Digest, [int]$Reported)
    if ($Digest -cnotmatch '^[A-F0-9]{64}$' -or (Get-NsiPlanHash $Rows) -cne $Digest) { throw 'Не совпал отпечаток плана.' }
    $uid = '(?!00000000-0000-0000-0000-000000000000)[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}'
    $documentSet = @{}
    foreach ($pair in $Rules.documents) {
        if ($pair -notmatch ('^Документ\.[А-Яа-яЁёA-Za-z0-9_]+\|' + $uid + '$') -or $pair -match 'ПриходныйОрдер' -or $documentSet.ContainsKey($pair)) {
            throw 'Неверный список согласованных документов.'
        }
        $documentSet[$pair] = $true
    }
    if ($documentSet.Count -ne 8) { throw 'В поставке не восемь согласованных документов.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $docs = [Collections.Generic.List[string]]::new()
    $counts = @{}
    $catalog = 0
    $service = 0
    $links = 0
    $contracts = 0
    $objectPattern = [regex]::new(('^Объекты\|((?:Справочник|Документ)\.[\p{L}0-9_]+)\|' + $uid + '$'), 'IgnoreCase')
    $regPattern = [regex]::new(('^Регистраторы\|Документ\.РегистраторЗапасыИПотребности\|' + $uid + '$'), 'IgnoreCase')
    $linkPattern = [regex]::new(('^Диадок\|' + $uid + '\|Справочник\.Контрагенты\|' + $uid + '$'), 'IgnoreCase')
    $contractPattern = [regex]::new(('^Договоры\|Справочник\.ДоговорыКонтрагентов\|' + $uid + '$'), 'IgnoreCase')
    foreach ($row in $Rows) {
        if (-not $seen.Add($row)) { throw 'Повтор ключа в плане.' }
        $item = $objectPattern.Match($row)
        if ($item.Success) {
            $typeName = $item.Groups[1].Value
            if ($typeName.StartsWith('Документ.')) {
                $pair = $row.Substring('Объекты|'.Length)
                if (-not $documentSet.ContainsKey($pair)) { throw 'Тип документа или УИД вне согласованного списка.' }
                $docs.Add($pair)
            } elseif ($typeName.StartsWith('Справочник.') -and $Rules.catalogs -ccontains $typeName) {
                $catalog++
            } else { throw 'Неизвестный тип объекта в плане.' }
            $counts[$typeName] = 1 + [int]$counts[$typeName]
        } elseif ($regPattern.IsMatch($row)) { $service++ }
        elseif ($linkPattern.IsMatch($row)) { $links++ }
        elseif ($contractPattern.IsMatch($row)) { $contracts++ }
        else { throw 'Неизвестный состав плана. Выполнение запрещено.' }
    }
    if ($Reported -ne $catalog + $docs.Count) { throw 'Количество основных объектов отличается от анализа 1С.' }
    return [pscustomobject]@{
        Total = $Reported + $service; Catalogs = $catalog; Service = $service; Docs = $docs.ToArray()
        Objects = $Reported; Links = $links; Contracts = $contracts; Digest = $Digest
        Complete = ($docs.Count -eq 8); Counts = $counts
    }
}

function Assert-NsiWindow {
    param([string]$Identity = '')
    $now = Get-Date
    $until = Get-DeployWindowEnd $now
    if ((Test-DeployHourDenied $now) -or ($null -ne $until -and $until -lt $now.AddHours(2))) {
        throw 'Для очистки нужно не менее двух часов в разрешённом окне обновления.'
    }
    $base = $script:ProdBase
    $record = Read-CloseRecord $base
    if ($null -eq $record -or $record.status -cne 'closed' -or $record.which -ne 'Prod' -or $record.base -ine $base -or -not $record.target) {
        throw 'Сначала закройте рабочую базу из меню гейта с запретом регламентных заданий.'
    }
    $link = Connect-ClusterAgent
    try {
        $target = Get-BaseInfo $link $base $script:ProdUser $script:ProdPassword
        $live = $target.InfoBase
        if ($target.Identity -ne $record.target -or ($Identity -and $Identity -ne $target.Identity)) {
            throw 'Изменились кластер или регистрация базы.'
        }
        if (-not (Test-GateSessionLock (Get-CloseLockState $record) $live) -or
            (Get-GateSessionPeriod $live) -ne 'Active' -or -not $live.ScheduledJobsDenied -or
            $live.PermissionCode -cne $script:UnlockCode -or -not $script:UnlockCode -or
            $live.DeniedTo -lt (Get-Date).AddHours(2)) {
            throw 'Нужны действующее закрытие гейта с запасом не менее двух часов и запрет регламентных заданий.'
        }
    } finally { Close-DeployWorkerConnection $link $base }
    # Используем короткую регистрацию агента. Повторный поиск цели сам открыл бы сеанс COMConsole.
    Wait-DeploySessions -Link $link -BaseName $base -Target $target -TimeoutSec 15
    return [string]$target.Identity
}

function Read-NsiResult {
    param([string]$Dir,[string]$Mode)
    $text = [IO.File]::ReadAllText((Join-Path $Dir 'result.txt')).TrimEnd([char]13,[char]10)
    if ($text -cnotmatch '^ok\|(plan|apply)\|([0-9]+)\|([A-F0-9]{64})\|([A-F0-9]{64})$' -or $Matches[1] -cne $Mode) {
        throw "Нет успешного ответа 1С. Проверьте локальный протокол в $Dir."
    }
    $result = [pscustomobject]@{ Objects=[int]$Matches[2]; Digest=$Matches[3]; Stock=$Matches[4]; Service=0 }
    $stock = [IO.File]::ReadAllLines((Join-Path $Dir 'stock.txt'))
    if ($stock.Count -ne 6 -or (Get-NsiHash ($stock -join [char]10)) -cne $result.Stock) { throw 'Срез контроля складов повреждён.' }
    $i = 0
    foreach ($name in 'warehouses','header','lines','movements','physical','receipt_orders') {
        if ($stock[$i] -cnotmatch ('^'+$name+'\|(\d+)\|[A-F0-9]{64}$') -or
            ($i -eq 0 -and [long]$Matches[1] -ne 2) -or ($i -lt 5 -and [long]$Matches[1] -lt 1)) {
            throw 'Неполная проверка складов.'
        }
        $i++
    }
    $log = [IO.File]::ReadAllLines((Join-Path $Dir 'log.txt'))
    if (-not $log.Count) { throw 'Нет протокола 1С.' }
    if ($Mode -eq 'apply') {
        foreach ($line in $log) {
            if ($line -match '^\s*Предварительно удалено РегистраторЗапасыИПотребности:\s*([0-9,.\s]+)$') {
                $result.Service += [int]($Matches[1] -replace '\D','')
            }
        }
    }
    return $result
}

function Request-NsiApproval {
    param($Plan,[string]$Address)
    if (-not $Plan.Complete) { throw 'Для выполнения нужны ровно восемь согласованных документов.' }
    if (-not (Confirm-Ui -Question "Оператор проверил свежую полную резервную копию $Address и возможность восстановления? Копия расширений для этого не подходит." -Yes 'Полная копия проверена' -No 'Отмена' -DefaultNo)) { return $false }
    $question = "Отдельное подтверждение удаления восьми документов на $Address по типу и УИД." + [Environment]::NewLine + ($Plan.Docs -join [Environment]::NewLine)
    if (-not (Confirm-Ui -Question $question -Yes 'Подтверждаю эти 8 документов' -No 'Отмена' -DangerYes -DefaultNo)) { return $false }
    $phrase = "УДАЛИТЬ $Address $($Plan.Total) $($Plan.Digest.Substring(0,8))"
    $prompt = "Физическое удаление пакетами. Справочники $($Plan.Catalogs), документы 8, служебные регистраторы $($Plan.Service). Введите точно «$phrase»"
    return ((Read-UiText -Prompt $prompt -CancelAsNull) -ceq $phrase)
}

function Invoke-NsiClient {
    param([string]$Epf,[string]$Dir,[ValidateSet('plan','apply')][string]$Mode,
        [string]$Digest = '-', [string]$Stock = '-')
    $null = New-Item -ItemType Directory -Path $Dir -ErrorAction Stop
    $argsText = @('GateNsi1',$Dir,$script:Server,$script:ProdBase,$Mode,$Digest,$Stock) -join ';'
    $title = 'Анализ НСИ и контроль складов без удаления'
    $limit = 3600
    if ($Mode -eq 'apply') {
        $title = 'Повторная сверка, очистка и проверка складов'
        $limit = 7200
        [IO.File]::WriteAllText((Join-Path $Dir 'approved.txt'),$argsText,$Utf8Bom)
    }
    $call = Invoke-ProdClient -Epf $Epf -Parameter $argsText -DoneFile (Join-Path $Dir 'result.txt') -TimeoutSec $limit -Title $title
    if (-not $call.Done) { throw "Нет ответа 1С. Смотрите $Dir." }
    return Read-NsiResult $Dir $Mode
}

function Invoke-NsiMaintenance {
    if (-not (Test-UiCanAsk) -or $script:FakeComScript) { throw 'Запуск доступен только оператору из меню.' }
    $address = $script:Server + '\' + $script:ProdBase
    $site = Import-PowerShellDataFile -LiteralPath (Join-Path $Root 'config.site.psd1')
    $rules = $site.NsiCleanup.ContractJson | ConvertFrom-Json
    $xml = Join-Path $Root 'nsi\GateNsi.xml'
    if ($rules.addresses -inotcontains $address -or $address -match '[;"\r\n]' -or $script:RunDir -match '[;"\r\n]' -or
        $rules.sourceHash -notmatch '^[a-f0-9]{64}$' -or (Get-ToolSourceHash $xml) -ne $rules.sourceHash) {
        throw 'Не совпал адрес или состав поставки очистки. Запуск запрещён.'
    }
    $guard = [IO.File]::Open((Join-Path $deployRoot 'deploy.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        $pending = Join-Path $deployRoot 'nsi\pending.txt'
        if ((Test-Path -LiteralPath $pending) -or (Test-Path -LiteralPath (Join-Path $deployRoot 'prepared.json'))) {
            throw 'Осталась незавершённая очистка или подготовленное обновление. Сначала разберите предыдущий запуск.'
        }
        if (-not (Confirm-Ui -Question "Рассчитать план очистки НСИ на $address без записи? Проверка займёт время." -Yes 'Анализ без удаления' -No 'Отмена' -DefaultNo)) { return 'cancelled' }
        $epf = Join-Path $script:RunDir 'GateNsi.epf'
        Write-Line 'Сборка проверенной обработки в конфигураторе тестовой базы.' 'Cyan'
        $build = Invoke-Designer -BaseName $script:TempBase -Command @('/LoadExternalDataProcessorOrReportFromFiles', ('"{0}"' -f $xml), ('"{0}"' -f $epf)) -LogName 'build.log' -TimeoutSec $timeoutLoadSec -Title 'Подготовка анализа НСИ'
        if ($build.ExitCode -ne 0 -or $build.TimedOut -or -not [IO.File]::Exists($epf) -or (Get-ToolSourceHash $xml) -ne $rules.sourceHash) {
            throw 'Не удалось собрать обработку из утверждённых исходников.'
        }
        $epfHash = (Get-FileHash -LiteralPath $epf -Algorithm SHA256).Hash
        $before = Join-Path $script:RunDir 'plan'
        $reply = Invoke-NsiClient $epf $before 'plan'
        $planFile = Join-Path $before 'plan.txt'
        $plan = Read-NsiPlan ([IO.File]::ReadAllLines($planFile)) $rules $reply.Digest $reply.Objects
        $summary = @(
            "База $address. Анализ без удаления. План $($plan.Digest)"
            "К удалению $($plan.Total). Справочники $($plan.Catalogs), старые документы $($plan.Docs.Count), служебные регистраторы $($plan.Service)."
            "Дополнительно затрагиваются связи и служебные записи. Связей $($plan.Links), ключей договоров $($plan.Contracts)."
            foreach ($k in @($plan.Counts.Keys | Sort-Object)) { "$k  $($plan.Counts[$k])" }
            $plan.Docs
            "Полный состав по УИД в $planFile"
        )
        [IO.File]::WriteAllLines((Join-Path $script:RunDir 'summary.txt'),[string[]]$summary,$Utf8Bom)
        foreach ($line in $summary) { Write-Host $line }
        if (-not $plan.Complete) {
            Write-Line 'Состав восьми документов не совпал. Доступен только анализ.' 'Yellow'
            return 'warning'
        }
        if (-not (Confirm-Ui -Question "План на $address сохранён. Проверили весь список в $planFile и хотите перейти к проверке условий удаления? Всего $($plan.Total) объектов." -Yes 'Проверить условия' -No 'Завершить анализ' -DefaultNo)) { return 'completed' }
        $identity = Assert-NsiWindow
        if (-not (Request-NsiApproval $plan $address)) { return 'cancelled' }
        if ((Get-FileHash -LiteralPath $epf -Algorithm SHA256).Hash -cne $epfHash -or
            (Get-NsiPlanHash ([IO.File]::ReadAllLines($planFile))) -cne $plan.Digest) { throw 'План или обработка изменились.' }
        $null = Assert-NsiWindow $identity
        $after = Join-Path $script:RunDir 'apply'
        $attempt = [IO.File]::Open($pending, 'CreateNew', 'Write', 'None')
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes(($script:RunDir + ' ' + $plan.Digest))
            $attempt.Write($bytes,0,$bytes.Length)
            $attempt.Flush($true)
        } finally { $attempt.Dispose() }
        try {
            $result = Invoke-NsiClient $epf $after 'apply' $plan.Digest $reply.Stock
            if ($result.Objects -ne $plan.Objects -or $result.Service -ne $plan.Service -or
                $result.Digest -cne $plan.Digest -or $result.Stock -cne $reply.Stock) {
                throw 'Состав удаления или контрольные суммы не совпали с планом.'
            }
            $message = "Удалено $($plan.Total) объектов, включая $($result.Service) служебных регистраторов. Контроль складов пройден."
            [IO.File]::WriteAllText((Join-Path $script:RunDir 'completed.txt'),$message,$Utf8Bom)
            [IO.File]::Move($pending,(Join-Path $script:RunDir 'attempt.txt'))
            Write-Line $message 'Green'
            Write-Line 'Проверьте журнал и откройте базу отдельной командой гейта.' 'Yellow'
            return 'completed'
        } catch {
            Write-Line "Возможна частичная запись. Не повторяйте и не открывайте базу до проверки. Проверьте срок закрытия и $script:RunDir." 'Red'
            throw
        }
    } finally { $guard.Dispose() }
}
# ** Хлебников С.Ю. 20261217 конец
