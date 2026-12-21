#requires -Version 5.1
# Общие вспомогательные функции ядра гейта (подключается точкой из run.ps1, deploy.ps1, publish.ps1, update.ps1).
# Только функции без объявления $script:-переменных на верхнем уровне.

function Resolve-RootPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    # Явно корень скрипта: имена переменных PowerShell без учёта регистра, и локальная $root вызывающей функции
    # подменяла бы корень (было: токен для типовой искался в git\<репозиторий>\secrets).
    return (Join-Path $script:Root $Path)
}

function Get-Setting {
    param([hashtable]$Table, [string]$Key, $Default)
    if ($Table.ContainsKey($Key) -and $null -ne $Table[$Key]) { return $Table[$Key] }
    return $Default
}

function Get-MaskedLine {
    # Чувствительное - звёздочками, одной обработкой на консоль, run.log и всё, что из них собирается (отчёты, итог
    # в GitHub): пароль и код разрешения входа в ключах запуска 1С (/P, /UC) и в строке соединения (Pwd=, UC=) и
    # само значение UnlockCode, где бы оно ни встретилось, - если в нём шесть знаков и больше (короткий код вроде
    # «0» совпал бы с обычными цифрами текста; он закрыт в ключах и строке соединения).
    param([string]$Line)
    return (Protect-GateReportText -Text $Line -LiteralValues $script:MaskValues)
}

function Write-RunLog {
    param([string]$Text)
    if ($script:GateOperation -and (Get-Command Write-UiTelemetryLog -CommandType Function -ErrorAction SilentlyContinue)) {
        Write-UiTelemetryLog -Operation $script:GateOperation -Text $Text
    }
    $stamp = Get-Date -Format 'HH:mm:ss'
    [System.IO.File]::AppendAllText($script:RunLogPath, ("{0} {1}`r`n" -f $stamp, (Get-MaskedLine $Text)), $Utf8Bom)
}

function Get-GhKeyringToken {
    $gh = Get-Command gh.exe -CommandType Application -ErrorAction Stop
    $token = & $gh.Source auth token --hostname github.com 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Для гейта нужен вход GitHub CLI в профиле Windows.' }
    return ([string]$token).Trim()
}

function Assert-GateExpectedTestTarget {
    param($Config, [string]$ServerName, [string]$BaseName)
    # Дополнительная проверка конкретной пары перед запуском. Штатные запреты и привязка к кластеру остаются в силе.
    if (-not $ServerName -or -not $BaseName -or (Get-Setting $Config 'File' '') -or
        $ServerName -ine [string](Get-Setting $Config 'Server' '') -or $BaseName -ine [string](Get-Setting $Config 'Base' '')) {
        throw 'Не подтверждены адрес сервера и имя тестовой базы. Сверьте -ExpectedTestServer и -ExpectedTestBase с профилем.'
    }
}

function Get-PlainPassword {
    param([string]$PassFile)
    if ($PassFile -eq 'gh-keyring') { return (Get-GhKeyringToken) }
    if ([string]::IsNullOrWhiteSpace($PassFile)) { return '' }
    $path = Resolve-RootPath $PassFile
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Нет файла пароля: $path. Создай его: .\run.ps1 -SavePassword `"$PassFile`""
    }
    try {
        $encrypted = (Get-Content -LiteralPath $path -Raw).Trim()
        $secure = ConvertTo-SecureString -String $encrypted
    }
    catch {
        throw ("Не удалось прочитать сохранённый пароль из {0}. Проверь доступ к файлу и учётную запись Windows, под которой его сохранили. При смене пользователя или компьютера сохрани пароль заново через -SavePassword. Причина: {1}" -f $path, $_.Exception.Message)
    }
    $credential = New-Object System.Management.Automation.PSCredential('user', $secure)
    return $credential.GetNetworkCredential().Password
}

function Get-GateAdminPassword {
    param([hashtable]$Config, [string]$Server, [string]$Base, [string]$User, [string]$PassFile)
    if ([bool](Get-Setting $Config 'UseLocalCredentialManager' $false)) {
        if (-not (Get-Command Get-LocalGatePassword -CommandType Function -ErrorAction SilentlyContinue)) {
            . (Join-Path $script:Root 'local-credential.ps1')
        }
        return (Get-LocalGatePassword -Server $Server -Base $Base -User $User)
    }
    return (Get-PlainPassword $PassFile)
}

function Get-ToolSourceHash {
    # Отпечаток выгрузки обработки в файлы: <Имя>.xml и папка <Имя>, путь и хеш каждого файла.
    # Единая реализация для run.ps1 и deploy.ps1.
    param([string]$Xml)
    $sourceRoot = Split-Path -Parent $Xml
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $files = @(Get-Item -LiteralPath $Xml)
    $dir = Join-Path $sourceRoot ([System.IO.Path]::GetFileNameWithoutExtension($Xml))
    if (Test-Path -LiteralPath $dir) { $files += @(Get-ChildItem -LiteralPath $dir -Recurse -File) }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($file in @($files | Sort-Object FullName)) {
        $relative = $file.FullName.Substring($sourceRoot.Length + 1).Replace('\', '/')
        $lines.Add(('{0}={1}' -f $relative, [System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($file.FullName))).Replace('-', '')))
    }
    return [System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($lines -join "`n")))).Replace('-', '')
}

function Assert-GateControlHost {
    param([hashtable]$Profile, [string]$InstallRoot, [switch]$Deploy)
    $controller = [string]$Profile['GateControlHost']
    if ($controller -and $controller -ine $env:COMPUTERNAME) {
        throw ("Этот профиль разрешено запускать только на компьютере {0}." -f $controller)
    }
    $pinPath = Join-Path $InstallRoot 'stand-only.psd1'
    if (-not (Test-Path -LiteralPath $pinPath -PathType Leaf)) { return }
    $pin = Import-PowerShellDataFile -LiteralPath $pinPath
    if ($Deploy -or $env:COMPUTERNAME -ine $pin.HostName -or $Profile.Server -ine 'localhost' -or
        -not $pin.Base -or $Profile.Base -ine $pin.Base -or $Profile['File'] -or $Profile['ProdBase'] -or
        $Profile['ClusterAgent'] -or $Profile['UseLocalCredentialManager'] -or $Profile['ReleaseJobsLock']) {
        throw 'Для локального стенда разрешены только проверки закреплённой локальной базы без выкладки.'
    }
    foreach ($key in @('UpdateRepo','RunFilesRepo','RunReportRepo','ExtensionsRepo','TypicalRepo','DeliveryWorkerRepo','ErpUpdateBackupDir','GitHubTokenPassFile')) {
        $Profile[$key] = ''
    }
    foreach ($key in @('RunProgressToGit','PublishOperations','DeliveryAutoMerge','ErpUpdatePostGitSync')) { $Profile[$key] = $false }
    $Profile['PriorityCanaryUsers'] = @()
    $Profile['AutoTerminateTempUsers'] = @()
    $Profile['SelfCheckBgWorkers'] = 0
    $Profile['OnSessions'] = 'Exit'
}

function Test-GateAllowedTestBaseName {
    # Проверяет, что имя базы допустимо для операций с тестовой базой:
    # не входит в ForbiddenBases и ProdBase, и либо совпадает с $Pattern, либо указано в AllowedTestBases.
    param(
        [string]$BaseName,
        [hashtable]$Config,
        [string]$Pattern = 'temp|test|copy|tmp|dev|sandbox|stand|тест|копи|стенд|песочниц'
    )
    if ([string]::IsNullOrWhiteSpace($BaseName)) { return $false }
    $normalized = $BaseName.Trim()
    foreach ($item in @(Get-Setting $Config 'ForbiddenBases' @() | Where-Object { $_ })) {
        if ($normalized -ieq ([string]$item).Trim()) { return $false }
    }
    $prod = ([string](Get-Setting $Config 'ProdBase' '')).Trim()
    if ($prod -and ($normalized -ieq $prod)) { return $false }
    if ($normalized -match $Pattern) { return $true }
    foreach ($allowed in @(Get-Setting $Config 'AllowedTestBases' @() | Where-Object { $_ })) {
        if ($normalized -ieq ([string]$allowed).Trim()) { return $true }
    }
    return $false
}

function Get-SessionAppName {
    param([string]$App)
    switch ($App) {
        'BackgroundJob' { return 'фоновое задание' }
        '1CV8C' { return 'тонкий клиент' }
        '1CV8' { return 'толстый клиент' }
        'Designer' { return 'конфигуратор' }
        'WebClient' { return 'веб-клиент' }
        'COMConnection' { return 'COM-соединение' }
        'WSConnection' { return 'веб-сервис' }
        'HTTPServiceConnection' { return 'HTTP-сервис' }
        'SrvrConsole' { return 'консоль кластера' }
        default { return $App }
    }
}

function Format-ClusterSession {
    param($Session)
    $started = ''
    try { $started = [string]$Session.StartedAt } catch { $started = '' }
    if (-not $started) { $started = 'не указано' }
    $text = "сеанс {0}: {1}, с {2}" -f $Session.SessionID, (Get-SessionAppName ([string]$Session.AppID)), $started
    $user = ''
    $computer = ''
    try { $user = [string]$Session.userName } catch { $user = '' }
    try { $computer = [string]$Session.Host } catch { $computer = '' }
    if ($user) { $text += (", пользователь {0}" -f $user) }
    if ($computer) { $text += (", компьютер {0}" -f $computer) }
    return $text
}

# Один каталог на пару «сервер и тестовая база», независимо от компьютера оператора.
function Get-GateExchangeDir {
    param([hashtable]$Settings)
    $dir = [string](Get-Setting $Settings 'GateExchangeDir' '')
    if (-not $dir) { return '' }
    $target = [string](Get-Setting $Settings 'GateExchangeBase' '')
    $hosts = @(Get-Setting $Settings 'GateExchangeServers' @())
    if (-not $target -or -not $hosts.Count -or -not [IO.Path]::IsPathRooted($dir)) {
        throw 'Для общей папки гейта укажите полный путь, тестовую базу и допустимые имена сервера.'
    }
    if ($target -ine [string](Get-Setting $Settings 'Base' '')) { return '' }
    if ($hosts -notcontains [string](Get-Setting $Settings 'Server' '')) {
        throw 'Сервер тестовой базы не совпадает с настройкой общей папки гейта.'
    }
    return $dir
}

function Enter-GateTransfer {
    param([string]$Directory)
    if (-not $Directory) { return $null }
    # Важен открытый дескриптор SMB, а не наличие файла. Удалять файл при завершении нельзя.
    try {
        return [IO.File]::Open((Join-Path $Directory 'transfer.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    }
    catch {
        throw "Занят общий каталог гейта или нет доступа к нему ($Directory). Дождитесь окончания обновления или загрузки из Git. Операция не начата."
    }
}

function Save-GateExchangeAction {
    param([string]$Directory, [string]$RunDirectory, $Package)
    if (-not $Directory -or $null -eq $Package) { return }
    $hash = ([string]$Package.sha256).ToUpperInvariant()
    if ($hash -cnotmatch '^[A-F0-9]{64}$') { throw 'Не задана контрольная сумма проверенных действий.' }
    $path = Join-Path $Directory ($hash + '.epf')
    if (-not [IO.File]::Exists($path)) {
        $tmp = Join-Path $Directory ([guid]::NewGuid().ToString('N') + '.tmp')
        try {
            [IO.File]::Copy((Join-Path $RunDirectory 'actions\ДействияПослеОбновления.epf'), $tmp)
            if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash -cne $hash) { throw 'Не совпадает контрольная сумма действий.' }
            [IO.File]::Move($tmp,$path)
        } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
    }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $hash) { throw 'В общей папке другая контрольная сумма действий.' }
}

function Get-GateTargetDigest {
    param([string]$Identity)
    if (-not $Identity) { return '' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Identity))).Replace('-','') }
    finally { $sha.Dispose() }
}

function Assert-GateRunServer {
    param([hashtable]$Settings, $Verdict, [string]$VerdictPath, [string]$Identity)
    $source = [string]$Verdict.server
    $server = [string]$Settings.Server
    $proof = ''
    if ($Verdict.PSObject.Properties['targetDigest']) { $proof = [string]$Verdict.targetDigest }
    if ($server -ieq $source) {
        if ($proof -and $proof -ine (Get-GateTargetDigest $Identity)) { throw 'Изменилась регистрация проверенной базы.' }
        return
    }
    # Совпадения IP, имени базы или настроенного псевдонима недостаточно.
    $hosts = @(Get-Setting $Settings 'GateExchangeServers' @())
    $pin = [string](Get-Setting $Settings 'GateExchangeTarget' '')
    if (-not $source -or $source -notin $hosts -or $server -notin $hosts -or
        $pin -notmatch '^[A-F0-9]{64}$' -or $pin -ine (Get-GateTargetDigest $Identity) -or
        [string]$Settings.Base -ine [string](Get-Setting $Settings 'GateExchangeBase' '') -or
        $Verdict.baseKey -ine $Settings.Base -or -not $Verdict.checkedState.ok -or $Verdict.checkedState.base -ine $Settings.Base) {
        throw 'Прогон выполнен на другом сервере. Регистрация тестовой базы не подтверждена.'
    }
    if ($proof) {
        if ($proof -ine $pin) { throw 'Прогон выполнен на другой регистрации тестовой базы.' }
        return
    }
    # Только для итогов, полученных до появления targetDigest, сверяем исходный файл целиком.
    $earlier = Get-Setting $Settings 'GateExchangeEarlier' @{}
    $expected = [string]$earlier[[string]$Verdict.runId]
    if ($expected -notmatch '^[A-F0-9]{64}$' -or (Get-FileHash -LiteralPath $VerdictPath -Algorithm SHA256).Hash -ine $expected) {
        throw 'Прогон выполнен на другом сервере. Нет подтверждения для этого файла итога.'
    }
}

function Test-GatePidAlive {
    param([string]$PidText, [string]$StartText = '', [int[]]$ExcludePids = @())
    $procId = 0
    if (-not [int]::TryParse([string]$PidText.Trim(), [ref]$procId) -or $procId -le 0) { return $false }
    if ($ExcludePids -contains $procId) { return $false }
    $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
    if ($null -eq $proc) { return $false }
    if ([string]::IsNullOrWhiteSpace($StartText)) { return $true }
    try {
        $actualStart = $proc.StartTime
        if ($actualStart.ToString('o') -eq $StartText.Trim()) { return $true }
        $expected = [datetimeoffset]::MinValue
        if ([datetimeoffset]::TryParse($StartText.Trim(), [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$expected)) {
            return ([Math]::Abs(($actualStart.ToUniversalTime() - $expected.UtcDateTime).TotalMilliseconds) -lt 50)
        }
        return $false
    }
    catch {
        # Нет доступа к времени запуска чужого процесса - считаем его живым.
        return $true
    }
}

function Get-GateParentProcessId {
    try {
        if (-not ('GateNativeProcess' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

public static class GateNativeProcess {
    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_BASIC_INFORMATION {
        public IntPtr ExitStatus;
        public IntPtr PebBaseAddress;
        public IntPtr AffinityMask;
        public IntPtr BasePriority;
        public IntPtr UniqueProcessId;
        public IntPtr InheritedFromUniqueProcessId;
    }

    [DllImport("ntdll.dll")]
    private static extern int NtQueryInformationProcess(
        IntPtr processHandle,
        int processInformationClass,
        out PROCESS_BASIC_INFORMATION processInformation,
        int processInformationLength,
        out int returnLength);

    public static int GetParentPid() {
        PROCESS_BASIC_INFORMATION pbi = new PROCESS_BASIC_INFORMATION();
        int retLen;
        int status = NtQueryInformationProcess(Process.GetCurrentProcess().Handle, 0, out pbi, Marshal.SizeOf(pbi), out retLen);
        if (status != 0) { return 0; }
        return pbi.InheritedFromUniqueProcessId.ToInt32();
    }
}
'@ -ErrorAction Stop
        }
        return [int][GateNativeProcess]::GetParentPid()
    }
    catch {
        return 0
    }
}

function Find-GateLocalActiveOperation {
    param([string]$RunsRoot, [string]$DeployRoot = '', [int[]]$ExcludePids = @($PID))
    $markerRoots = New-Object System.Collections.Generic.List[string]
    if ($RunsRoot) { $markerRoots.Add($RunsRoot) }
    if ($DeployRoot -and ($markerRoots -notcontains $DeployRoot)) { $markerRoots.Add($DeployRoot) }
    foreach ($markerRoot in $markerRoots) {
        if (-not (Test-Path -LiteralPath $markerRoot)) { continue }
        foreach ($marker in @(Get-ChildItem -LiteralPath $markerRoot -Filter 'active-run.*.pid' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            try {
                $raw = [System.IO.File]::ReadAllText($marker.FullName, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF).Trim()
                if (-not $raw) { continue }
                $parts = $raw.Split('|')
                if ($parts.Count -lt 3) { continue }
                $startPart = if ($parts.Count -ge 4) { $parts[3] } else { '' }
                if (Test-GatePidAlive -PidText $parts[2] -StartText $startPart -ExcludePids $ExcludePids) {
                    $label = if ($parts[1]) { $parts[1] } else { $marker.Name }
                    $detailText = if ($parts[0] -eq 'run') {
                        "прогон {0}, PID {1}" -f $label, $parts[2]
                    } else {
                        "операция {0} ({1}, PID {2})" -f $parts[0], $label, $parts[2]
                    }
                    return [pscustomobject]@{
                        Path      = $marker.FullName
                        Mode      = $parts[0]
                        Label     = $label
                        Pid       = [int]$parts[2]
                        StartTime = $startPart
                        Detail    = $detailText
                    }
                }
            }
            catch { }
        }
    }
    return $null
}

function Test-GateFileLockHeld {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $stream = [IO.File]::Open($Path, 'Open', 'ReadWrite', 'None')
        $stream.Dispose()
        return $false
    }
    catch [IO.IOException] {
        $hr = $_.Exception.HResult
        return ($hr -eq -2147024864 -or $hr -eq -2147024863)
    }
    catch {
        return $false
    }
}

function Test-GateTransferHeld {
    param([string]$Directory)
    if ([string]::IsNullOrWhiteSpace($Directory)) { return $false }
    return (Test-GateFileLockHeld (Join-Path $Directory 'transfer.lock'))
}

function Get-GateParentDeployMarker {
    param([string]$DeployRoot, [switch]$InProcess)
    if ([string]::IsNullOrWhiteSpace($DeployRoot)) { return $null }
    $allowedModes = @('GitImport', 'Delivery', 'ErpUpdateTemp', 'Rollback', 'Deploy', 'Prepare', 'ApplyPrepared', 'Resume')
    $parentPid = if ($InProcess) { $PID } else { Get-GateParentProcessId }
    if ($parentPid -le 0) { return $null }
    $markerPath = Join-Path $DeployRoot ('active-run.{0}.pid' -f $parentPid)
    if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($markerPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF).Trim()
        $parts = $raw.Split('|')
        if ($parts.Count -lt 4) { return $null }
        $mode = $parts[0]
        $pidText = $parts[2]
        $startText = $parts[3]
        if ($allowedModes -notcontains $mode) { return $null }
        $parsedPid = 0
        if (-not [int]::TryParse($pidText, [ref]$parsedPid) -or $parsedPid -ne $parentPid) { return $null }
        if (-not (Test-GatePidAlive -PidText $pidText -StartText $startText)) { return $null }
        if (-not $InProcess) {
            $parentStart = [datetimeoffset]::MinValue
            if (-not [datetimeoffset]::TryParse($startText, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parentStart)) { return $null }
            $selfStart = (Get-Process -Id $PID).StartTime.ToUniversalTime()
            if ($parentStart.UtcDateTime -gt $selfStart.AddSeconds(1)) { return $null }
        }
        return [pscustomobject]@{
            Path      = $markerPath
            Mode      = $mode
            Label     = $parts[1]
            Pid       = $parentPid
            StartTime = $startText
        }
    }
    catch {
        return $null
    }
}
