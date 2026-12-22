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

function Test-DesignerBusy {
    # Пакетный конфигуратор не подключился: конфигурация базы открыта в другом конфигураторе.
    param([string[]]$Lines)
    # ** Хлебников С.Ю. 20261123 Распознавать блокировку независимо от регистра, переносов и формулировки журнала 1С.
    return (($Lines -join ' ') -match '(?i)уже\s+работает\s+конфигуратор|уже\s+открыта\s+конфигуратором|ошибка\s+блокировки\s+информационной\s+базы\s+для\s+конфигурирования')
    # ** Хлебников С.Ю. 20261123 конец
}

function Test-GateExtensionMissing {
    param($Result, [string]$Extension)
    if ($Result.ExitCode -eq 0 -or $Result.TimedOut -or -not $Extension) { return $false }
    # Сообщения о ненайденном файле или другом расширении не разрешают загрузку.
    $namePattern = '["«'']?' + [regex]::Escape($Extension) + '["»'']?'
    $extPattern = 'расширение(?:\s+конфигурации)?(?:\s+с\s+именем)?\s+' + $namePattern
    $missingPattern = '^\s*(?:' + $extPattern + '\s+не найдено?|не найдено?\s+' + $extPattern + ')[.!]?\s*$'
    return [bool]($Result.Lines -match $missingPattern)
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

function Initialize-GateNativeLock {
    if ('GateNativeLock' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public sealed class GateChildProcess : IDisposable {
    private IntPtr _processHandle;
    private int _exitCode;
    private bool _exited;

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    internal GateChildProcess(int pid, IntPtr processHandle) {
        Id = pid;
        _processHandle = processHandle;
    }

    public int Id { get; private set; }
    public int ExitCode { get { return _exitCode; } }

    public void WaitForExit() {
        if (_exited || _processHandle == IntPtr.Zero) { return; }
        uint wait = WaitForSingleObject(_processHandle, uint.MaxValue);
        if (wait == uint.MaxValue) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
        uint code;
        if (!GetExitCodeProcess(_processHandle, out code)) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
        _exitCode = unchecked((int)code);
        _exited = true;
    }

    public void Dispose() {
        if (_processHandle != IntPtr.Zero) {
            CloseHandle(_processHandle);
            _processHandle = IntPtr.Zero;
        }
    }
}

public static class GateNativeLock {
    private const uint DUPLICATE_SAME_ACCESS = 0x00000002;
    private const uint HANDLE_FLAG_INHERIT = 0x00000001;
    private const uint EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
    private const uint STARTF_USESTDHANDLES = 0x00000100;
    private const uint FILE_SHARE_READ = 0x00000001;
    private const uint FILE_SHARE_WRITE = 0x00000002;
    private const uint FILE_SHARE_DELETE = 0x00000004;
    private const uint OPEN_EXISTING = 3;
    private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
    private const uint FILE_TYPE_DISK = 0x0001;
    private const uint FILE_TYPE_PIPE = 0x0003;
    private const int STD_INPUT_HANDLE = -10;
    private const int STD_OUTPUT_HANDLE = -11;
    private const int STD_ERROR_HANDLE = -12;
    private static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);
    private static readonly IntPtr PROC_THREAD_ATTRIBUTE_HANDLE_LIST = new IntPtr(0x00020002);

    [StructLayout(LayoutKind.Sequential)]
    private struct FILETIME {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BY_HANDLE_FILE_INFORMATION {
        public uint dwFileAttributes;
        public FILETIME ftCreationTime;
        public FILETIME ftLastAccessTime;
        public FILETIME ftLastWriteTime;
        public uint dwVolumeSerialNumber;
        public uint nFileSizeHigh;
        public uint nFileSizeLow;
        public uint nNumberOfLinks;
        public uint nFileIndexHigh;
        public uint nFileIndexLow;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFO {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public uint dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct STARTUPINFOEX {
        public STARTUPINFO StartupInfo;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION {
        public IntPtr hProcess;
        public IntPtr hThread;
        public uint dwProcessId;
        public uint dwThreadId;
    }

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DuplicateHandle(
        IntPtr hSourceProcessHandle,
        IntPtr hSourceHandle,
        IntPtr hTargetProcessHandle,
        out IntPtr lpTargetHandle,
        uint dwDesiredAccess,
        bool bInheritHandle,
        uint dwOptions);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetHandleInformation(IntPtr hObject, out uint lpdwFlags);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetHandleInformation(IntPtr hObject, uint dwMask, uint dwFlags);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll")]
    private static extern uint GetFileType(IntPtr hFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(IntPtr hFile, out BY_HANDLE_FILE_INFORMATION lpFileInformation);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateFileW(
        string lpFileName,
        uint dwDesiredAccess,
        uint dwShareMode,
        IntPtr lpSecurityAttributes,
        uint dwCreationDisposition,
        uint dwFlagsAndAttributes,
        IntPtr hTemplateFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(
        IntPtr lpAttributeList,
        int dwAttributeCount,
        int dwFlags,
        ref IntPtr lpSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(
        IntPtr lpAttributeList,
        uint dwFlags,
        IntPtr Attribute,
        IntPtr lpValue,
        IntPtr cbSize,
        IntPtr lpPreviousValue,
        IntPtr lpReturnSize);

    [DllImport("kernel32.dll")]
    private static extern void DeleteProcThreadAttributeList(IntPtr lpAttributeList);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(
        string lpApplicationName,
        StringBuilder lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref STARTUPINFOEX lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation);

    public static IntPtr DuplicateInheritable(SafeFileHandle source) {
        if (source == null || source.IsInvalid || source.IsClosed) {
            throw new ArgumentException("Invalid lock handle.");
        }
        bool added = false;
        try {
            source.DangerousAddRef(ref added);
            IntPtr cur = GetCurrentProcess();
            IntPtr dup;
            if (!DuplicateHandle(cur, source.DangerousGetHandle(), cur, out dup, 0, true, DUPLICATE_SAME_ACCESS)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            return dup;
        }
        finally {
            if (added) { source.DangerousRelease(); }
        }
    }

    public static void CloseNativeHandle(IntPtr handle) {
        if (handle != IntPtr.Zero && handle != INVALID_HANDLE_VALUE) {
            CloseHandle(handle);
        }
    }

    public static bool ClearInheritAndVerifyIdentity(IntPtr handle, string expectedPath) {
        if (handle == IntPtr.Zero || handle == INVALID_HANDLE_VALUE || string.IsNullOrWhiteSpace(expectedPath)) {
            return false;
        }
        BY_HANDLE_FILE_INFORMATION actualInfo;
        if (!GetFileInformationByHandle(handle, out actualInfo)) {
            return false;
        }
        IntPtr checkHandle = CreateFileW(
            expectedPath,
            0,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            IntPtr.Zero,
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS,
            IntPtr.Zero);
        if (checkHandle == INVALID_HANDLE_VALUE) {
            return false;
        }
        try {
            BY_HANDLE_FILE_INFORMATION expectedInfo;
            if (!GetFileInformationByHandle(checkHandle, out expectedInfo)) {
                return false;
            }
            if (actualInfo.dwVolumeSerialNumber != expectedInfo.dwVolumeSerialNumber ||
                actualInfo.nFileIndexHigh != expectedInfo.nFileIndexHigh ||
                actualInfo.nFileIndexLow != expectedInfo.nFileIndexLow) {
                return false;
            }
        }
        finally {
            CloseHandle(checkHandle);
        }
        if (!SetHandleInformation(handle, HANDLE_FLAG_INHERIT, 0)) {
            return false;
        }
        return true;
    }

    private static IntPtr GetInheritableStdHandle(int id, out bool isRedirected) {
        isRedirected = false;
        IntPtr h = GetStdHandle(id);
        if (h == IntPtr.Zero || h == INVALID_HANDLE_VALUE) { return IntPtr.Zero; }
        uint flags;
        if (!GetHandleInformation(h, out flags) || (flags & HANDLE_FLAG_INHERIT) == 0) { return IntPtr.Zero; }
        uint fileType = GetFileType(h);
        if (fileType == FILE_TYPE_PIPE || fileType == FILE_TYPE_DISK) { isRedirected = true; }
        return h;
    }

    private static void AddUniqueHandle(List<IntPtr> list, IntPtr h) {
        if (h == IntPtr.Zero || h == INVALID_HANDLE_VALUE) { return; }
        if (!list.Contains(h)) { list.Add(h); }
    }

    public static GateChildProcess StartProcessWithInheritedHandles(
        string filePath,
        string argumentLine,
        string workingDirectory,
        IntPtr[] lockHandles) {
        List<IntPtr> handles = new List<IntPtr>();
        if (lockHandles != null) {
            foreach (IntPtr lh in lockHandles) { AddUniqueHandle(handles, lh); }
        }
        bool inRedir, outRedir, errRedir;
        IntPtr hIn = GetInheritableStdHandle(STD_INPUT_HANDLE, out inRedir);
        IntPtr hOut = GetInheritableStdHandle(STD_OUTPUT_HANDLE, out outRedir);
        IntPtr hErr = GetInheritableStdHandle(STD_ERROR_HANDLE, out errRedir);
        bool useStdHandles = (inRedir || outRedir || errRedir);
        if (useStdHandles) {
            AddUniqueHandle(handles, hIn);
            AddUniqueHandle(handles, hOut);
            AddUniqueHandle(handles, hErr);
        }
        IntPtr attrSize = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attrSize);
        if (attrSize == IntPtr.Zero) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
        IntPtr attrList = Marshal.AllocHGlobal(attrSize);
        IntPtr handleBuf = IntPtr.Zero;
        bool attrInitialized = false;
        try {
            if (!InitializeProcThreadAttributeList(attrList, 1, 0, ref attrSize)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            attrInitialized = true;
            IntPtr[] handleArr = handles.ToArray();
            int bufBytes = handleArr.Length * IntPtr.Size;
            handleBuf = Marshal.AllocHGlobal(bufBytes);
            Marshal.Copy(handleArr, 0, handleBuf, handleArr.Length);
            if (!UpdateProcThreadAttribute(attrList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handleBuf, new IntPtr(bufBytes), IntPtr.Zero, IntPtr.Zero)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            STARTUPINFOEX si = new STARTUPINFOEX();
            si.StartupInfo.cb = Marshal.SizeOf(typeof(STARTUPINFOEX));
            si.lpAttributeList = attrList;
            if (useStdHandles) {
                si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
                si.StartupInfo.hStdInput = hIn;
                si.StartupInfo.hStdOutput = hOut;
                si.StartupInfo.hStdError = hErr;
            }
            StringBuilder cmd = new StringBuilder();
            cmd.Append('"').Append(filePath).Append('"');
            if (!string.IsNullOrEmpty(argumentLine)) {
                cmd.Append(' ').Append(argumentLine);
            }
            PROCESS_INFORMATION pi;
            string cwd = string.IsNullOrEmpty(workingDirectory) ? null : workingDirectory;
            uint creationFlags = EXTENDED_STARTUPINFO_PRESENT | (useStdHandles ? 0x08000000u : 0u);
            if (!CreateProcessW(filePath, cmd, IntPtr.Zero, IntPtr.Zero, true, creationFlags, IntPtr.Zero, cwd, ref si, out pi)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            if (pi.hThread != IntPtr.Zero) { CloseHandle(pi.hThread); }
            return new GateChildProcess(unchecked((int)pi.dwProcessId), pi.hProcess);
        }
        finally {
            if (attrInitialized) { DeleteProcThreadAttributeList(attrList); }
            if (handleBuf != IntPtr.Zero) { Marshal.FreeHGlobal(handleBuf); }
            if (attrList != IntPtr.Zero) { Marshal.FreeHGlobal(attrList); }
        }
    }
}
'@ -ErrorAction Stop
}

function Start-GateProcessWithLocks {
    param(
        [string]$FilePath,
        [string]$ArgumentLine,
        [string]$WorkingDirectory = '',
        $RunLockStream = $null,
        $TransferLockStream = $null
    )
    $prevRun = [Environment]::GetEnvironmentVariable('CI_GATE_RUN_LOCK_HANDLE', 'Process')
    $prevTransfer = [Environment]::GetEnvironmentVariable('CI_GATE_TRANSFER_LOCK_HANDLE', 'Process')
    $dupRun = [IntPtr]::Zero
    $dupTransfer = [IntPtr]::Zero
    try {
        if ($null -eq $RunLockStream -and $null -eq $TransferLockStream) {
            [Environment]::SetEnvironmentVariable('CI_GATE_RUN_LOCK_HANDLE', $null, 'Process')
            [Environment]::SetEnvironmentVariable('CI_GATE_TRANSFER_LOCK_HANDLE', $null, 'Process')
            $isRedir = $false
            try { $isRedir = [Console]::IsOutputRedirected -or [Console]::IsErrorRedirected } catch { $isRedir = $false }
            if ($isRedir) {
                return (Start-GateProcess -FilePath $FilePath -ArgumentLine $ArgumentLine -WorkingDirectory $WorkingDirectory -Console -NoWindow)
            }
            if ($WorkingDirectory) {
                return (Start-Process -FilePath $FilePath -ArgumentList $ArgumentLine -WorkingDirectory $WorkingDirectory -NoNewWindow -PassThru)
            }
            return (Start-Process -FilePath $FilePath -ArgumentList $ArgumentLine -NoNewWindow -PassThru)
        }
        Initialize-GateNativeLock
        $list = New-Object 'System.Collections.Generic.List[IntPtr]'
        if ($null -ne $RunLockStream) {
            $dupRun = [GateNativeLock]::DuplicateInheritable($RunLockStream.SafeFileHandle)
            $list.Add($dupRun)
            [Environment]::SetEnvironmentVariable('CI_GATE_RUN_LOCK_HANDLE', $dupRun.ToInt64().ToString([System.Globalization.CultureInfo]::InvariantCulture), 'Process')
        }
        else {
            [Environment]::SetEnvironmentVariable('CI_GATE_RUN_LOCK_HANDLE', $null, 'Process')
        }
        if ($null -ne $TransferLockStream) {
            $dupTransfer = [GateNativeLock]::DuplicateInheritable($TransferLockStream.SafeFileHandle)
            $list.Add($dupTransfer)
            [Environment]::SetEnvironmentVariable('CI_GATE_TRANSFER_LOCK_HANDLE', $dupTransfer.ToInt64().ToString([System.Globalization.CultureInfo]::InvariantCulture), 'Process')
        }
        else {
            [Environment]::SetEnvironmentVariable('CI_GATE_TRANSFER_LOCK_HANDLE', $null, 'Process')
        }
        return [GateNativeLock]::StartProcessWithInheritedHandles($FilePath, $ArgumentLine, $WorkingDirectory, $list.ToArray())
    }
    finally {
        [Environment]::SetEnvironmentVariable('CI_GATE_RUN_LOCK_HANDLE', $prevRun, 'Process')
        [Environment]::SetEnvironmentVariable('CI_GATE_TRANSFER_LOCK_HANDLE', $prevTransfer, 'Process')
        if ($dupRun -ne [IntPtr]::Zero -or $dupTransfer -ne [IntPtr]::Zero) {
            Initialize-GateNativeLock
            if ($dupRun -ne [IntPtr]::Zero) { [GateNativeLock]::CloseNativeHandle($dupRun) }
            if ($dupTransfer -ne [IntPtr]::Zero) { [GateNativeLock]::CloseNativeHandle($dupTransfer) }
        }
    }
}

function Take-GateInheritedLock {
    param([string]$HandleText, [string]$ExpectedPath)
    if ([string]::IsNullOrWhiteSpace($HandleText) -or [string]::IsNullOrWhiteSpace($ExpectedPath)) { return $null }
    [long]$raw = 0
    if (-not [long]::TryParse($HandleText.Trim(), [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$raw) -or $raw -le 0) {
        return $null
    }
    try {
        Initialize-GateNativeLock
        $ptr = [IntPtr]$raw
        if (-not [GateNativeLock]::ClearInheritAndVerifyIdentity($ptr, $ExpectedPath)) {
            return $null
        }
        $sfh = New-Object Microsoft.Win32.SafeHandles.SafeFileHandle ($ptr, $true)
        return (New-Object System.IO.FileStream ($sfh, [System.IO.FileAccess]::ReadWrite))
    }
    catch {
        return $null
    }
}

#region Фоновый запуск процессов без захвата фокуса (скрытый рабочий стол и CREATE_NO_WINDOW)

function Initialize-GateBackgroundHost {
    if ('GateBackgroundHost' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public sealed class GateModalWindowInfo {
    public IntPtr Hwnd { get; set; }
    public int Pid { get; set; }
    public string ClassName { get; set; }
    public string Title { get; set; }
    public string Text { get; set; }
}

public sealed class GateStartedProcessInfo {
    public Process Process { get; set; }
    public StreamReader StandardOutput { get; set; }
}

public static class GateBackgroundHost {
    private const uint CREATE_SUSPENDED = 0x00000004;
    private const uint CREATE_NO_WINDOW = 0x08000000;
    private const uint CREATE_UNICODE_ENVIRONMENT = 0x00000400;
    private const uint STARTF_USESHOWWINDOW = 0x00000001;
    private const uint STARTF_USESTDHANDLES = 0x00000100;
    private const uint DESKTOP_ALL_ACCESS = 0x000F01FF;
    private const int UOI_NAME = 2;
    private const uint HANDLE_FLAG_INHERIT = 0x00000001;
    private const uint TH32CS_SNAPPROCESS = 0x00000002;
    private const int GWL_STYLE = -16;
    private const long WS_POPUP = 0x80000000L;
    private const long DS_MODALFRAME = 0x00000080L;
    private const long WS_MINIMIZE = 0x20000000L;
    private static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFO {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public uint dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION {
        public IntPtr hProcess;
        public IntPtr hThread;
        public uint dwProcessId;
        public uint dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SECURITY_ATTRIBUTES {
        public int nLength;
        public IntPtr lpSecurityDescriptor;
        public int bInheritHandle;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PROCESSENTRY32W {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr GetProcessWindowStation();

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetUserObjectInformationW(IntPtr hObj, int nIndex, StringBuilder pvInfo, uint nLength, out uint lpnLengthNeeded);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateDesktopW(string lpszDesktop, string lpszDevice, IntPtr pDevmode, int dwFlags, uint dwDesiredAccess, IntPtr lpsa);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr OpenDesktopW(string lpszDesktop, int dwFlags, bool fInherit, uint dwDesiredAccess);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool CloseDesktop(IntPtr hDesktop);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool EnumDesktopWindows(IntPtr hDesktop, EnumWindowsProc lpfn, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool EnumChildWindows(IntPtr hWndParent, EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowTextW(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassNameW(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW", SetLastError = true)]
    private static extern IntPtr GetWindowLongPtr64(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW", SetLastError = true)]
    private static extern int GetWindowLong32(IntPtr hWnd, int nIndex);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(
        string lpApplicationName,
        StringBuilder lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint ResumeThread(IntPtr hThread);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateProcess(IntPtr hProcess, uint uExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CreatePipe(out IntPtr hReadPipe, out IntPtr hWritePipe, ref SECURITY_ATTRIBUTES lpPipeAttributes, uint nSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetHandleInformation(IntPtr hObject, uint dwMask, uint dwFlags);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32FirstW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32NextW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

    private static long GetWindowStyle(IntPtr hWnd) {
        if (IntPtr.Size == 8) {
            return GetWindowLongPtr64(hWnd, GWL_STYLE).ToInt64();
        }
        return GetWindowLong32(hWnd, GWL_STYLE);
    }

    public static string GetCurrentWindowStationName() {
        IntPtr hSta = GetProcessWindowStation();
        if (hSta == IntPtr.Zero) { return "WinSta0"; }
        uint needed = 0;
        StringBuilder sb = new StringBuilder(256);
        if (!GetUserObjectInformationW(hSta, UOI_NAME, sb, (uint)(sb.Capacity * 2), out needed)) {
            return "WinSta0";
        }
        string name = sb.ToString();
        return string.IsNullOrEmpty(name) ? "WinSta0" : name;
    }

    public static IntPtr CreateHiddenDesktop(string desktopName) {
        IntPtr handle = CreateDesktopW(desktopName, null, IntPtr.Zero, 0, DESKTOP_ALL_ACCESS, IntPtr.Zero);
        if (handle == IntPtr.Zero) {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        return handle;
    }

    public static IntPtr OpenHiddenDesktop(string desktopName) {
        return OpenDesktopW(desktopName, 0, false, DESKTOP_ALL_ACCESS);
    }

    public static bool CloseHiddenDesktop(IntPtr handle) {
        if (handle == IntPtr.Zero) { return true; }
        return CloseDesktop(handle);
    }

    public static string FormatDesktopPath(string desktopName) {
        if (string.IsNullOrEmpty(desktopName)) { return null; }
        if (desktopName.IndexOf('\\') >= 0) { return desktopName; }
        return GetCurrentWindowStationName() + "\\" + desktopName;
    }

    private static Process StartProcessCore(
        string filePath,
        string argumentLine,
        string workingDirectory,
        string desktopName,
        bool noWindow,
        short showWindow,
        IntPtr hStdIn,
        IntPtr hStdOut,
        IntPtr hStdErr) {
        STARTUPINFO si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        si.lpDesktop = FormatDesktopPath(desktopName);
        si.dwFlags = STARTF_USESHOWWINDOW;
        si.wShowWindow = showWindow;
        bool inherit = false;
        if (hStdIn != IntPtr.Zero || hStdOut != IntPtr.Zero || hStdErr != IntPtr.Zero) {
            si.dwFlags |= STARTF_USESTDHANDLES;
            si.hStdInput = (hStdIn != IntPtr.Zero) ? hStdIn : GetStdHandle(-10);
            si.hStdOutput = (hStdOut != IntPtr.Zero) ? hStdOut : GetStdHandle(-11);
            si.hStdError = (hStdErr != IntPtr.Zero) ? hStdErr : GetStdHandle(-12);
            inherit = true;
        }
        StringBuilder cmd = new StringBuilder();
        string trimmedPath = filePath.Trim();
        string unquotedPath = (trimmedPath.Length >= 2 && trimmedPath.StartsWith("\"") && trimmedPath.EndsWith("\""))
            ? trimmedPath.Substring(1, trimmedPath.Length - 2)
            : trimmedPath;
        if (trimmedPath.StartsWith("\"") && trimmedPath.EndsWith("\"")) {
            cmd.Append(trimmedPath);
        }
        else {
            cmd.Append('"').Append(trimmedPath).Append('"');
        }
        if (!string.IsNullOrEmpty(argumentLine)) {
            cmd.Append(' ').Append(argumentLine);
        }
        string appName = (unquotedPath.IndexOf('\\') >= 0 || unquotedPath.IndexOf('/') >= 0) ? unquotedPath : null;
        uint flags = CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT;
        if (noWindow) {
            flags |= CREATE_NO_WINDOW;
        }
        string cwd = string.IsNullOrEmpty(workingDirectory) ? null : workingDirectory;
        PROCESS_INFORMATION pi;
        if (!CreateProcessW(appName, cmd, IntPtr.Zero, IntPtr.Zero, inherit, flags, IntPtr.Zero, cwd, ref si, out pi)) {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        Process proc = null;
        bool resumed = false;
        try {
            proc = Process.GetProcessById(unchecked((int)pi.dwProcessId));
            IntPtr _ = proc.Handle;
            if (ResumeThread(pi.hThread) == uint.MaxValue) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            resumed = true;
            return proc;
        }
        catch {
            if (!resumed && pi.hProcess != IntPtr.Zero) {
                try { TerminateProcess(pi.hProcess, 1); } catch { }
            }
            if (proc != null) {
                try { proc.Dispose(); } catch { }
            }
            throw;
        }
        finally {
            if (pi.hThread != IntPtr.Zero) { CloseHandle(pi.hThread); }
            if (pi.hProcess != IntPtr.Zero) { CloseHandle(pi.hProcess); }
        }
    }

    public static Process StartProcess(
        string filePath,
        string argumentLine,
        string workingDirectory,
        string desktopName,
        bool noWindow,
        short showWindow) {
        return StartProcessCore(filePath, argumentLine, workingDirectory, desktopName, noWindow, showWindow, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
    }

    public static GateStartedProcessInfo StartProcessWithStdout(
        string filePath,
        string argumentLine,
        string workingDirectory,
        string desktopName,
        bool noWindow,
        short showWindow) {
        SECURITY_ATTRIBUTES sa = new SECURITY_ATTRIBUTES();
        sa.nLength = Marshal.SizeOf(typeof(SECURITY_ATTRIBUTES));
        sa.bInheritHandle = 1;
        IntPtr readPipe = IntPtr.Zero;
        IntPtr writePipe = IntPtr.Zero;
        if (!CreatePipe(out readPipe, out writePipe, ref sa, 0)) {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        try {
            SetHandleInformation(readPipe, HANDLE_FLAG_INHERIT, 0);
            Process proc = StartProcessCore(filePath, argumentLine, workingDirectory, desktopName, noWindow, showWindow, IntPtr.Zero, writePipe, IntPtr.Zero);
            CloseHandle(writePipe);
            writePipe = IntPtr.Zero;
            SafeFileHandle sfh = new SafeFileHandle(readPipe, true);
            readPipe = IntPtr.Zero;
            FileStream fs = new FileStream(sfh, FileAccess.Read, 4096, false);
            StreamReader reader = new StreamReader(fs, Encoding.UTF8);
            return new GateStartedProcessInfo { Process = proc, StandardOutput = reader };
        }
        finally {
            if (writePipe != IntPtr.Zero) { CloseHandle(writePipe); }
            if (readPipe != IntPtr.Zero) { CloseHandle(readPipe); }
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateFileW(
        string lpFileName,
        uint dwDesiredAccess,
        uint dwShareMode,
        ref SECURITY_ATTRIBUTES lpSecurityAttributes,
        uint dwCreationDisposition,
        uint dwFlagsAndAttributes,
        IntPtr hTemplateFile);

    public static Process StartProcessToFiles(
        string filePath,
        string argumentLine,
        string workingDirectory,
        string stdOutPath,
        string stdErrPath,
        bool noWindow) {
        const uint GENERIC_WRITE = 0x40000000;
        const uint FILE_SHARE_READ_WRITE = 0x00000003;
        const uint CREATE_ALWAYS = 2;
        const uint FILE_ATTRIBUTE_NORMAL = 0x80;
        SECURITY_ATTRIBUTES sa = new SECURITY_ATTRIBUTES();
        sa.nLength = Marshal.SizeOf(typeof(SECURITY_ATTRIBUTES));
        sa.bInheritHandle = 1;
        IntPtr hOut = IntPtr.Zero;
        IntPtr hErr = IntPtr.Zero;
        try {
            if (!string.IsNullOrEmpty(stdOutPath)) {
                hOut = CreateFileW(stdOutPath, GENERIC_WRITE, FILE_SHARE_READ_WRITE, ref sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, IntPtr.Zero);
                if (hOut == INVALID_HANDLE_VALUE) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
            }
            if (!string.IsNullOrEmpty(stdErrPath)) {
                hErr = CreateFileW(stdErrPath, GENERIC_WRITE, FILE_SHARE_READ_WRITE, ref sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, IntPtr.Zero);
                if (hErr == INVALID_HANDLE_VALUE) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
            }
            return StartProcessCore(filePath, argumentLine, workingDirectory, "", noWindow, 0, IntPtr.Zero, hOut, hErr);
        }
        finally {
            if (hOut != IntPtr.Zero && hOut != INVALID_HANDLE_VALUE) { CloseHandle(hOut); }
            if (hErr != IntPtr.Zero && hErr != INVALID_HANDLE_VALUE) { CloseHandle(hErr); }
        }
    }

    private static HashSet<int> GetProcessTreePids(int rootPid) {
        HashSet<int> result = new HashSet<int>();
        result.Add(rootPid);
        Dictionary<int, List<int>> children = new Dictionary<int, List<int>>();
        IntPtr snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snap == INVALID_HANDLE_VALUE || snap == IntPtr.Zero) { return result; }
        try {
            PROCESSENTRY32W entry = new PROCESSENTRY32W();
            entry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
            if (Process32FirstW(snap, ref entry)) {
                do {
                    int parent = unchecked((int)entry.th32ParentProcessID);
                    int pid = unchecked((int)entry.th32ProcessID);
                    List<int> list;
                    if (!children.TryGetValue(parent, out list)) {
                        list = new List<int>();
                        children[parent] = list;
                    }
                    list.Add(pid);
                } while (Process32NextW(snap, ref entry));
            }
        }
        finally {
            CloseHandle(snap);
        }
        Queue<int> queue = new Queue<int>();
        queue.Enqueue(rootPid);
        while (queue.Count > 0) {
            int cur = queue.Dequeue();
            List<int> kids;
            if (!children.TryGetValue(cur, out kids)) { continue; }
            foreach (int kid in kids) {
                if (result.Add(kid)) { queue.Enqueue(kid); }
            }
        }
        return result;
    }

    private static bool IsDialogButtonLabel(string text) {
        if (string.IsNullOrWhiteSpace(text)) { return false; }
        string clean = text.Replace("&", "").Trim().ToLowerInvariant();
        return clean == "ok" || clean == "ок" || clean == "да" || clean == "нет" ||
               clean == "отмена" || clean == "закрыть" || clean == "повтор" ||
               clean == "повторить" || clean == "yes" || clean == "no" ||
               clean == "cancel" || clean == "close" || clean == "retry";
    }

    public static GateModalWindowInfo[] EnumDesktopModalWindows(IntPtr hDesktop, int rootPid) {
        if (hDesktop == IntPtr.Zero || rootPid <= 0) { return new GateModalWindowInfo[0]; }
        HashSet<int> pids = GetProcessTreePids(rootPid);
        List<GateModalWindowInfo> found = new List<GateModalWindowInfo>();
        EnumWindowsProc cb = delegate(IntPtr hWnd, IntPtr lParam) {
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            if (!pids.Contains(unchecked((int)pid)) || !IsWindowVisible(hWnd)) { return true; }
            StringBuilder clsSb = new StringBuilder(256);
            GetClassNameW(hWnd, clsSb, clsSb.Capacity);
            string cls = clsSb.ToString();
            if (cls == "tooltips_class32" || cls == "IME" || cls == "MSCTFIME UI" || cls == "ConsoleWindowClass") {
                return true;
            }
            StringBuilder titleSb = new StringBuilder(512);
            GetWindowTextW(hWnd, titleSb, titleSb.Capacity);
            string title = titleSb.ToString().Trim();
            long style = GetWindowStyle(hWnd);
            if ((style & WS_MINIMIZE) != 0) { return true; }

            bool hasDialogButton = false;
            StringBuilder textSb = new StringBuilder();
            EnumWindowsProc childCb = delegate(IntPtr ch, IntPtr cl) {
                if (!IsWindowVisible(ch)) { return true; }
                StringBuilder cClsSb = new StringBuilder(128);
                GetClassNameW(ch, cClsSb, cClsSb.Capacity);
                string cCls = cClsSb.ToString();
                StringBuilder cTxtSb = new StringBuilder(512);
                GetWindowTextW(ch, cTxtSb, cTxtSb.Capacity);
                string cTxt = cTxtSb.ToString().Trim();
                if (cCls.Equals("Button", StringComparison.OrdinalIgnoreCase) && IsDialogButtonLabel(cTxt)) {
                    hasDialogButton = true;
                }
                else if (cTxt.Length > 0 && textSb.Length < 400) {
                    if (textSb.Length > 0) { textSb.Append(" | "); }
                    textSb.Append(cTxt);
                }
                return true;
            };
            EnumChildWindows(hWnd, childCb, IntPtr.Zero);
            GC.KeepAlive(childCb);

            bool isModalClass = (cls == "#32770");
            bool isDialogStyle = ((style & DS_MODALFRAME) != 0) || (((style & WS_POPUP) != 0) && hasDialogButton);
            if (!isModalClass && !isDialogStyle && !hasDialogButton) { return true; }

            string body = textSb.ToString();
            if (body.Length > 400) { body = body.Substring(0, 400); }
            found.Add(new GateModalWindowInfo {
                Hwnd = hWnd,
                Pid = unchecked((int)pid),
                ClassName = cls,
                Title = title,
                Text = body
            });
            return true;
        };
        EnumDesktopWindows(hDesktop, cb, IntPtr.Zero);
        GC.KeepAlive(cb);
        return found.ToArray();
    }
}
'@ -ErrorAction Stop
}

function Test-GateShowWindows {
    $flagVar = Get-Variable -Name GateShowWindows -Scope Script -ErrorAction SilentlyContinue
    if ($flagVar -and [bool]$flagVar.Value) { return $true }
    if ($env:CI_SHOW_WINDOWS -and ($env:CI_SHOW_WINDOWS.Trim().ToLowerInvariant() -in @('1', 'true', 'yes'))) {
        return $true
    }
    $cfgVar = Get-Variable -Name cfg -Scope Script -ErrorAction SilentlyContinue
    if ($cfgVar -and $cfgVar.Value -is [hashtable]) {
        if ([bool](Get-Setting $cfgVar.Value 'ShowPlatformWindows' $false)) { return $true }
    }
    return $false
}

function Initialize-GateBackgroundDesktop {
    if (Test-GateShowWindows) { return $null }
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return $null }
    $existing = Get-Variable -Name GateBgDesktop -Scope Script -ErrorAction SilentlyContinue
    if ($existing -and $null -ne $existing.Value -and $existing.Value.Handle -ne [IntPtr]::Zero) {
        return $existing.Value
    }
    Initialize-GateBackgroundHost
    $envName = [string]$env:CI_GATE_DESKTOP
    if ($envName) {
        $opened = [GateBackgroundHost]::OpenHiddenDesktop($envName)
        if ($opened -ne [IntPtr]::Zero) {
            $state = [pscustomobject]@{ Name = $envName; Handle = $opened; Owned = $false }
            Set-Variable -Name GateBgDesktop -Scope Script -Value $state
            return $state
        }
    }
    $suffix = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $name = 'GateBg_{0}_{1}' -f $PID, $suffix
    $handle = [GateBackgroundHost]::CreateHiddenDesktop($name)
    $state = [pscustomobject]@{ Name = $name; Handle = $handle; Owned = $true }
    Set-Variable -Name GateBgDesktop -Scope Script -Value $state
    $env:CI_GATE_DESKTOP = $name
    return $state
}

function Close-GateBackgroundDesktop {
    $existing = Get-Variable -Name GateBgDesktop -Scope Script -ErrorAction SilentlyContinue
    if (-not $existing -or $null -eq $existing.Value) { return }
    $state = $existing.Value
    try {
        if ($state.Handle -ne [IntPtr]::Zero -and ('GateBackgroundHost' -as [type])) {
            $null = [GateBackgroundHost]::CloseHiddenDesktop($state.Handle)
        }
    }
    catch { }
    if ($state.Owned -and $env:CI_GATE_DESKTOP -eq $state.Name) {
        Remove-Item Env:CI_GATE_DESKTOP -ErrorAction SilentlyContinue
    }
    Set-Variable -Name GateBgDesktop -Scope Script -Value $null
}

function Start-GateProcess {
    param(
        [string]$FilePath,
        [string]$ArgumentLine = '',
        [string]$WorkingDirectory = '',
        [switch]$Console,
        [switch]$NoWindow,
        [switch]$Visible,
        [string]$StdOutPath = '',
        [string]$StdErrPath = '',
        [Diagnostics.ProcessStartInfo]$StartInfo = $null
    )
    $show = $Visible -or (Test-GateShowWindows)
    if ($null -ne $StartInfo) {
        if (-not $show) {
            $StartInfo.UseShellExecute = $false
            $StartInfo.CreateNoWindow = $true
            $StartInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        }
        return [Diagnostics.Process]::Start($StartInfo)
    }
    if ($StdOutPath -or $StdErrPath) {
        if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            Initialize-GateBackgroundHost
            return [GateBackgroundHost]::StartProcessToFiles($FilePath, $ArgumentLine, $WorkingDirectory, $StdOutPath, $StdErrPath, (-not $show))
        }
    }
    if ($show) {
        $params = @{ FilePath = $FilePath; PassThru = $true; ErrorAction = 'Stop' }
        if ($ArgumentLine) { $params['ArgumentList'] = $ArgumentLine }
        if ($WorkingDirectory) { $params['WorkingDirectory'] = $WorkingDirectory }
        return (Start-Process @params)
    }
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        $params = @{ FilePath = $FilePath; PassThru = $true; ErrorAction = 'Stop' }
        if ($ArgumentLine) { $params['ArgumentList'] = $ArgumentLine }
        if ($WorkingDirectory) { $params['WorkingDirectory'] = $WorkingDirectory }
        return (Start-Process @params)
    }
    Initialize-GateBackgroundHost
    if ($Console -or $NoWindow) {
        return [GateBackgroundHost]::StartProcess($FilePath, $ArgumentLine, $WorkingDirectory, '', $true, 0)
    }
    $desk = Initialize-GateBackgroundDesktop
    $deskName = if ($desk) { [string]$desk.Name } else { '' }
    return [GateBackgroundHost]::StartProcess($FilePath, $ArgumentLine, $WorkingDirectory, $deskName, $false, 4)
}

function Start-GateProcessWithStdout {
    param(
        [string]$FilePath,
        [string]$ArgumentLine = '',
        [string]$WorkingDirectory = '',
        [switch]$Console,
        [switch]$Visible
    )
    $show = $Visible -or (Test-GateShowWindows)
    if ($show -or [Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo($FilePath, $ArgumentLine)
        if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
        $psi.UseShellExecute = $false
        if (-not $show) { $psi.CreateNoWindow = $true }
        $psi.RedirectStandardOutput = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $proc = [Diagnostics.Process]::Start($psi)
        return [pscustomobject]@{ Process = $proc; StandardOutput = $proc.StandardOutput }
    }
    Initialize-GateBackgroundHost
    if ($Console) {
        $res = [GateBackgroundHost]::StartProcessWithStdout($FilePath, $ArgumentLine, $WorkingDirectory, '', $true, 0)
    }
    else {
        $desk = Initialize-GateBackgroundDesktop
        $deskName = if ($desk) { [string]$desk.Name } else { '' }
        $res = [GateBackgroundHost]::StartProcessWithStdout($FilePath, $ArgumentLine, $WorkingDirectory, $deskName, $false, 4)
    }
    return [pscustomobject]@{ Process = $res.Process; StandardOutput = $res.StandardOutput }
}

function Stop-GateProcessTree {
    param(
        $Process = $null,
        [int]$ProcessId = 0,
        [int]$WaitMs = 3000
    )
    $targetPid = $ProcessId
    if ($null -ne $Process) {
        try { if ($Process.HasExited) { return } } catch { }
        try { if ($targetPid -le 0) { $targetPid = [int]$Process.Id } } catch { }
    }
    if ($targetPid -le 0) { return }
    try {
        if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            $taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $taskkill
            $psi.Arguments = '/PID {0} /T /F' -f $targetPid
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $kp = [Diagnostics.Process]::Start($psi)
            if ($null -ne $kp) {
                $null = $kp.WaitForExit(5000)
                if (-not $kp.HasExited) { try { $kp.Kill() } catch { } }
                $kp.Dispose()
            }
        }
    }
    catch { }
    if ($null -ne $Process) {
        try { if (-not $Process.HasExited) { $Process.Kill() } } catch { }
        try { $null = $Process.WaitForExit($WaitMs) } catch { }
    }
    else {
        try {
            $found = [Diagnostics.Process]::GetProcessById($targetPid)
            if (-not $found.HasExited) { $found.Kill() }
            $null = $found.WaitForExit($WaitMs)
            $found.Dispose()
        }
        catch { }
    }
}

function Get-GateModalBlocker {
    param($Process, [int]$ProcessId = 0)
    $targetPid = $ProcessId
    if ($null -ne $Process) {
        try { if ($Process.HasExited) { return $null } } catch { return $null }
        try { if ($targetPid -le 0) { $targetPid = [int]$Process.Id } } catch { return $null }
    }
    if ($targetPid -le 0) { return $null }
    $existing = Get-Variable -Name GateBgDesktop -Scope Script -ErrorAction SilentlyContinue
    if (-not $existing -or $null -eq $existing.Value -or $existing.Value.Handle -eq [IntPtr]::Zero) { return $null }
    if (-not ('GateBackgroundHost' -as [type])) { return $null }
    try {
        $items = @([GateBackgroundHost]::EnumDesktopModalWindows($existing.Value.Handle, $targetPid))
        if ($items.Count -eq 0) { return $null }
        $first = $items[0]
        $rawTitle = [string]$first.Title
        $rawText = [string]$first.Text
        if (Get-Command Get-MaskedLine -CommandType Function -ErrorAction SilentlyContinue) {
            try { $rawTitle = Get-MaskedLine $rawTitle; $rawText = Get-MaskedLine $rawText } catch { }
        }
        $summary = ('окно «{0}» ({1})' -f $rawTitle, $first.ClassName)
        if ($rawText) { $summary += ': ' + $rawText }
        return [pscustomobject]@{
            Signature = '{0}|{1}|{2}' -f $first.Hwnd.ToInt64(), $first.Pid, $rawTitle
            Pid       = [int]$first.Pid
            ClassName = [string]$first.ClassName
            Title     = $rawTitle
            Text      = $rawText
            Summary   = $summary
            Count     = $items.Count
        }
    }
    catch {
        return $null
    }
}

#endregion
