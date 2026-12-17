#requires -Version 5.1
@(
    @{
        Name = 'nsi-plan-safety'
        Text = 'Очистка НСИ учитывает служебные документы отдельно и блокирует подмену состава, отказы и повтор.'
        Run = {
            param($Name)
            . (Join-Path (Split-Path -Parent $here) 'nsi.ps1')
            $ids = @(1..8 | ForEach-Object { 'Документ.Пример|' + [guid]::NewGuid().ToString() })
            $cfgNsi = @{ documents=$ids; catalogs=@('Справочник.Карточка') }
            $rows = @($ids | ForEach-Object { 'Объекты|' + $_ })
            $rows += 'Объекты|Справочник.Карточка|' + [guid]::NewGuid()
            $rows += 'Регистраторы|Документ.РегистраторЗапасыИПотребности|' + [guid]::NewGuid()
            $sum = Get-NsiPlanHash $rows
            $plan = Read-NsiPlan $rows $cfgNsi $sum 9
            Check ($plan.Total -eq 10 -and $plan.Docs.Count -eq 8 -and $plan.Catalogs -eq 1 -and $plan.Service -eq 1) 'полный состав'
            function Reject-NsiFixture($Keys,$Hash,$Count) {
                try { $null = Read-NsiPlan $Keys $cfgNsi $Hash $Count }
                catch { return }
                throw 'принят недопустимый план'
            }
            Reject-NsiFixture $rows ('F' * 64) 9
            Reject-NsiFixture $rows $sum 10
            $dup = $rows + $rows[0]
            Reject-NsiFixture $dup (Get-NsiPlanHash $dup) 10
            foreach ($bad in @('Объекты|Документ.ПриходныйОрдерНаТовары|','Объекты|Документ.Пример|','Регистраторы|Документ.Пример|','Объекты|Справочник.Чужой|','Другие|Справочник.Карточка|')) {
                $changed = $rows.Clone()
                $changed[0] = $bad + [guid]::NewGuid()
                Reject-NsiFixture $changed (Get-NsiPlanHash $changed) 9
            }
            $partial = $rows[1..9]
            $preview = Read-NsiPlan $partial $cfgNsi (Get-NsiPlanHash $partial) 8
            Check (-not $preview.Complete) 'неполный список документов нельзя выполнять'
            $address = 'server\base'
            $seq = @{ answers=@(); questions=@(); typed='' }
            function Confirm-Ui {
                param($Question,$Yes,$No,[switch]$DangerYes,[switch]$DefaultNo)
                if (-not $DefaultNo) { throw 'нет отмены по умолчанию' }
                $seq.questions += $Question
                return $seq.answers[$seq.questions.Count-1]
            }
            function Read-UiText { param($Prompt,[switch]$CancelAsNull) return $seq.typed }
            foreach ($answers in @(@($false,$true),@($true,$false),@($true,$true))) {
                $seq.questions = @()
                $seq.answers = $answers
                Check (-not (Request-NsiApproval $plan $address)) 'пустой ввод или отказ не разрешает запись'
            }
            foreach ($id in $ids) { Check ($seq.questions[1].Contains($id)) 'в вопросе показаны все УИД' }
            $seq.typed = "УДАЛИТЬ $address 10 $($sum.Substring(0,8))"
            $seq.questions = @()
            Check (Request-NsiApproval $plan $address) 'три подтверждения'
            $seq.questions = @()
            Check (-not (Request-NsiApproval $plan 'other\base')) 'фраза другой базы'
            $seq.questions = @()
            $seq.answers = @($true,$false)
            Check (-not (Request-NsiApproval $plan $address)) 'отказ от документов важнее фразы'
            $seq.questions = @()
            $seq.answers = @($true,$true)
            $failed = $false
            try { $null = Request-NsiApproval $preview $address } catch { $failed = $true }
            Check $failed 'неполный состав не доходит до оператора'
            Check ($seq.questions.Count -eq 0) 'без вопросов'
        }
    }
    @{
        Name = 'nsi-window'
        Text = 'Очистка перепроверяет закрытие и сеансы без повторного входа консоли в базу.'
        Run = {
            param($Name)
            $lib = Split-Path -Parent $here
            . (Join-Path $lib 'nsi.ps1')
            . (Join-Path $lib 'locks.ps1')
            $script:ProdBase = 'fiction'
            $script:ProdUser = ''
            $script:ProdPassword = ''
            $script:UnlockCode = 'example'
            $nowFixture = Get-Date
            $liveFixture = @{SessionsDenied=$true;ScheduledJobsDenied=$true;PermissionCode='example'
                DeniedFrom=$nowFixture.AddHours(-1);DeniedTo=$nowFixture.AddHours(3);DeniedMessage='ok'}
            $stateFixture = @{Expected=@($liveFixture.Clone())}
            $probe = @{connected=$false;busy=$false;deny=$false;short=[guid]::NewGuid();checks=0}
            function Get-DeployWindowEnd {return $null}
            function Test-DeployHourDenied {return $probe.deny}
            function Read-CloseRecord {return @{status='closed';which='Prod';base='fiction';target='cluster'}}
            function Get-CloseLockState {return $stateFixture}
            function Connect-ClusterAgent {return @{}}
            function Get-BaseInfo {
                $probe.connected = $true
                return @{Identity='cluster';InfoBase=$liveFixture;ShortBase=$probe.short}
            }
            function Close-DeployWorkerConnection { $probe.connected = $false }
            function Get-BaseSessions {
                param($Link,$BaseName,$Target)
                if ($null -eq $Target -or $Target.ShortBase -ne $probe.short -or $probe.connected) { throw 'повторный вход COMConsole' }
                $probe.checks++
                if ($probe.busy) { return 'занято' }
            }
            function Wait-DeploySessions {
                param($Link,$BaseName,$Target,$TimeoutSec)
                if (@(Get-BaseSessions $Link $BaseName -Target $Target).Count) { throw 'сеанс' }
            }
            function Expect-NsiWindowRefusal {
                param($Pin='cluster')
                try { $null = Assert-NsiWindow $Pin } catch { return }
                throw 'недопустимое окно'
            }
            Check ((Assert-NsiWindow) -eq 'cluster' -and $probe.checks -eq 1) 'проверка без нового входа'
            Expect-NsiWindowRefusal 'other'
            $probe.busy = $true
            Expect-NsiWindowRefusal
            $probe.busy = $false
            $probe.deny = $true
            Expect-NsiWindowRefusal
            $probe.deny = $false
            $liveFixture.ScheduledJobsDenied = $false
            Expect-NsiWindowRefusal
            $liveFixture.ScheduledJobsDenied = $true
            $liveFixture.SessionsDenied = $false
            Expect-NsiWindowRefusal
            $liveFixture.SessionsDenied = $true
            $liveFixture.DeniedTo = $nowFixture.AddMinutes(40)
            $stateFixture.Expected[0].DeniedTo = $liveFixture.DeniedTo
            Expect-NsiWindowRefusal
        }
    }
)
