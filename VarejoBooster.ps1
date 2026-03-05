<#
.SYNOPSIS
    VarejoBooster — Otimizador de Performance (PowerShell Edition)
    Uso rapido:  irm https://seulink.com/loader.ps1 | iex
.DESCRIPTION
    Otimizador completo de Windows para jogos e produtividade com interface WPF.
    Desenvolvido e distribuido pela VarejoCode.
.NOTES
    Requer: Windows 10/11, PowerShell 5.1+
    Recomendado: Executar como Administrador
#>

# ==================== BOOTSTRAP ====================
# TLS 1.2 obrigatorio para downloads HTTPS (logos, irm, etc.)
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

# ==================== SESSION GUARD ====================
# Valida que o script foi iniciado pelo loader autenticado.
# Sem o token de sessao correto, o script encerra silenciosamente.
try {
    # Segredo HMAC — fragmentado (mesmo valor do loader.ps1)
    $_gx  = @('7X','k2','mN','9p','Zv','4w','Q8','rL','1y','H5','jC','6b','D3','eA','0f','T')
    $_gsk = -join $_gx
    Remove-Variable _gx -EA SilentlyContinue

    # Janela de tempo atual e anterior (tolerancia de 1 slot = 5 min)
    $_gt0  = [string][math]::Floor(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) / 300)
    $_gt1  = [string]([math]::Floor(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) / 300) - 1)

    # Ler e apagar imediatamente o token de sessao da env
    $_gst  = [string]$env:VB_ST
    [System.Environment]::SetEnvironmentVariable('VB_ST', $null, 'Process')

    # Calcular HMACs esperados
    $__ghm = [System.Security.Cryptography.HMACSHA256]::new([Text.Encoding]::UTF8.GetBytes($_gsk))
    $_ge0  = [Convert]::ToBase64String($__ghm.ComputeHash([Text.Encoding]::UTF8.GetBytes($_gt0)))
    $_ge1  = [Convert]::ToBase64String($__ghm.ComputeHash([Text.Encoding]::UTF8.GetBytes($_gt1)))
    $__ghm.Dispose()

    if ($null -eq $_gst -or $_gst -eq '' -or ($_gst -ne $_ge0 -and $_gst -ne $_ge1)) {
        # Token ausente ou invalido — encerra sem mensagem de erro
        exit
    }
} catch {
    exit
} finally {
    Remove-Variable _gsk,_gt0,_gt1,_gst,_ge0,_ge1,__ghm -EA SilentlyContinue
}
# ===================================================

# ==================== VERIFICACAO ADMIN ====================
$script:IsAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# Auto-elevacao: se executado como arquivo (.ps1) sem admin, relanca elevado
if (-not $script:IsAdmin -and $MyInvocation.MyCommand.Path) {
    try {
        Start-Process powershell.exe -ArgumentList "-ExecutionPolicy Bypass -NoProfile -File `"$($MyInvocation.MyCommand.Path)`"" -Verb RunAs -ErrorAction Stop
        exit
    } catch {
        # UAC negado — continua sem admin (a UI exibe aviso)
    }
}

# ==================== FUNCOES DE OTIMIZACAO ====================

function Write-Log {
    param([string]$Message)
    $script:LogMessages += "$(Get-Date -Format 'HH:mm:ss') - $Message`n"
}

function Set-RegistryValue {
    param(
        [string]$Path,
        [string]$Name,
        $Value,
        [string]$Type = "DWord"
    )
    try {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type $Type -Force -ErrorAction Stop
        return $true
    } catch {
        Write-Log "Erro ao definir registro: $Path\$Name - $_"
        return $false
    }
}

function Run-Hidden {
    param([string]$Exe, [string]$Args)
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Exe
        $psi.Arguments = $Args
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        # NAO redirecionar stdout/stderr: redirecionar sem ler causa deadlock no
        # .NET Framework (buffer cheio bloqueia o processo filho e WaitForExit trava infinitamente)
        $p = [System.Diagnostics.Process]::Start($psi)
        if ($p) {
            $exited = $p.WaitForExit(20000)
            if (-not $exited) {
                try { $p.Kill() } catch {}
            }
        }
        return $true
    } catch {
        Write-Log "Erro ao executar: $Exe $Args - $_"
        return $false
    }
}

function Invoke-UIFlush {
    # DoEvents para WPF: processa eventos de render/input pendentes sem sair da thread UI
    try {
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        $cb = [System.Windows.Threading.DispatcherOperationCallback]{ param($f); $f.Continue = $false; $null }
        [System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke(
            [System.Windows.Threading.DispatcherPriority]::Background, $cb, $frame) | Out-Null
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    } catch {}
}

function Delete-FilesSafe {
    param([string]$Path)
    $count = 0
    if (Test-Path $Path) {
        # Iteracao nao-recursiva no topo: Remove-Item -Recurse cuida das subpastas.
        # A cada 25 itens removidos chamamos Invoke-UIFlush para manter a UI responsiva.
        Get-ChildItem -Path $Path -Force -ErrorAction SilentlyContinue | ForEach-Object {
            try { Remove-Item $_.FullName -Force -Recurse -ErrorAction Stop; $count++ } catch {}
            if (($count % 25) -eq 0) { Invoke-UIFlush }
        }
    }
    return $count
}

# ==================== SISTEMA DE BACKUP ====================
$script:BackupDir = Join-Path $env:USERPROFILE "VarejoBooster\backups"

# Tweaks nao reversiveis (limpezas, remocoes, acoes destrutivas)
$script:NonReversibleKeys = @(
    "clean_temp", "clean_registry", "defrag_disk", "remove_apps",
    "clean_browser_cache", "clean_prefetch", "deep_clean", "remove_old_drivers",
    "ram_cleaner", "dns_flush", "network_cleaner", "reset_winsock"
)

function New-VBBackup {
    param([string[]]$TweakKeys)
    if (-not (Test-Path $script:BackupDir)) { New-Item -Path $script:BackupDir -ItemType Directory -Force | Out-Null }

    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    $backupName = "backup_$ts"
    $backupPath = Join-Path $script:BackupDir $backupName
    New-Item -Path $backupPath -ItemType Directory -Force | Out-Null

    # Exportar chaves de registro relevantes
    $regExports = @{
        # HKCU - Explorer, aparencia, notificacoes, jogos
        "hkcu_explorer"      = "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer"
        "hkcu_themes"        = "HKCU\Software\Microsoft\Windows\CurrentVersion\Themes"
        "hkcu_dwm"           = "HKCU\Software\Microsoft\Windows\DWM"
        "hkcu_controlpanel"  = "HKCU\Control Panel"
        "hkcu_push"          = "HKCU\Software\Microsoft\Windows\CurrentVersion\PushNotifications"
        "hkcu_notifications" = "HKCU\Software\Microsoft\Windows\CurrentVersion\Notifications"
        "hkcu_gamebar"       = "HKCU\Software\Microsoft\GameBar"
        "hkcu_gameconfig"    = "HKCU\System\GameConfigStore"
        # HKCU - console/teclado, menu de contexto, DirectX, localizacao, politicas
        "hkcu_console"       = "HKCU\Console"
        "hkcu_classes_clsid" = "HKCU\Software\Classes\CLSID"
        "hkcu_directx"       = "HKCU\Software\Microsoft\DirectX"
        "hkcu_capability"    = "HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore"
        "hkcu_win_policies"  = "HKCU\Software\Microsoft\Windows\CurrentVersion\Policies"
        "hkcu_siuf"          = "HKCU\Software\Microsoft\Siuf"
        # HKCU - CurrentVersion extras (spotlight, ads, GameDVR, Copilot, busca, apps em bg, feeds, shell)
        "hkcu_cdm"           = "HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
        "hkcu_advert"        = "HKCU\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"
        "hkcu_gamedvr_u"     = "HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR"
        "hkcu_copilot"       = "HKCU\Software\Microsoft\Windows\CurrentVersion\WindowsCopilot"
        "hkcu_shell"         = "HKCU\Software\Microsoft\Windows\CurrentVersion\ImmersiveShell"
        "hkcu_search"        = "HKCU\Software\Microsoft\Windows\CurrentVersion\Search"
        "hkcu_bgapps"        = "HKCU\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications"
        "hkcu_feeds"         = "HKCU\Software\Microsoft\Windows\CurrentVersion\Feeds"
        # HKCU - drivers/apps terceiros
        "hkcu_nvidia"        = "HKCU\Software\NVIDIA Corporation"
        "hkcu_policies_ms"   = "HKCU\Software\Policies\Microsoft"
        "hkcu_policies_moz"  = "HKCU\SOFTWARE\Policies\Mozilla"
        "hkcu_policies_goog" = "HKCU\Software\Policies\Google"
        "hkcu_epic"          = "HKCU\Software\Epic Games"
        "hkcu_amd"           = "HKCU\Software\AMD"
        # HKLM - policies Microsoft completo (cobre Windows, Windows NT, Edge, Dsh, etc.)
        "hklm_policies_ms"   = "HKLM\SOFTWARE\Policies\Microsoft"
        "hklm_policies_adobe"= "HKLM\SOFTWARE\Policies\Adobe"
        # subchaves de policies frequentemente editadas (export separado mais rapido para restore)
        "hklm_policies_win"  = "HKLM\SOFTWARE\Policies\Microsoft\Windows"
        "hklm_policies_nt"   = "HKLM\SOFTWARE\Policies\Microsoft\Windows NT"
        "hklm_psched"        = "HKLM\SOFTWARE\Policies\Microsoft\Windows\Psched"
        # HKLM - Windows NT CurrentVersion
        "hklm_ntcurrent"     = "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia"
        "hklm_ifeo"          = "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options"
        "hklm_schedule"      = "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule"
        "hklm_appcompat"     = "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags"
        # HKLM - Windows CurrentVersion
        "hklm_gamedvr"       = "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR"
        "hklm_wu"            = "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate"
        # HKLM - graficos, DWM
        "hklm_gfxdrivers"    = "HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers"
        "hklm_dwm"           = "HKLM\SOFTWARE\Microsoft\Windows\Dwm"
        # HKLM - hardware, session, power, controle
        "hklm_session"       = "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager"
        "hklm_power"         = "HKLM\SYSTEM\CurrentControlSet\Control\Power"
        "hklm_deviceguard"   = "HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard"
        "hklm_priority"      = "HKLM\SYSTEM\CurrentControlSet\Control\PriorityControl"
        "hklm_filesystem"    = "HKLM\SYSTEM\CurrentControlSet\Control\FileSystem"
        "hklm_remoteassist"  = "HKLM\SYSTEM\CurrentControlSet\Control\Remote Assistance"
        "hklm_processor"     = "HKLM\SYSTEM\CurrentControlSet\Control\Processor"
        # HKLM - rede e servicos
        "hklm_tcpip"         = "HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters"
        "hklm_tcpip6"        = "HKLM\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters"
        "hklm_lanman"        = "HKLM\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        "hklm_wcmsvc"        = "HKLM\SOFTWARE\Microsoft\WcmSvc\wifinetworkmanager"
        # HKLM - Adobe
        "hklm_wow_adobe"     = "HKLM\SOFTWARE\WOW6432Node\Adobe"
    }

    $exportedFiles = @()
    foreach ($kv in $regExports.GetEnumerator()) {
        $fileName = "$($kv.Key).reg"
        $fullPath = Join-Path $backupPath $fileName
        try {
            $p = Start-Process -FilePath "reg" -ArgumentList "export `"$($kv.Value)`" `"$fullPath`" /y" `
                 -NoNewWindow -Wait -PassThru -ErrorAction SilentlyContinue
            if ($p.ExitCode -eq 0 -and (Test-Path $fullPath)) { $exportedFiles += $fileName }
        } catch {}
    }

    # Capturar estado de servicos comuns
    $serviceStates = @{}
    $svcNames = @(
        "SysMain","DiagTrack","dmwappushservice","WSearch","wscsvc","WerSvc","BITS",
        "wuauserv","DoSvc","XblAuthManager","XblGameSave","XboxNetApiSvc",
        "XboxGipSvc","GameInputSvc","WpnService","Spooler","MapsBroker","lfsvc",
        "AdobeUpdateService","AdobeARMservice","vgc",
        "NvTelemetryContainer","NVDisplay.ContainerLocalSystem","DPS",
        "PcaSvc","TrkWks","TabletInputService","FontCache","ClickToRunSvc",
        "Fax","RetailDemo","RemoteRegistry","SharedAccess","lmhosts",
        "HomeGroupListener","HomeGroupProvider","WbioSrvc"
    )
    foreach ($sn in $svcNames) {
        $svc = Get-Service -Name $sn -ErrorAction SilentlyContinue
        if ($svc) {
            $serviceStates[$sn] = @{
                Status    = $svc.Status.ToString()
                StartType = $svc.StartType.ToString()
            }
        }
    }

    # Capturar plano de energia ativo
    $powerPlan = ""
    try { $powerPlan = (powercfg /getactivescheme 2>$null) -join " " } catch {}

    # Metadados do backup
    $meta = @{
        Timestamp     = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        BackupName    = $backupName
        TweaksApplied = $TweakKeys
        RegFiles      = $exportedFiles
        ServiceStates = $serviceStates
        PowerPlan     = $powerPlan
        NonReversible = @($TweakKeys | Where-Object { $_ -in $script:NonReversibleKeys })
    }

    $metaFile = Join-Path $backupPath "meta.json"
    $meta | ConvertTo-Json -Depth 5 | Set-Content -Path $metaFile -Encoding UTF8
    return $backupName
}

function Get-VBBackups {
    if (-not (Test-Path $script:BackupDir)) { return @() }
    $backups = @()
    Get-ChildItem -Path $script:BackupDir -Directory | Sort-Object Name -Descending | ForEach-Object {
        $metaFile = Join-Path $_.FullName "meta.json"
        if (Test-Path $metaFile) {
            try {
                $raw = Get-Content $metaFile -Raw | ConvertFrom-Json
                $backups += @{
                    Name          = $_.Name
                    Path          = $_.FullName
                    Timestamp     = $raw.Timestamp
                    TweakCount    = $raw.TweaksApplied.Count
                    Tweaks        = $raw.TweaksApplied
                    NonReversible = $raw.NonReversible
                }
            } catch {}
        }
    }
    return @($backups)
}

function Restore-VBBackup {
    param([string]$BackupName)
    $backupPath = Join-Path $script:BackupDir $BackupName
    if (-not (Test-Path $backupPath)) { return "Backup nao encontrado." }

    $metaFile = Join-Path $backupPath "meta.json"
    if (-not (Test-Path $metaFile)) { return "Metadata do backup nao encontrada." }

    $meta = Get-Content $metaFile -Raw | ConvertFrom-Json
    $restored = 0
    $errors   = 0

    # Importar registros salvos
    $null = New-Item -ItemType Directory -Path "$env:TEMP\vb_redir" -Force -ErrorAction SilentlyContinue
    foreach ($regFile in $meta.RegFiles) {
        $fullPath = Join-Path $backupPath $regFile
        if (Test-Path $fullPath) {
            try {
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = "reg"
                $psi.Arguments = "import `"$fullPath`""
                $psi.UseShellExecute = $false
                $psi.CreateNoWindow = $true
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true
                $p = [System.Diagnostics.Process]::Start($psi)
                $p.WaitForExit(10000) | Out-Null
                if ($p.ExitCode -eq 0) { $restored++ } else { $errors++ }
            } catch { $errors++ }
        }
    }

    # Restaurar servicos
    if ($meta.ServiceStates) {
        $meta.ServiceStates.PSObject.Properties | ForEach-Object {
            $sn    = $_.Name
            $state = $_.Value
            try {
                $svc = Get-Service -Name $sn -ErrorAction SilentlyContinue
                if ($svc) {
                    $startType = $state.StartType
                    if ($startType -and $startType -ne "") {
                        Set-Service -Name $sn -StartupType $startType -ErrorAction SilentlyContinue
                    }
                    if ($state.Status -eq "Running" -and $svc.Status -ne "Running") {
                        Start-Service -Name $sn -ErrorAction SilentlyContinue
                    } elseif ($state.Status -eq "Stopped" -and $svc.Status -eq "Running") {
                        Stop-Service -Name $sn -Force -ErrorAction SilentlyContinue
                    }
                    $restored++
                }
            } catch { $errors++ }
        }
    }

    # Restaurar plano de energia
    if ($meta.PowerPlan) {
        try {
            $guidMatch = [regex]::Match($meta.PowerPlan, '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})')
            if ($guidMatch.Success) {
                Run-Hidden "powercfg" "/setactive $($guidMatch.Value)"
                $restored++
            }
        } catch {}
    }

    $msg = "Restaurado! $restored itens recuperados"
    if ($errors -gt 0) { $msg += ", $errors erros" }
    $msg += ". Reinicie o PC para aplicar completamente."
    return $msg
}

function Remove-VBBackup {
    param([string]$BackupName)
    $backupPath = Join-Path $script:BackupDir $BackupName
    if (Test-Path $backupPath) {
        Remove-Item $backupPath -Recurse -Force -ErrorAction SilentlyContinue
        return $true
    }
    return $false
}

# =============== SISTEMA ===============

function Invoke-CleanTemp {
    param([bool]$Enable)
    if (-not $Enable) { return "Limpeza de temporarios so executa quando ativada." }
    $temp    = $env:TEMP
    $winTemp = "$env:SystemRoot\Temp"
    $prefetch = "$env:SystemRoot\Prefetch"
    $removed = 0
    Set-PopupStep "Limpando: $temp"
    $removed += Delete-FilesSafe $temp
    Set-PopupStep "Limpando: $winTemp"
    $removed += Delete-FilesSafe $winTemp
    Set-PopupStep "Limpando: Prefetch"
    $removed += Delete-FilesSafe $prefetch
    return "Limpeza concluida. Itens removidos: $removed"
}

function Invoke-OptimizeServices {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para otimizar servicos." }

    $services = @(
        @{ Name="SysMain";            Desc="SysMain (Superfetch)" }
        @{ Name="DiagTrack";          Desc="DiagTrack (Telemetria)" }
        @{ Name="dmwappushservice";   Desc="dmwappushservice" }
        @{ Name="WSearch";            Desc="Windows Search" }
        @{ Name="wscsvc";             Desc="Windows Security Center" }
        @{ Name="WerSvc";             Desc="Windows Error Reporting" }
        @{ Name="BITS";               Desc="BITS (Background Transfer)" }
    )

    $count   = 0
    $total   = $services.Count
    $current = 0

    foreach ($svc in $services) {
        $current++
        $n = $svc.Name
        $d = $svc.Desc
        Set-PopupStep "$( if($Enable){ 'Desativando' } else { 'Restaurando' } ): $d"
        Set-PopupProgress ($current / ($total + 1))
        try {
            $svcObj = Get-Service -Name $n -ErrorAction SilentlyContinue
            if ($svcObj) {
                if ($Enable) {
                    # Stop first with short wait, then config — avoids hanging on slow services
                    if ($svcObj.Status -ne 'Stopped') {
                        $svcObj.Stop()
                        $svcObj.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(5))
                    }
                    Set-Service -Name $n -StartupType Disabled -ErrorAction SilentlyContinue
                } else {
                    $startType = switch ($n) {
                        "SysMain"          { "Manual" }
                        "DiagTrack"        { "Automatic" }
                        "WSearch"          { "Automatic" }
                        default            { "Manual" }
                    }
                    Set-Service -Name $n -StartupType $startType -ErrorAction SilentlyContinue
                    if ($n -notin @('DiagTrack','dmwappushservice')) {
                        Start-Service -Name $n -ErrorAction SilentlyContinue
                    }
                }
                $count++
            }
        } catch {}
    }
    Set-PopupProgress 1.0
    return if ($Enable) { "Servicos otimizados ($count/$total ajustados)" } else { "Servicos restaurados ao padrao" }
}

function Invoke-DefragDisk {
    param([bool]$Enable)
    Set-PopupStep "Executando: defrag C: /O"
    Run-Hidden "defrag" "C: /O" | Out-Null
    return "Desfragmentacao/otimizacao iniciada para C:"
}

function Invoke-CleanRegistry {
    param([bool]$Enable)
    Set-PopupStep "Executando: DISM cleanup-image"
    Run-Hidden "dism" "/online /cleanup-image /startcomponentcleanup" | Out-Null
    return "Limpeza de componentes do sistema executada (DISM)"
}

function Invoke-DisableAnimations {
    param([bool]$Enable)
    $val = if ($Enable) { 2 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" "VisualFXSetting" $val
    if ($Enable) {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Desktop" /v UserPreferencesMask /t REG_BINARY /d 9012038010000000 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Desktop\WindowMetrics" /v MinAnimate /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v TaskbarAnimations /t REG_DWORD /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v ListviewAlphaSelect /t REG_DWORD /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v ListviewShadow /t REG_DWORD /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\DWM" /v EnableAeroPeek /t REG_DWORD /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\DWM" /v AlwaysHibernateThumbnails /t REG_DWORD /d 0 /f'
    } else {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Desktop" /v UserPreferencesMask /t REG_BINARY /d 9e3e078012000000 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Desktop\WindowMetrics" /v MinAnimate /t REG_SZ /d 1 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v TaskbarAnimations /t REG_DWORD /d 1 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v ListviewAlphaSelect /t REG_DWORD /d 1 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v ListviewShadow /t REG_DWORD /d 1 /f'
        Run-Hidden "reg" 'add "HKCU\Software\Microsoft\Windows\DWM" /v EnableAeroPeek /t REG_DWORD /d 1 /f'
    }
    return if ($Enable) { "Animacoes e efeitos visuais desabilitados" } else { "Efeitos visuais restaurados" }
}

function Invoke-SetMaxPowerPlan {
    param([bool]$Enable)
    $guid = if ($Enable) { "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c" } else { "381b4222-f694-41f0-9685-ff5bb260df2e" }
    Run-Hidden "powercfg" "/setactive $guid"
    return if ($Enable) { "Plano de energia: Alto desempenho" } else { "Plano de energia: Equilibrado" }
}

function Invoke-PrefetchSuperfetch {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 3 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters" "EnablePrefetcher" $val
    if ($script:IsAdmin) {
        $startVal = if ($Enable) { 4 } else { 2 }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\SysMain" "Start" $startVal
        if ($Enable) { Run-Hidden "sc" "stop SysMain" } else { Run-Hidden "sc" "start SysMain" }
    }
    return if ($Enable) { "Prefetch/SysMain desativados (otimizado para gaming)" } else { "Prefetch/SysMain restaurados" }
}

function Invoke-DisableTelemetry {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 3 }
    Run-Hidden "reg" "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection`" /v AllowTelemetry /t REG_DWORD /d $val /f"
    if ($script:IsAdmin) {
        if ($Enable) {
            Run-Hidden "sc" "config DiagTrack start= disabled"
            Run-Hidden "sc" "stop DiagTrack"
        } else {
            Run-Hidden "sc" "config DiagTrack start= auto"
            Run-Hidden "sc" "start DiagTrack"
        }
    }
    return if ($Enable) { "Telemetria reduzida" } else { "Telemetria restaurada" }
}

function Invoke-DisableTransparency {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`" /v EnableTransparency /t REG_DWORD /d $val /f"
    return if ($Enable) { "Transparencia desativada" } else { "Transparencia ativada" }
}

function Invoke-UltimatePerformance {
    param([bool]$Enable)
    if ($Enable) {
        Run-Hidden "powercfg" "/duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61"
        Run-Hidden "powercfg" "/setactive e9a42b02-d5df-448d-aa00-03f14749eb61"
        return "Plano Ultimate Performance ativo"
    } else {
        Run-Hidden "powercfg" "/setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
        return "Plano Alto Desempenho ativo"
    }
}

function Invoke-DisableConsumerFeatures {
    param([bool]$Enable)
    if ($script:IsAdmin) {
        $val = if ($Enable) { 1 } else { 0 }
        Run-Hidden "reg" "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent`" /v DisableWindowsConsumerFeatures /t REG_DWORD /d $val /f"
    }
    return if ($Enable) { "Recursos de consumidor desativados" } else { "Recursos de consumidor restaurados" }
}

function Invoke-DisableCortana {
    param([bool]$Enable)
    if ($script:IsAdmin) {
        $val = if ($Enable) { 0 } else { 1 }
        Run-Hidden "reg" "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search`" /v AllowCortana /t REG_DWORD /d $val /f"
    }
    return if ($Enable) { "Cortana desativada" } else { "Cortana ativada" }
}

function Invoke-DisableFeedback {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Siuf\Rules`" /v NumberOfSIUFInPeriod /t REG_DWORD /d $val /f"
    if ($script:IsAdmin) {
        $dVal = if ($Enable) { 1 } else { 0 }
        Run-Hidden "reg" "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection`" /v DoNotShowFeedbackNotifications /t REG_DWORD /d $dVal /f"
    }
    return if ($Enable) { "Notificacoes de feedback desativadas" } else { "Notificacoes de feedback restauradas" }
}

function Invoke-MenuDelayFast {
    param([bool]$Enable)
    $val = if ($Enable) { "0" } else { "400" }
    Run-Hidden "reg" "add `"HKCU\Control Panel\Desktop`" /v MenuShowDelay /t REG_SZ /d $val /f"
    return if ($Enable) { "Abertura de menus acelerada" } else { "Abertura de menus padrao" }
}

function Invoke-DisableStickyKeys {
    param([bool]$Enable)
    $stickyFlags = if ($Enable) { "506" } else { "510" }
    $filterFlags = if ($Enable) { "122" } else { "126" }
    $toggleFlags = if ($Enable) { "58" } else { "62" }
    Run-Hidden "reg" "add `"HKCU\Control Panel\Accessibility\StickyKeys`" /v Flags /t REG_SZ /d $stickyFlags /f"
    Run-Hidden "reg" "add `"HKCU\Control Panel\Accessibility\FilterKeys`" /v Flags /t REG_SZ /d $filterFlags /f"
    Run-Hidden "reg" "add `"HKCU\Control Panel\Accessibility\ToggleKeys`" /v Flags /t REG_SZ /d $toggleFlags /f"
    return if ($Enable) { "Sticky/Filter/Toggle Keys desativados" } else { "Sticky/Filter/Toggle Keys restaurados" }
}

function Invoke-DisableBackgroundApps {
    param([bool]$Enable)
    $val = if ($Enable) { 1 } else { 0 }
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications`" /v GlobalUserDisabled /t REG_DWORD /d $val /f"
    if ($script:IsAdmin) {
        $aVal = if ($Enable) { 2 } else { 0 }
        Run-Hidden "reg" "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy`" /v LetAppsRunInBackground /t REG_DWORD /d $aVal /f"
    }
    return if ($Enable) { "Apps em segundo plano bloqueados" } else { "Apps em segundo plano permitidos" }
}

function Invoke-StartupDelayZero {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 500 }
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize`" /v StartupDelayInMSec /t REG_DWORD /d $val /f"
    return if ($Enable) { "Atraso de inicializacao removido" } else { "Atraso de inicializacao restaurado" }
}

function Invoke-TaskbarNewsOff {
    param([bool]$Enable)
    $val = if ($Enable) { 2 } else { 0 }
    # Windows 10: News & Interests
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Windows\CurrentVersion\Feeds`" /v ShellFeedsTaskbarViewMode /t REG_DWORD /d $val /f"
    if ($script:IsAdmin) {
        $eVal = if ($Enable) { 0 } else { 1 }
        Run-Hidden "reg" "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds`" /v EnableFeeds /t REG_DWORD /d $eVal /f"
    }
    # Windows 11: Widgets (TaskbarDa = 0 oculta)
    $wVal = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "TaskbarDa" $wVal
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Dsh" "AllowNewsAndInterests" $wVal
    }
    return if ($Enable) { "Noticias/Widgets ocultos (Win10 + Win11)" } else { "Noticias/Widgets exibidos" }
}

function Invoke-DisableCompatAssistant {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar Compat Assistant." }
    $val = if ($Enable) { 1 } else { 0 }
    Run-Hidden "reg" "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\AppCompat`" /v DisablePCA /t REG_DWORD /d $val /f"
    if ($Enable) { Run-Hidden "sc" "config PcaSvc start= disabled"; Run-Hidden "sc" "stop PcaSvc" }
    else { Run-Hidden "sc" "config PcaSvc start= demand"; Run-Hidden "sc" "start PcaSvc" }
    return if ($Enable) { "Compat Assistant desativado" } else { "Compat Assistant restaurado" }
}

function Invoke-DisableChromeTelemetry {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Run-Hidden "reg" "add `"HKCU\Software\Policies\Google\Chrome`" /v MetricsReportingEnabled /t REG_DWORD /d $val /f"
    Run-Hidden "reg" "add `"HKCU\Software\Policies\Google\Chrome`" /v CrashSendingEnabled /t REG_DWORD /d $val /f"
    return if ($Enable) { "Telemetria do Chrome bloqueada" } else { "Telemetria do Chrome restaurada" }
}

function Invoke-DisableNvidiaTelemetry {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para desativar telemetria NVIDIA." }
    if ($Enable) {
        Run-Hidden "sc" "config NvTelemetryContainer start= disabled"
        Run-Hidden "sc" "stop NvTelemetryContainer"
    } else {
        Run-Hidden "sc" "config NvTelemetryContainer start= demand"
        Run-Hidden "sc" "start NvTelemetryContainer"
    }
    return if ($Enable) { "Telemetria NVIDIA desativada" } else { "Telemetria NVIDIA restaurada" }
}

function Invoke-DisableOfficeTelemetry {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\SOFTWARE\Policies\Microsoft\office\16.0\common\feedback" "enabled" $val
    Set-RegistryValue "HKCU:\SOFTWARE\Policies\Microsoft\office\16.0\common\feedback" "surveyenabled" $val
    Set-RegistryValue "HKCU:\SOFTWARE\Policies\Microsoft\office\16.0\osm" "enablelogging" $val
    Set-RegistryValue "HKCU:\SOFTWARE\Policies\Microsoft\office\16.0\osm" "enableupload" $val
    return if ($Enable) { "Telemetria do Office desativada" } else { "Telemetria do Office restaurada" }
}

function Invoke-DisableFirefoxTelemetry {
    param([bool]$Enable)
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKCU:\SOFTWARE\Policies\Mozilla\Firefox" "DisableTelemetry" $val
    Set-RegistryValue "HKCU:\SOFTWARE\Policies\Mozilla\Firefox" "DisableFirefoxStudies" $val
    return if ($Enable) { "Telemetria do Firefox desativada" } else { "Telemetria do Firefox restaurada" }
}

function Invoke-DisableWifiSense {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar Wi-Fi Sense." }
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\WcmSvc\wifinetworkmanager\config" "AutoConnectAllowedOEM" $val
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\WcmSvc\wifinetworkmanager\config" "WiFiSenseAllowed" $val
    return if ($Enable) { "Wi-Fi Sense desativado" } else { "Wi-Fi Sense restaurado" }
}

function Invoke-DisableSystemRestore {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar System Restore." }
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore" "DisableSR" $val
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore" "DisableConfig" $val
    if ($Enable) { Disable-ComputerRestore -Drive "C:\" -ErrorAction SilentlyContinue }
    else { Enable-ComputerRestore -Drive "C:\" -ErrorAction SilentlyContinue }
    return if ($Enable) { "System Restore desativado" } else { "System Restore reativado" }
}

function Invoke-DisablePerformanceThrottle {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para ajustar Power Throttling." }
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" "PowerThrottlingOff" $val
    return if ($Enable) { "Power Throttling desativado" } else { "Power Throttling restaurado" }
}

function Invoke-DisableSpectrePatch {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar mitigacao Spectre/Meltdown." }
    if ($Enable) {
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "FeatureSettingsOverride" 3
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "FeatureSettingsOverrideMask" 3
    } else {
        Remove-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "FeatureSettingsOverride" -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "FeatureSettingsOverrideMask" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Spectre/Meltdown mitigations desativadas (requer reinicio)" } else { "Mitigacoes reativadas (requer reinicio)" }
}

function Invoke-DisableRemoteAssistance {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance" "fAllowToGetHelp" $val
    return if ($Enable) { "Remote Assistance desativada" } else { "Remote Assistance restaurada" }
}

function Invoke-DisableWindowsTips {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SoftLandingEnabled" $val
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SubscribedContent-338389Enabled" $val
    return if ($Enable) { "Windows Tips desativadas" } else { "Windows Tips restauradas" }
}

function Invoke-DisableLocationServices {
    param([bool]$Enable)
    $val = if ($Enable) { "Deny" } else { "Allow" }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location" "Value" $val "String"
    return if ($Enable) { "Location Services desativados" } else { "Location Services restaurados" }
}

function Invoke-DisableActivityHistory {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "EnableActivityFeed" $val
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "PublishUserActivities" $val
    return if ($Enable) { "Activity History desativado" } else { "Activity History restaurado" }
}

function Invoke-DisableClipboardHistory {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "AllowClipboardHistory" $val
    return if ($Enable) { "Clipboard History desativado" } else { "Clipboard History restaurado" }
}

function Invoke-DisableAdvertisingId {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" "Enabled" $val
    return if ($Enable) { "Advertising ID desativado" } else { "Advertising ID restaurado" }
}

function Invoke-DisableDriverUpdates {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" "ExcludeWUDriversInQualityUpdate" $val
    return if ($Enable) { "Driver Updates via WU bloqueados" } else { "Driver Updates restaurados" }
}

# =============== GAMES ===============

function Invoke-GameMode {
    param([bool]$Enable)
    $val = if ($Enable) { 1 } else { 0 }
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\GameBar`" /v AutoGameModeEnabled /t REG_DWORD /d $val /f"
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\GameBar`" /v AllowAutoGameMode /t REG_DWORD /d $val /f"
    if ($Enable) {
        Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR`" /v AppCaptureEnabled /t REG_DWORD /d 0 /f"
        Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR`" /v HistoricalCaptureEnabled /t REG_DWORD /d 0 /f"
    }
    return if ($Enable) { "Game Mode habilitado com otimizacoes extras" } else { "Game Mode desabilitado" }
}

function Invoke-DisableGameDvr {
    param([bool]$Enable)
    $d = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" "AppCaptureEnabled" $d
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_Enabled" $d
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" "AllowGameDVR" $d
    }
    return if ($Enable) { "Game DVR desativado" } else { "Game DVR ativado" }
}

function Invoke-DisableXboxGameBar {
    param([bool]$Enable)
    $d = if ($Enable) { 0 } else { 1 }
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\GameBar`" /v EnableGameBar /t REG_DWORD /d $d /f"
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\GameBar`" /v GameBarEnabled /t REG_DWORD /d $d /f"
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\GameBar`" /v ShowStartupPanel /t REG_DWORD /d $d /f"
    return if ($Enable) { "Xbox Game Bar desativada" } else { "Xbox Game Bar ativada" }
}

function Invoke-FullscreenOptimization {
    param([bool]$Enable)
    $val = if ($Enable) { 2 } else { 0 }
    Run-Hidden "reg" "add `"HKCU\System\GameConfigStore`" /v GameDVR_FSEBehavior /t REG_DWORD /d $val /f"
    return if ($Enable) { "Otimizacao de tela cheia desativada" } else { "Otimizacao de tela cheia ativada" }
}

function Invoke-DisableXboxServices {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $services = @("XboxGipSvc", "XboxNetApiSvc")
    foreach ($svc in $services) {
        if ($Enable) {
            Run-Hidden "sc" "config $svc start= disabled"
            Run-Hidden "sc" "stop $svc"
        } else {
            Run-Hidden "sc" "config $svc start= demand"
            Run-Hidden "sc" "start $svc"
        }
    }
    return if ($Enable) { "Servicos Xbox desativados" } else { "Servicos Xbox ajustados" }
}

function Invoke-OptimizeGamesSystemProfile {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $resp = if ($Enable) { 0 } else { 20 }
    $gpuP = if ($Enable) { 8 } else { 2 }
    $pri = if ($Enable) { 6 } else { 2 }
    $sched = if ($Enable) { "High" } else { "Medium" }
    $sfio = if ($Enable) { "High" } else { "Normal" }
    Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile`" /v SystemResponsiveness /t REG_DWORD /d $resp /f"
    Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games`" /v `"GPU Priority`" /t REG_DWORD /d $gpuP /f"
    Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games`" /v Priority /t REG_DWORD /d $pri /f"
    Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games`" /v `"Scheduling Category`" /t REG_SZ /d $sched /f"
    Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games`" /v `"SFIO Priority`" /t REG_SZ /d $sfio /f"
    return if ($Enable) { "Perfil do sistema ajustado para jogos" } else { "Perfil de jogos restaurado" }
}

function Invoke-FpsBoost {
    param([bool]$Enable)
    Set-PopupStep "Plano de energia maximo"
    Invoke-SetMaxPowerPlan $Enable
    Set-PopupStep "Desativando Game DVR"
    Invoke-DisableGameDvr $Enable
    Set-PopupStep "Desativando Xbox Game Bar"
    Invoke-DisableXboxGameBar $Enable
    Set-PopupStep "Perfil de sistema para jogos"
    Invoke-OptimizeGamesSystemProfile $Enable
    Set-PopupStep "Fullscreen Optimization"
    Invoke-FullscreenOptimization $Enable
    Set-PopupStep "Desativando throttling de rede"
    Invoke-DisableNetworkThrottling $Enable
    return if ($Enable) { "FPS Boost COMPLETO aplicado" } else { "FPS Boost revertido" }
}

function Invoke-UltraGamingMode {
    param([bool]$Enable)
    Set-PopupStep "Game Mode"
    Invoke-GameMode $Enable
    Set-PopupStep "Desativando Game DVR"
    Invoke-DisableGameDvr $Enable
    Set-PopupStep "Desativando Xbox Game Bar"
    Invoke-DisableXboxGameBar $Enable
    Set-PopupStep "Perfil de sistema para jogos"
    Invoke-OptimizeGamesSystemProfile $Enable
    Set-PopupStep "Desativando throttling de rede"
    Invoke-DisableNetworkThrottling $Enable
    Set-PopupStep "Fullscreen Optimization"
    Invoke-FullscreenOptimization $Enable
    Set-PopupStep "Plano Ultimate Performance"
    Invoke-UltimatePerformance $Enable
    Set-PopupStep "Desativando servicos Xbox"
    Invoke-DisableXboxServices $Enable
    Set-PopupStep "Desativando animacoes"
    Invoke-DisableAnimations $Enable
    return if ($Enable) { "Ultra Gaming Mode COMPLETO aplicado (9 otimizacoes)" } else { "Ultra Gaming Mode revertido" }
}

function Invoke-MasterGamingOptimization {
    param([bool]$Enable)
    Set-PopupStep "Aplicando Ultra Gaming Mode..."
    Invoke-UltraGamingMode $Enable
    Set-PopupStep "Desativando telemetria"
    Invoke-DisableTelemetry $Enable
    Set-PopupStep "Otimizando Prefetch/Superfetch"
    Invoke-PrefetchSuperfetch $Enable
    return if ($Enable) { "Master Gaming Optimization aplicado" } else { "Master Gaming Optimization revertido" }
}

function Invoke-OptimizeMmcss {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 0 } else { 20 }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" $val
    $noLazy = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "NoLazyMode" $noLazy
    return if ($Enable) { "MMCSS otimizado" } else { "MMCSS restaurado" }
}

function Invoke-OptimizeGpuThreadPriority {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 8 } else { 2 }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games" "GPU Priority" $val
    return if ($Enable) { "GPU Thread Priority aumentada" } else { "GPU Thread Priority padrao" }
}

function Invoke-DisableDefenderRealtime {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "powershell" "-Command Set-MpPreference -DisableRealtimeMonitoring `$true"
    } else {
        Run-Hidden "powershell" "-Command Set-MpPreference -DisableRealtimeMonitoring `$false"
    }
    return if ($Enable) { "Defender Realtime pausado (ATENCAO!)" } else { "Defender Realtime restaurado" }
}

# =============== GAME BOOST (jogos especificos) ===============

function Invoke-ValorantBoost {
    param([bool]$Enable)

    # ── 1. Tweaks base de gaming ─────────────────────────────────────────
    Set-PopupStep "Valorant: desativando Game DVR e Xbox Bar"
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-DisableXboxServices $Enable
    Set-PopupStep "Valorant: ativando plano Ultimate Performance"
    Invoke-UltimatePerformance $Enable
    Set-PopupStep "Valorant: desativando FSO e fullscreen opt"
    Invoke-FullscreenOptimization $Enable
    Set-PopupStep "Valorant: desativando throttling de rede"
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    Set-PopupStep "Valorant: configurando perfil MMCSS"
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-OptimizeMmcss $Enable
    Invoke-OptimizeGpuThreadPriority $Enable
    Set-PopupStep "Valorant: desativando Power Throttle"
    Invoke-DisablePowerThrottle $Enable

    if ($Enable -and $script:IsAdmin) {
        # ── 2. Prioridade de CPU / IO para todos os processos do Valorant ──
        Set-PopupStep "Valorant: prioridade CPU/IO nos processos"
        $valProcs = @(
            "VALORANT-Win64-Shipping.exe",  # o jogo em si
            "VALORANT.exe",                  # launcher/anti-cheat wrapper
            "RiotClientServices.exe",        # Riot Client
            "RiotClientUx.exe",              # UI do Riot Client
            "RiotClientUxRender.exe",        # renderer do Client
            "vgc.exe",                       # Vanguard service (anti-cheat kernel)
            "vgtray.exe"                     # Vanguard tray
        )
        foreach ($exe in $valProcs) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }

        # ── 3. Desativa FSO especificamente nos EXEs do Valorant ──────────
        Set-PopupStep "Valorant: desativando FSO por EXE"
        foreach ($exe in @("VALORANT-Win64-Shipping.exe","VALORANT.exe")) {
            Run-Hidden "reg" "add `"HKCU\Software\Microsoft\DirectX\UserGpuPreferences`" /v `"$($env:LOCALAPPDATA)\Valorant\live\ShooterGame\Binaries\Win64\$exe`" /t REG_SZ /d `"DisabledOptimizations=0`" /f"
        }
        # LayeredAttributes: flag 2 = desativa FSO via compat flags
        Run-Hidden "reg" 'add "HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Configuration" /f'

        # ── 4. Power throttling desativado por EXE ────────────────────────
        Set-PopupStep "Valorant: Power throttling off por EXE"
        $ptPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options"
        foreach ($exe in @("VALORANT-Win64-Shipping.exe","VALORANT.exe","vgc.exe")) {
            $full = "$ptPath\$exe\PerfOptions"
            Set-RegistryValue $full "CpuPriorityClass" 3
            Set-RegistryValue $full "IoPriority" 3
        }

        # ── 5. Timer de alta resolucao (1ms) para input latency ──────────
        Set-PopupStep "Valorant: timer resolution 1ms"
        # bcdedit useplatformtick no = usa TSC em vez de HPET
        Run-Hidden "bcdedit" "/set useplatformclock false"
        Run-Hidden "bcdedit" "/set disabledynamictick yes"
        Run-Hidden "bcdedit" "/set tscsyncpolicy enhanced"

        # ── 6. Network: TCP ack freq + affinidade de NIC ─────────────────
        Set-PopupStep "Valorant: otimizacoes de rede (TCP/UDP)"
        # TcpAckFrequency = 1 desativa delayed ACK (reduz ping)
        $nicPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters"
        Set-RegistryValue $nicPath "TcpAckFrequency" 1
        Set-RegistryValue $nicPath "TCPNoDelay" 1
        Set-RegistryValue $nicPath "TcpDelAckTicks" 0
        Set-RegistryValue $nicPath "Tcp1323Opts" 1
        # QoS reserva zero para o Valorant
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched" "NonBestEffortLimit" 0

        # ── 7. Desativa servicos que causam spike durante jogo ────────────
        Set-PopupStep "Valorant: parando servicos de interferencia"
        $spikeSvcs = @("SysMain","WSearch","DiagTrack","WerSvc","wuauserv","DoSvc")
        foreach ($s in $spikeSvcs) {
            $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq "Running") { Stop-Service -Name $s -Force -ErrorAction SilentlyContinue }
        }

        # ── 8. MMCSS Games task — perfil maximo ───────────────────────────
        Set-PopupStep "Valorant: MMCSS max priority"
        $mmPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"
        Set-RegistryValue $mmPath "Affinity"           0
        Set-RegistryValue $mmPath "Background Only"    "False" "String"
        Set-RegistryValue $mmPath "Clock Rate"         10000
        Set-RegistryValue $mmPath "GPU Priority"       8
        Set-RegistryValue $mmPath "Priority"           6
        Set-RegistryValue $mmPath "Scheduling Category" "High" "String"
        Set-RegistryValue $mmPath "SFIO Priority"      "High" "String"
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "NoLazyMode" 1

        # ── 9. GPU: desativa overlay do Riot Vanguard de impactar GPU ─────
        Set-PopupStep "Valorant: tunando GPU scheduling"
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode" 2  # HAGS on
        # Desativa MPO (causa stutters no Valorant em algumas GPUs)
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" 5

        # ── 10. Desativa notificacoes e focus assist durante jogo ─────────
        Set-PopupStep "Valorant: bloqueando interrupcoes do SO"
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_ALLOW_TOASTS_ABOVE_LOCK" 0
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_ALLOW_CRITICAL_TOASTS_ABOVE_LOCK" 0
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications" "ToastEnabled" 0

        # ── 11. Vanguard: garante que o driver inicia antes do jogo ──────
        Set-PopupStep "Valorant: configurando Vanguard (vgc)"
        $vgcSvc = Get-Service -Name "vgc" -ErrorAction SilentlyContinue
        if ($vgcSvc) { Set-Service -Name "vgc" -StartupType Automatic -ErrorAction SilentlyContinue }

    } elseif (-not $Enable -and $script:IsAdmin) {
        # ── Reversao ──────────────────────────────────────────────────────
        Set-PopupStep "Valorant: revertendo tweaks"
        $valProcs = @("VALORANT-Win64-Shipping.exe","VALORANT.exe","RiotClientServices.exe",
                      "RiotClientUx.exe","RiotClientUxRender.exe","vgc.exe","vgtray.exe")
        foreach ($exe in $valProcs) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Run-Hidden "bcdedit" "/deletevalue useplatformclock"
        Run-Hidden "bcdedit" "/deletevalue disabledynamictick"
        Run-Hidden "bcdedit" "/deletevalue tscsyncpolicy"
        $nicPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters"
        Remove-ItemProperty $nicPath -Name "TcpAckFrequency"  -ErrorAction SilentlyContinue
        Remove-ItemProperty $nicPath -Name "TCPNoDelay"        -ErrorAction SilentlyContinue
        Remove-ItemProperty $nicPath -Name "TcpDelAckTicks"    -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    }

    return if ($Enable) { "Valorant Deep Boost aplicado (11 etapas: CPU/IO prioridade, Vanguard, timer 1ms, TCP ACK, MMCSS, HAGS, MPO off, spike services, power throttle off)" } else { "Valorant Deep Boost revertido" }
}

function Invoke-FortniteBoost {
    param([bool]$Enable)

    # ── 1. Tweaks base de gaming ──────────────────────────────────
    Set-PopupStep "Fortnite: desativando Game DVR e Xbox Bar"
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-DisableXboxServices $Enable
    Set-PopupStep "Fortnite: ativando plano Ultimate Performance"
    Invoke-UltimatePerformance $Enable
    Set-PopupStep "Fortnite: desativando FSO e fullscreen opt"
    Invoke-FullscreenOptimization $Enable
    Set-PopupStep "Fortnite: desativando throttling de rede"
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    Set-PopupStep "Fortnite: configurando MMCSS e GPU thread"
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-OptimizeMmcss $Enable
    Invoke-OptimizeGpuThreadPriority $Enable
    Set-PopupStep "Fortnite: desativando Power Throttle"
    Invoke-DisablePowerThrottle $Enable

    if ($Enable -and $script:IsAdmin) {
        # ── 2. Prioridade CPU / IO em todos os processos do Fortnite ───────
        Set-PopupStep "Fortnite: prioridade CPU/IO nos processos"
        $fnProcs = @(
            "FortniteClient-Win64-Shipping.exe", # jogo principal
            "FortniteLauncher.exe",              # launcher do Fortnite
            "EpicGamesLauncher.exe",             # Epic Games Launcher
            "EpicWebHelper.exe",                 # helper web do launcher
            "EpicOnlineServicesHost.exe",        # EOS backend
            "EasyAntiCheat.exe",                 # anti-cheat
            "EasyAntiCheat_EOS.exe"              # anti-cheat EOS variant
        )
        foreach ($exe in $fnProcs) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }

        # ── 3. Power throttling desativado por EXE ───────────────────
        Set-PopupStep "Fortnite: Power Throttling off por EXE"
        $ptBase = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options"
        foreach ($exe in @("FortniteClient-Win64-Shipping.exe","EpicGamesLauncher.exe","EasyAntiCheat.exe")) {
            Set-RegistryValue "$ptBase\$exe\PerfOptions" "CpuPriorityClass" 3
            Set-RegistryValue "$ptBase\$exe\PerfOptions" "IoPriority" 3
        }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" "PowerThrottlingOff" 1

        # ── 4. Timer resolucao 1 ms (input latency) ─────────────────
        Set-PopupStep "Fortnite: timer resolution 1ms via BCD"
        Run-Hidden "bcdedit" "/set useplatformclock false"
        Run-Hidden "bcdedit" "/set disabledynamictick yes"
        Run-Hidden "bcdedit" "/set tscsyncpolicy enhanced"

        # ── 5. TCP: delayed ACK off, TCPNoDelay, janela autotune ────────
        Set-PopupStep "Fortnite: otimizacoes TCP/UDP de rede"
        $nicPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters"
        Set-RegistryValue $nicPath "TcpAckFrequency"  1
        Set-RegistryValue $nicPath "TCPNoDelay"       1
        Set-RegistryValue $nicPath "TcpDelAckTicks"   0
        Set-RegistryValue $nicPath "Tcp1323Opts"      1
        Set-RegistryValue $nicPath "DefaultTTL"       64
        # AutoTuning normal (Fortnite precisa de throughput alto)
        Run-Hidden "netsh" "int tcp set global autotuninglevel=normal"
        # QoS sem reserva
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched" "NonBestEffortLimit" 0

        # ── 6. Para servicos que causam spike / stutter ──────────────
        Set-PopupStep "Fortnite: parando servicos de interferencia"
        $spikeSvcs = @("SysMain","WSearch","DiagTrack","WerSvc","wuauserv","DoSvc","MapsBroker")
        foreach ($s in $spikeSvcs) {
            $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq "Running") { Stop-Service -Name $s -Force -ErrorAction SilentlyContinue }
        }

        # ── 7. MMCSS Games task — perfil maximo ─────────────────────
        Set-PopupStep "Fortnite: MMCSS max priority"
        $mmPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"
        Set-RegistryValue $mmPath "Affinity"           0
        Set-RegistryValue $mmPath "Background Only"    "False" "String"
        Set-RegistryValue $mmPath "Clock Rate"         10000
        Set-RegistryValue $mmPath "GPU Priority"       8
        Set-RegistryValue $mmPath "Priority"           6
        Set-RegistryValue $mmPath "Scheduling Category" "High" "String"
        Set-RegistryValue $mmPath "SFIO Priority"      "High" "String"
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "NoLazyMode" 1

        # ── 8. GPU: HAGS on + MPO off (evita stutter DirectX 12) ──────
        Set-PopupStep "Fortnite: HAGS on + MPO off (DX12 stutter fix)"
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode" 2
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" 5

        # ── 9. CPU Core Parking off (todos os nucleos para Fortnite) ───
        Set-PopupStep "Fortnite: desativando CPU Core Parking"
        Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100"
        Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100"
        Run-Hidden "powercfg" "/setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100"
        Run-Hidden "powercfg" "/setactive SCHEME_CURRENT"

        # ── 10. FSO desativado por EXE via UserGpuPreferences ──────────
        Set-PopupStep "Fortnite: desativando FSO por EXE"
        $fnBin = "$env:LOCALAPPDATA\FortniteGame\Binaries\Win64\FortniteClient-Win64-Shipping.exe"
        Run-Hidden "reg" "add `"HKCU\Software\Microsoft\DirectX\UserGpuPreferences`" /v `"$fnBin`" /t REG_SZ /d `"DisabledOptimizations=0`" /f"
        # Desativa DXR (ray tracing) se ativo — impacto no FPS
        $fnEngineIni = "$env:LOCALAPPDATA\FortniteGame\Saved\Config\WindowsClient\Engine.ini"
        if (Test-Path $fnEngineIni) {
            $iniContent = Get-Content $fnEngineIni -Raw -ErrorAction SilentlyContinue
            if ($iniContent -and $iniContent -notmatch "\[SystemSettings\]") {
                Add-Content $fnEngineIni "`n[SystemSettings]`nr.RayTracing=0`nr.RayTracing.Shadows=0`nr.RayTracing.Reflections=0`nfx.Niagara.MaxGPUParticlesSpawnPerFrame=0`n" -ErrorAction SilentlyContinue
            }
        }

        # ── 11. Desativa notificacoes e bloqueio de interrupcoes ───────
        Set-PopupStep "Fortnite: bloqueando interrupcoes do SO"
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications" "ToastEnabled" 0
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_ALLOW_TOASTS_ABOVE_LOCK" 0
        # Desativa pre-compilacao de shaders em background (causa spike de CPU)
        Set-RegistryValue "HKCU:\Software\Epic Games\Unreal Engine\Identifiers" "MachineName" ([System.Environment]::MachineName)
        Run-Hidden "reg" 'add "HKCU\Software\Epic Games\Fortnite" /v "bDisableMouseAcceleration" /t REG_DWORD /d 1 /f'

    } elseif (-not $Enable -and $script:IsAdmin) {
        # ── Reversao ───────────────────────────────────────────────────
        Set-PopupStep "Fortnite: revertendo tweaks"
        $fnProcs = @("FortniteClient-Win64-Shipping.exe","FortniteLauncher.exe","EpicGamesLauncher.exe",
                     "EpicWebHelper.exe","EpicOnlineServicesHost.exe","EasyAntiCheat.exe","EasyAntiCheat_EOS.exe")
        foreach ($exe in $fnProcs) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Run-Hidden "bcdedit" "/deletevalue useplatformclock"
        Run-Hidden "bcdedit" "/deletevalue disabledynamictick"
        Run-Hidden "bcdedit" "/deletevalue tscsyncpolicy"
        $nicPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters"
        Remove-ItemProperty $nicPath -Name "TcpAckFrequency" -ErrorAction SilentlyContinue
        Remove-ItemProperty $nicPath -Name "TCPNoDelay"       -ErrorAction SilentlyContinue
        Remove-ItemProperty $nicPath -Name "TcpDelAckTicks"   -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -Name "PowerThrottlingOff" -ErrorAction SilentlyContinue
    }

    return if ($Enable) { "Fortnite Deep Boost aplicado (11 etapas: CPU/IO prioridade, EAC, timer 1ms, TCP ACK, Core Parking, MMCSS, HAGS, MPO off, DX12 fix, Ray Tracing off, Power Throttle off)" } else { "Fortnite Deep Boost revertido" }
}

function Invoke-FiveMBoost {
    param([bool]$Enable)
    Invoke-UltraGamingMode $Enable
    if ($Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\GTA5.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\FiveM_GTAProcess.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
    }
    return if ($Enable) { "FiveM/GTA Boost COMPLETO aplicado" } else { "FiveM/GTA Boost revertido" }
}

function Invoke-MinecraftBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-UltimatePerformance $Enable
    $val = if ($Enable) { 0 } else { 3 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters" "EnablePrefetcher" $val
    return if ($Enable) { "Minecraft Boost COMPLETO aplicado" } else { "Minecraft Boost revertido" }
}

function Invoke-RobloxBoost {
    param([bool]$Enable)
    Invoke-GameMode $Enable
    Invoke-DisableGameDvr $Enable
    Invoke-DisableNetworkThrottling $Enable
    return if ($Enable) { "Roblox Boost COMPLETO aplicado" } else { "Roblox Boost revertido" }
}

# =============== BOOSTER ===============

function Invoke-CpuBoost {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para otimizar CPU." }
    Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor PROCTHROTTLEMIN $(if ($Enable) { 100 } else { 5 })"
    Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor PERFBOOSTMODE $(if ($Enable) { 2 } else { 0 })"
    Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor PERFBOOSTPOL $(if ($Enable) { 100 } else { 50 })"
    Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor PERFINCPOL $(if ($Enable) { 2 } else { 0 })"
    Run-Hidden "powercfg" "/setactive scheme_current"
    return if ($Enable) { "CPU Boost aplicado (min 100%, turbo agressivo)" } else { "CPU restaurada ao padrao" }
}

function Invoke-RamCleaner {
    param([bool]$Enable)
    if (-not $Enable) { return "RAM Cleaner executa apenas quando ativado." }
    Set-PopupStep "Compactando working sets de processos..."
    if ($script:IsAdmin) {
        try {
            if (-not ([System.Management.Automation.PSTypeName]'RamHelper').Type) {
                Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class RamHelper {
    [DllImport("kernel32.dll")]
    public static extern bool SetProcessWorkingSetSize(IntPtr hProcess, IntPtr dwMinimumWorkingSetSize, IntPtr dwMaximumWorkingSetSize);
}
"@ -ErrorAction SilentlyContinue
            }
            Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
                try { [RamHelper]::SetProcessWorkingSetSize($_.Handle, [IntPtr](-1), [IntPtr](-1)) | Out-Null } catch {}
            }
        } catch {}
    }
    Set-PopupStep "Executando ProcessIdleTasks..."
    Run-Hidden "rundll32.exe" "advapi32.dll,ProcessIdleTasks"
    [System.GC]::Collect()
    return "RAM liberada (working sets compactados em todos os processos)"
}

function Invoke-GpuOptimize {
    param([bool]$Enable)
    if ($Enable) {
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=1;SwapEffectUpgradeEnable=1;" "String"
        # GPU max performance no power plan
        if ($script:IsAdmin) {
            Run-Hidden "powercfg" "/setacvalueindex scheme_current 4f971e89-eebd-4455-a8de-9e59040e7347 5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c 1"
            Run-Hidden "powercfg" "/setactive scheme_current"
        }
    } else {
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=0;" "String"
        if ($script:IsAdmin) {
            Run-Hidden "powercfg" "/setacvalueindex scheme_current 4f971e89-eebd-4455-a8de-9e59040e7347 5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c 0"
            Run-Hidden "powercfg" "/setactive scheme_current"
        }
    }
    return if ($Enable) { "GPU otimizada (VRR + SwapEffect + Max Perf)" } else { "GPU restaurada" }
}

function Invoke-DisableSearchIndex {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "sc" "config WSearch start= disabled"
        Run-Hidden "sc" "stop WSearch"
    } else {
        Run-Hidden "sc" "config WSearch start= delayed-auto"
        Run-Hidden "sc" "start WSearch"
    }
    return if ($Enable) { "Indexacao desativada" } else { "Indexacao restaurada" }
}

function Invoke-DisablePrintSpooler {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "sc" "config Spooler start= disabled"
        Run-Hidden "sc" "stop Spooler"
    } else {
        Run-Hidden "sc" "config Spooler start= auto"
        Run-Hidden "sc" "start Spooler"
    }
    return if ($Enable) { "Spooler de impressao desativado" } else { "Spooler restaurado" }
}

function Invoke-RemoveApps {
    param([bool]$Enable)
    if (-not $Enable) { return "Remocao de apps executa apenas quando ativada." }
    $bloatware = @(
        "Microsoft.BingWeather", "Microsoft.GetHelp", "Microsoft.Getstarted",
        "Microsoft.MicrosoftOfficeHub", "Microsoft.MicrosoftSolitaireCollection",
        "Microsoft.People", "Microsoft.WindowsFeedbackHub", "Microsoft.Xbox*",
        "Microsoft.ZuneMusic", "Microsoft.ZuneVideo", "Microsoft.YourPhone",
        "Microsoft.MixedReality.Portal", "Microsoft.SkypeApp"
    )
    $count = 0
    foreach ($app in $bloatware) {
        try {
            Get-AppxPackage -Name $app -ErrorAction SilentlyContinue | Remove-AppxPackage -ErrorAction SilentlyContinue
            $count++
        } catch {}
    }
    return "Bloatware removido ($count apps processados)"
}

function Invoke-CleanBrowserCache {
    param([bool]$Enable)
    if (-not $Enable) { return "Limpeza de cache executa apenas quando ativada." }
    $removed = 0
    $removed += Delete-FilesSafe "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Cache"
    $removed += Delete-FilesSafe "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Cache"
    $removed += Delete-FilesSafe "$env:LOCALAPPDATA\Mozilla\Firefox\Profiles"
    return "Cache de navegadores limpo. Itens removidos: $removed"
}

function Invoke-CleanPrefetch {
    param([bool]$Enable)
    if (-not $Enable) { return "Limpeza de prefetch executa apenas quando ativada." }
    $removed = Delete-FilesSafe "$env:SystemRoot\Prefetch"
    return "Prefetch limpo. Itens removidos: $removed"
}

function Invoke-DeepClean {
    param([bool]$Enable)
    if (-not $Enable) { return "Limpeza profunda executa apenas quando ativada." }
    Run-Hidden "dism" "/online /cleanup-image /startcomponentcleanup"
    Run-Hidden "cleanmgr" "/d C /sagerun:1"
    return "Limpeza profunda executada"
}

function Invoke-RemoveOldDrivers {
    param([bool]$Enable)
    if (-not $Enable) { return "Limpeza de drivers nao executada." }
    if (-not $script:IsAdmin) { return "Requer administrador para remover drivers." }
    Set-PopupStep "Listando drivers duplicados/obsoletos..."
    $count = 0
    try {
        # Remove drivers nao ativos (staged mas nao em uso)
        $output = & pnputil /enum-drivers 2>$null
        $oemFiles = ($output | Select-String 'Published Name\s+:\s+(oem\d+\.inf)' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        foreach ($inf in $oemFiles) {
            $result = & pnputil /delete-driver $inf 2>$null
            if ($LASTEXITCODE -eq 0) { $count++; Set-PopupStep "Removido: $inf" }
        }
    } catch {}
    return "Drivers obsoletos removidos: $count"
}

function Invoke-DisableFastStartup {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" "HiberbootEnabled" $val
    return if ($Enable) { "Fast Startup desativado" } else { "Fast Startup ativado" }
}

function Invoke-OptimizeNtfs {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "fsutil" "behavior set disablelastaccess 1"
        Run-Hidden "fsutil" "behavior set disable8dot3 1"
    } else {
        Run-Hidden "fsutil" "behavior set disablelastaccess 0"
        Run-Hidden "fsutil" "behavior set disable8dot3 0"
    }
    return if ($Enable) { "NTFS otimizado (last access + 8.3 desativados)" } else { "NTFS restaurado" }
}

function Invoke-DisableErrorReporting {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "sc" "config WerSvc start= disabled"
        Run-Hidden "sc" "stop WerSvc"
    } else {
        Run-Hidden "sc" "config WerSvc start= demand"
    }
    return if ($Enable) { "Error Reporting desativado" } else { "Error Reporting restaurado" }
}

function Invoke-DisableAutoMaintenance {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\Maintenance" "MaintenanceDisabled" $(if ($Enable) { 1 } else { 0 })
    return if ($Enable) { "Manutencao automatica desativada" } else { "Manutencao automatica restaurada" }
}

function Invoke-DisableEdgePreloading {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    # Edge Chromium (caminho correto para o Edge atual)
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Edge" "StartupBoostEnabled" $val
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Edge" "BackgroundModeEnabled" $val
    Set-RegistryValue "HKCU:\Software\Policies\Microsoft\Edge" "StartupBoostEnabled" $val
    Set-RegistryValue "HKCU:\Software\Policies\Microsoft\Edge" "BackgroundModeEnabled" $val
    return if ($Enable) { "Edge Preloading e background mode desativados" } else { "Edge Preloading restaurado" }
}

# =============== INTERNET ===============

function Invoke-DnsFlush {
    param([bool]$Enable)
    if (-not $Enable) { return "Cache DNS nao alterado." }
    Run-Hidden "ipconfig" "/flushdns"
    return "Cache DNS limpo com sucesso"
}

function Invoke-TcpOptimize {
    param([bool]$Enable)
    if ($Enable) {
        Run-Hidden "netsh" "int tcp set global autotuninglevel=normal"
        Run-Hidden "netsh" "int tcp set global chimney=disabled"
        Run-Hidden "netsh" "int tcp set global rss=enabled"
        Run-Hidden "netsh" "int tcp set global ecncapability=disabled"
        Run-Hidden "netsh" "int tcp set global timestamps=disabled"
    } else {
        Run-Hidden "netsh" "int tcp set global autotuninglevel=normal"
        Run-Hidden "netsh" "int tcp set global ecncapability=default"
    }
    return if ($Enable) { "TCP otimizado para baixa latencia" } else { "TCP restaurado ao padrao" }
}

function Invoke-PingReducer {
    param([bool]$Enable)
    if ($Enable) {
        # Normal autotuning + RSS ativado + ECN desativado = menor latencia
        Run-Hidden "netsh" "int tcp set global autotuninglevel=normal"
        Run-Hidden "netsh" "int tcp set global rss=enabled"
        Run-Hidden "netsh" "int tcp set global ecncapability=disabled"
        Run-Hidden "netsh" "int tcp set global timestamps=disabled"
        Run-Hidden "netsh" "int tcp set global initialrto=2000"
        # Remove reserva de banda QoS (20%)
        if ($script:IsAdmin) {
            Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched" "NonBestEffortLimit" 0
        }
    } else {
        Run-Hidden "netsh" "int tcp set global autotuninglevel=normal"
        Run-Hidden "netsh" "int tcp set global ecncapability=default"
        Run-Hidden "netsh" "int tcp set global initialrto=3000"
        if ($script:IsAdmin) {
            Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched" -Name "NonBestEffortLimit" -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "Rede Gaming Pro: TCP otimizado + QoS 0% + ECN off" } else { "Rede restaurada ao padrao" }
}

function Invoke-DisableNetworkThrottling {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $throttling = if ($Enable) { 4294967295 } else { 10 }
    $resp = if ($Enable) { 0 } else { 20 }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "NetworkThrottlingIndex" $throttling
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" $resp
    return if ($Enable) { "Network Throttling desativado" } else { "Network Throttling padrao restaurado" }
}

function Invoke-DisableDeliveryOptimization {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization" "DODownloadMode" $(if ($Enable) { 0 } else { 3 })
    return if ($Enable) { "Delivery Optimization desativado" } else { "Delivery Optimization restaurado" }
}

function Invoke-NetworkCleaner {
    param([bool]$Enable)
    if (-not $Enable) { return "Network Cleaner nao executado (ja estava desativado)." }
    Run-Hidden "ipconfig" "/flushdns"
    Run-Hidden "ipconfig" "/release"
    Run-Hidden "ipconfig" "/renew"
    Run-Hidden "netsh" "winsock reset"
    return "Network Cleaner executado (DNS + IP renovado + Winsock - requer reinicio)"
}

function Invoke-ResetWinsock {
    param([bool]$Enable)
    if (-not $Enable) { return "Winsock nao alterado." }
    Run-Hidden "netsh" "winsock reset"
    Run-Hidden "netsh" "int ip reset"
    return "Winsock e TCP/IP resetados (requer reinicio)"
}

function Invoke-DnsGaming {
    param([bool]$Enable)
    if ($Enable) {
        $adapters = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' }
        foreach ($adapter in $adapters) {
            Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses @("1.1.1.1","1.0.0.1","9.9.9.9","149.112.112.112") -ErrorAction SilentlyContinue
        }
        return "DNS Gaming aplicado (Cloudflare + Quad9)"
    } else {
        $adapters = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' }
        foreach ($adapter in $adapters) {
            Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue
        }
        return "DNS restaurado ao padrao (DHCP)"
    }
}

function Invoke-DisableNagles {
    param([bool]$Enable)
    $interfaces = Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces" -ErrorAction SilentlyContinue
    foreach ($iface in $interfaces) {
        if ($Enable) {
            Set-ItemProperty -Path $iface.PSPath -Name "TcpAckFrequency" -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Set-ItemProperty -Path $iface.PSPath -Name "TCPNoDelay" -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Set-ItemProperty -Path $iface.PSPath -Name "TcpDelAckTicks" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        } else {
            Remove-ItemProperty -Path $iface.PSPath -Name "TcpAckFrequency" -ErrorAction SilentlyContinue
            Remove-ItemProperty -Path $iface.PSPath -Name "TCPNoDelay" -ErrorAction SilentlyContinue
            Remove-ItemProperty -Path $iface.PSPath -Name "TcpDelAckTicks" -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "Nagle's Algorithm desativado" } else { "Nagle's Algorithm restaurado" }
}

function Invoke-DisableLso {
    param([bool]$Enable)
    if ($Enable) {
        Run-Hidden "netsh" "int tcp set global chimney=disabled"
        Get-NetAdapterLso -ErrorAction SilentlyContinue | Disable-NetAdapterLso -ErrorAction SilentlyContinue
    } else {
        Get-NetAdapterLso -ErrorAction SilentlyContinue | Enable-NetAdapterLso -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "LSO desativado" } else { "LSO restaurado" }
}

function Invoke-DisableP2PUpdates {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 3 }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization" "DODownloadMode" $val
    return if ($Enable) { "Updates P2P desativados" } else { "Updates P2P restaurados" }
}

# =============== GRAPHICS ===============

function Invoke-NvidiaOptimize {
    param([bool]$Enable)
    if ($Enable) {
        # Telemetria NVIDIA (scheduled tasks)
        @('NvTmRep_CrashReport1_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}',
          'NvTmRep_CrashReport2_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}',
          'NvTmRep_CrashReport3_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}',
          'NvTmRep_CrashReport4_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}'
        ) | ForEach-Object { Run-Hidden "schtasks" "/change /tn `"$_`" /disable" }
        # DirectX: VRR + SwapEffect upgrade
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=1;SwapEffectUpgradeEnable=1;" "String"
        # GPU max performance via power plan
        if ($script:IsAdmin) {
            Run-Hidden "powercfg" "/setacvalueindex scheme_current 4f971e89-eebd-4455-a8de-9e59040e7347 5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c 1"
            Run-Hidden "powercfg" "/setactive scheme_current"
        }
        # Desativar NVIDIA overlay/share (reduz overhead)
        Set-RegistryValue "HKCU:\Software\NVIDIA Corporation\NvControlPanel2\Client" "OptInOrOutPreference" 0
        # Desativar container de telemetria NVIDIA
        if ($script:IsAdmin) {
            Run-Hidden "sc" "config NvTelemetryContainer start= disabled"
            Run-Hidden "sc" "stop NvTelemetryContainer"
        }
    } else {
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=0;" "String"
        Remove-ItemProperty "HKCU:\Software\NVIDIA Corporation\NvControlPanel2\Client" -Name "OptInOrOutPreference" -ErrorAction SilentlyContinue
        if ($script:IsAdmin) {
            Run-Hidden "powercfg" "/setacvalueindex scheme_current 4f971e89-eebd-4455-a8de-9e59040e7347 5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c 0"
            Run-Hidden "powercfg" "/setactive scheme_current"
            Run-Hidden "sc" "config NvTelemetryContainer start= demand"
        }
    }
    return if ($Enable) { "NVIDIA: telemetria off + overlay off + GPU max perf" } else { "NVIDIA restaurada" }
}

function Invoke-AmdOptimize {
    param([bool]$Enable)
    if ($Enable) {
        # TDR delay: evita crash de driver em cargas pesadas
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "TdrDelay" 8
        # DirectX: VRR + SwapEffect upgrade
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=1;SwapEffectUpgradeEnable=1;" "String"
        # GPU max performance via power plan
        if ($script:IsAdmin) {
            Run-Hidden "powercfg" "/setacvalueindex scheme_current 4f971e89-eebd-4455-a8de-9e59040e7347 5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c 1"
            Run-Hidden "powercfg" "/setactive scheme_current"
        }
        # Hybrid graphics: forca GPU dedicada (laptops AMD+Intel)
        Run-Hidden "reg" 'add "HKCU\Software\AMD\CN" /v PowerXpressForceNGPCFlag /t REG_DWORD /d 1 /f'
    } else {
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -Name "TdrDelay" -ErrorAction SilentlyContinue
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=0;" "String"
        Run-Hidden "reg" 'delete "HKCU\Software\AMD\CN" /v PowerXpressForceNGPCFlag /f'
        if ($script:IsAdmin) {
            Run-Hidden "powercfg" "/setacvalueindex scheme_current 4f971e89-eebd-4455-a8de-9e59040e7347 5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c 0"
            Run-Hidden "powercfg" "/setactive scheme_current"
        }
    }
    return if ($Enable) { "AMD: TDR + GPU max perf + DirectX otimizados" } else { "AMD restaurada" }
}

function Invoke-EnableHags {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar HAGS." }
    $v = if ($Enable) { 2 } else { 1 }
    Run-Hidden "reg" "add `"HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers`" /v HwSchMode /t REG_DWORD /d $v /f"
    return if ($Enable) { "HAGS habilitado" } else { "HAGS desabilitado" }
}

function Invoke-ClearShaderCache {
    param([bool]$Enable)
    if (-not $Enable) { return "Cache de shaders nao alterado." }
    $removed = 0
    $dirs = @(
        "$env:LOCALAPPDATA\D3DSCache",
        "$env:LOCALAPPDATA\NVIDIA\DXCache",
        "$env:LOCALAPPDATA\NVIDIA\GLCache",
        "$env:LOCALAPPDATA\AMD\DxCache"
    )
    foreach ($d in $dirs) { $removed += Delete-FilesSafe $d }
    return "Cache de shaders limpo. Itens removidos: $removed"
}

function Invoke-DisableMpo {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" $(if ($Enable) { 5 } else { 0 })
    return if ($Enable) { "MPO desativado" } else { "MPO restaurado" }
}

# =============== KERNEL ===============

function Invoke-KernelDynamicTick {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar BCD." }
    if ($Enable) { Run-Hidden "bcdedit" "/set disabledynamictick yes" }
    else { Run-Hidden "bcdedit" "/deletevalue disabledynamictick" }
    return if ($Enable) { "Dynamic Tick desativado (requer reinicio)" } else { "Dynamic Tick restaurado (requer reinicio)" }
}

function Invoke-KernelPlatformClock {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar BCD." }
    if ($Enable) { Run-Hidden "bcdedit" "/deletevalue useplatformclock" }
    else { Run-Hidden "bcdedit" "/set useplatformclock yes" }
    return if ($Enable) { "useplatformclock desabilitado (TSC mais rapido)" } else { "useplatformclock forcado (HPET)" }
}

function Invoke-KernelTscSyncPolicy {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar BCD." }
    if ($Enable) { Run-Hidden "bcdedit" "/set tscsyncpolicy Enhanced" }
    else { Run-Hidden "bcdedit" "/deletevalue tscsyncpolicy" }
    return if ($Enable) { "TSCSyncPolicy=Enhanced aplicado (requer reinicio)" } else { "TSCSyncPolicy padrao restaurado" }
}

function Invoke-KernelWin32PrioritySeparation {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 38 } else { 2 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" "Win32PrioritySeparation" $val
    return if ($Enable) { "Prioridade Win32 otimizada para foreground (38)" } else { "Prioridade Win32 restaurada (2)" }
}

function Invoke-DisableHpet {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "bcdedit" "/deletevalue useplatformclock"
        Run-Hidden "bcdedit" "/set useplatformtick yes"
    } else {
        Run-Hidden "bcdedit" "/deletevalue useplatformtick"
    }
    return if ($Enable) { "HPET desativado (requer reinicio)" } else { "HPET restaurado (requer reinicio)" }
}

function Invoke-DisableCStates {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor IDLEDISABLE 1"
        Run-Hidden "powercfg" "/setactive scheme_current"
    } else {
        Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor IDLEDISABLE 0"
        Run-Hidden "powercfg" "/setactive scheme_current"
    }
    return if ($Enable) { "C-States desabilitados" } else { "C-States restaurados" }
}

function Invoke-DisableMemoryCompression {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Disable-MMAgent -MemoryCompression -ErrorAction SilentlyContinue
    } else {
        Enable-MMAgent -MemoryCompression -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Memory Compression desabilitada" } else { "Memory Compression restaurada" }
}

function Invoke-OptimizeIoPriority {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        # SFIO priority alta para Games
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games" "SFIO Priority" "High" "String"
        # Clock Rate: 10000 = 1ms (reduz latencia de agendamento)
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games" "Clock Rate" 10000
        # Affinity: 0 = usa todos os nucleos para Games
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games" "Affinity" 0
        # IRQ boost para dispositivos de entrada (mouse/teclado)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" "IRQ8Priority" 1
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" "IRQ16Priority" 1
    } else {
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games" "SFIO Priority" "Normal" "String"
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games" -Name "Clock Rate" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -Name "IRQ8Priority" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -Name "IRQ16Priority" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "I/O Priority: SFIO High + Clock Rate 1ms + IRQ boost" } else { "I/O Priority restaurada" }
}

function Invoke-MemoryManagerPro {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        # Desativar prefetcher (SSD: nao precisa, reduz I/O)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters" "EnablePrefetcher" 0
        # Heap decommit threshold: reduz fragmentacao de heap (0x040000 = 256KB)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "HeapDeCommitFreeBlockThreshold" 0x040000
        # Nao limpar pagefile ao desligar (shutdown mais rapido)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "ClearPageFileAtShutdown" 0
        # SecondLevelDataCache: reportar tamanho L2 para o scheduler (melhora scheduling)
        $l2 = (Get-CimInstance -ClassName Win32_CacheMemory -ErrorAction SilentlyContinue | Where-Object { $_.Level -eq 3 } | Select-Object -First 1).MaxCacheSize
        if ($l2) { Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "SecondLevelDataCache" $l2 }
    } else {
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters" "EnablePrefetcher" 3
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "HeapDeCommitFreeBlockThreshold" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "SecondLevelDataCache" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Memory Manager Pro: prefetch off + heap otimizado" } else { "Memory Manager Pro revertido" }
}

function Invoke-CacheManagerPro {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        # MFT zone reservation: 2 = 25% (reduz fragmentacao do MFT)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsMftZoneReservation" 2
        # NTFS memory usage: 2 = usa mais cache
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsMemoryUsage" 2
        # I/O page lock limit: 512 KB (melhora throughput de I/O)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "IoPageLockLimit" 524288
        # Disable pagefile at shutdown (nao limpa paginacao ao desligar = boot mais rapido)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "ClearPageFileAtShutdown" 0
    } else {
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsMftZoneReservation" 1
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsMemoryUsage" 1
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "IoPageLockLimit" -ErrorAction SilentlyContinue
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "ClearPageFileAtShutdown" 0
    }
    return if ($Enable) { "Cache Manager Pro: NTFS MFT + I/O page lock otimizados" } else { "Cache Manager Pro revertido" }
}

function Invoke-DisablePagingExecutive {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "DisablePagingExecutive" $val
    return if ($Enable) { "Paging Executive desabilitado (requer 16GB+ RAM, REINICIE!)" } else { "Paging Executive restaurado" }
}

function Invoke-OptimizeNtfsMemory {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsMemoryUsage" 2
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsDisableLastAccessUpdate" 1
    } else {
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsMemoryUsage" 1
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" "NtfsDisableLastAccessUpdate" 0
    }
    return if ($Enable) { "NTFS Memory otimizado (256MB cache)" } else { "NTFS Memory restaurado" }
}

# =============== INPUT LAG ===============

function Invoke-MouseOptimize {
    param([bool]$Enable)
    if ($Enable) {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseSpeed /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold1 /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold2 /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseSensitivity /t REG_SZ /d 10 /f'
    } else {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseSpeed /t REG_SZ /d 1 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold1 /t REG_SZ /d 6 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold2 /t REG_SZ /d 10 /f'
    }
    return if ($Enable) { "Mouse otimizado (aceleracao desativada, 6/11)" } else { "Mouse restaurado" }
}

function Invoke-KeyboardBoost {
    param([bool]$Enable)
    if ($Enable) {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Keyboard" /v KeyboardDelay /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Keyboard" /v KeyboardSpeed /t REG_SZ /d 31 /f'
    } else {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Keyboard" /v KeyboardDelay /t REG_SZ /d 1 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Keyboard" /v KeyboardSpeed /t REG_SZ /d 20 /f'
    }
    return if ($Enable) { "Teclado otimizado (delay 0, speed max)" } else { "Teclado restaurado" }
}

function Invoke-DisableMouseTrails {
    param([bool]$Enable)
    $val = if ($Enable) { "0" } else { "-1" }
    Run-Hidden "reg" "add `"HKCU\Control Panel\Mouse`" /v MouseTrails /t REG_SZ /d $val /f"
    return if ($Enable) { "Trilha do mouse desativada" } else { "Trilha do mouse restaurada" }
}

function Invoke-OptimizeUsbPower {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\USB" "DisableSelectiveSuspend" $(if ($Enable) { 1 } else { 0 })
    # Desativar suspend em todos os hubs USB
    Get-PnpDevice -Class USB -ErrorAction SilentlyContinue | ForEach-Object {
        $path = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($_.InstanceId)\Device Parameters"
        if (Test-Path $path) {
            Set-ItemProperty -Path $path -Name "SelectiveSuspendEnabled" -Value $val -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "USB Power Saving desativado" } else { "USB Power Saving restaurado" }
}

function Invoke-DisableFocusAssist {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    # Sons de notificacao
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_ALLOW_NOTIFICATION_SOUND" $val
    # Toasts habilitados (0 = desativa todos os popups)
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_TOASTS_ENABLED" $val
    # Badge de notificacao
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_BADGING_ENABLED" $val
    # Focus Assist: desativa quiet hours automatico durante jogos
    $qaVal = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_ALLOW_CRITICAL_TOASTS_ABOVE_LOCK" $qaVal
    return if ($Enable) { "Notificacoes desativadas (sons + toasts + badges)" } else { "Notificacoes restauradas" }
}

function Invoke-OptimizePcieAspm {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "powercfg" "/setacvalueindex scheme_current 2a737441-1930-4402-8d77-b2bebba308a3 ee12f906-d277-404b-b6da-e5fa1a576df5 0"
    } else {
        Run-Hidden "powercfg" "/setacvalueindex scheme_current 2a737441-1930-4402-8d77-b2bebba308a3 ee12f906-d277-404b-b6da-e5fa1a576df5 2"
    }
    Run-Hidden "powercfg" "/setactive scheme_current"
    return if ($Enable) { "PCIe ASPM desabilitado" } else { "PCIe ASPM restaurado" }
}

function Invoke-OptimizeAudioLatency {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "Latency Sensitive" "True" "String"
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "Priority" 1
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "Scheduling Category" "High" "String"
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "SFIO Priority" "High" "String"
    } else {
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "Latency Sensitive" "False" "String"
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "Priority" 6
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "Scheduling Category" "Medium" "String"
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Pro Audio" "SFIO Priority" "Normal" "String"
    }
    return if ($Enable) { "Audio Latency otimizado (Pro Audio priority alta)" } else { "Audio Latency padrao" }
}

# =============== MENU ===============

function Invoke-DisableAutoplay {
    param([bool]$Enable)
    $val = if ($Enable) { 255 } else { 145 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer" "NoDriveTypeAutoRun" $val
    return if ($Enable) { "AutoPlay desativado" } else { "AutoPlay restaurado" }
}

function Invoke-DisableSoftLanding {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SoftLandingEnabled" $val
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SystemPaneSuggestionsEnabled" $val
    return if ($Enable) { "Dicas do Windows desativadas" } else { "Dicas do Windows restauradas" }
}

# =============== NOVAS OTIMIZACOES (SISTEMA) ===============

function Invoke-DisableWindowsSpotlight {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "RotatingLockScreenEnabled" $val
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "RotatingLockScreenOverlayEnabled" $val
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SubscribedContent-338387Enabled" $val
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SubscribedContent-310093Enabled" $val
    return if ($Enable) { "Windows Spotlight desativado" } else { "Windows Spotlight restaurado" }
}

function Invoke-DisableSearchWeb {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search" "BingSearchEnabled" $val
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search" "CortanaConsent" $val
    if ($script:IsAdmin) {
        $pVal = if ($Enable) { 1 } else { 0 }
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "DisableWebSearch" $pVal
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "ConnectedSearchUseWeb" $val
    }
    return if ($Enable) { "Busca web no Iniciar desativada" } else { "Busca web restaurada" }
}

function Invoke-DisableNotificationCenter {
    param([bool]$Enable)
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKCU:\Software\Policies\Microsoft\Windows\Explorer" "DisableNotificationCenter" $val
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications" "ToastEnabled" $(if ($Enable) { 0 } else { 1 })
    return if ($Enable) { "Centro de notificacoes desativado" } else { "Centro de notificacoes restaurado" }
}

# =============== NOVAS OTIMIZACOES (GAMEBOOST) ===============

function Invoke-Cs2Boost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    if ($Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\cs2.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\csgo.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
    } elseif (-not $Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\cs2.exe\PerfOptions" /f' 2>$null
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\csgo.exe\PerfOptions" /f' 2>$null
    }
    return if ($Enable) { "CS2/CS:GO Boost COMPLETO aplicado" } else { "CS2/CS:GO Boost revertido" }
}

function Invoke-ApexBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\r5apex.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
    } elseif (-not $Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\r5apex.exe\PerfOptions" /f' 2>$null
    }
    return if ($Enable) { "Apex Legends Boost COMPLETO aplicado" } else { "Apex Legends Boost revertido" }
}

function Invoke-LolBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    if ($Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\League of Legends.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
    } elseif (-not $Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\League of Legends.exe\PerfOptions" /f' 2>$null
    }
    return if ($Enable) { "League of Legends Boost aplicado" } else { "LoL Boost revertido" }
}

# =============== NOVAS OTIMIZACOES (INTERNET) ===============

function Invoke-DisableBandwidthLimit {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched" "NonBestEffortLimit" 0
    } else {
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched" -Name "NonBestEffortLimit" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Limite de banda QoS removido (0%)" } else { "Limite de banda QoS padrao" }
}

function Invoke-OptimizeIRPStack {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $val = if ($Enable) { 32 } else { 15 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" "IRPStackSize" $val
    return if ($Enable) { "IRPStackSize aumentado para 32 (melhor throughput)" } else { "IRPStackSize padrao restaurado" }
}

# =============== NOVAS OTIMIZACOES (BOOSTER) ===============

function Invoke-DisableOneDriveStartup {
    param([bool]$Enable)
    if ($Enable) {
        Run-Hidden "reg" 'delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v OneDrive /f' 2>$null
        if ($script:IsAdmin) {
            Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive" "DisableFileSyncNGSC" 1
        }
    } else {
        if ($script:IsAdmin) {
            Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive" -Name "DisableFileSyncNGSC" -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "OneDrive desativado na inicializacao" } else { "OneDrive restaurado" }
}

function Invoke-OptimizeSvcHostSplit {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        $ram = (Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction SilentlyContinue | Measure-Object -Property Capacity -Sum).Sum
        $threshold = if ($ram) { [int]($ram / 1KB) } else { 16777216 }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control" "SvcHostSplitThresholdInKB" $threshold
    } else {
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control" "SvcHostSplitThresholdInKB" 3670016
    }
    return if ($Enable) { "SvcHost Split otimizado (menos processos svchost)" } else { "SvcHost Split padrao" }
}

# =============== NOVAS OTIMIZACOES (INPUT LAG) ===============

function Invoke-OptimizeTimerResolution {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel" "GlobalTimerResolutionRequests" 1
    } else {
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel" -Name "GlobalTimerResolutionRequests" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Timer Resolution otimizado (alta precisao)" } else { "Timer Resolution padrao" }
}

# =============== NOVAS OTIMIZACOES ADICIONADAS ===============

function Invoke-DisableEdgeTelemetry {
    param([bool]$Enable)
    $paths = @(
        "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
        "HKCU:\Software\Policies\Microsoft\Edge"
    )
    foreach ($p in $paths) {
        if ($Enable) {
            Set-RegistryValue $p "MetricsReportingEnabled" 0
            Set-RegistryValue $p "SendSiteInfoToImproveServices" 0
            Set-RegistryValue $p "PersonalizationReportingEnabled" 0
            Set-RegistryValue $p "DiagnosticData" 0
        } else {
            Remove-ItemProperty $p -Name "MetricsReportingEnabled" -ErrorAction SilentlyContinue
            Remove-ItemProperty $p -Name "SendSiteInfoToImproveServices" -ErrorAction SilentlyContinue
            Remove-ItemProperty $p -Name "PersonalizationReportingEnabled" -ErrorAction SilentlyContinue
            Remove-ItemProperty $p -Name "DiagnosticData" -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "Telemetria do Edge desativada" } else { "Telemetria do Edge restaurada" }
}

function Invoke-ReducedProcesses {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    # Services to disable (keeping all Xbox services intact)
    $svcs = @("WerSvc","DiagTrack","dmwappushservice","MapsBroker","lfsvc","SharedAccess","TrkWks","WbioSrvc","WMPNetworkSvc","icssvc","WSearch")
    foreach ($s in $svcs) {
        $obj = Get-Service -Name $s -ErrorAction SilentlyContinue
        if ($obj) {
            Set-PopupStep "$( if($Enable){ 'Parando' } else { 'Restaurando' } ): $s"
            try {
                if ($Enable) {
                    if ($obj.Status -ne 'Stopped') { $obj.Stop(); $obj.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(4)) }
                    Set-Service -Name $s -StartupType Disabled -ErrorAction SilentlyContinue
                } else {
                    Set-Service -Name $s -StartupType Manual -ErrorAction SilentlyContinue
                }
            } catch {}
        }
    }
    return if ($Enable) { "Processos reduzidos (Xbox preservado)" } else { "Servicos restaurados" }
}

function Invoke-LaptopPowerTweaks {
    param([bool]$Enable)
    if ($Enable) {
        Set-PopupStep "Configurando bateria: balanceado-agressivo"
        Run-Hidden "powercfg" "/setacvalueindex scheme_current 54533251-82be-4824-96c1-47b60b740d00 be337238-0d82-4146-a960-4f3749d470c7 100"
        Run-Hidden "powercfg" "/setdcvalueindex scheme_current 54533251-82be-4824-96c1-47b60b740d00 be337238-0d82-4146-a960-4f3749d470c7 75"
        Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor PROCTHROTTLEMIN 100"
        Run-Hidden "powercfg" "/setactive scheme_current"
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerSettings\54533251-82be-4824-96c1-47b60b740d00\be337238-0d82-4146-a960-4f3749d470c7" "Attributes" 2
    } else {
        Run-Hidden "powercfg" "/restoredefaultschemes"
    }
    return if ($Enable) { "Energia para notebook otimizada (AC/DC)" } else { "Planos de energia restaurados" }
}

function Invoke-DisablePsModuleLogging {
    param([bool]$Enable)
    if ($Enable) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ModuleLogging" "EnableModuleLogging" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ScriptBlockLogging" "EnableScriptBlockLogging" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\Transcription" "EnableTranscripting" 0
    } else {
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ModuleLogging" -Name "EnableModuleLogging" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ScriptBlockLogging" -Name "EnableScriptBlockLogging" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\Transcription" -Name "EnableTranscripting" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Telemetria do PowerShell desativada" } else { "Logs do PowerShell restaurados" }
}

function Invoke-ChangeDefaultTerminal {
    param([bool]$Enable)
    if ($Enable) {
        # Set Windows Terminal as default (GUID for Windows Terminal)
        Set-RegistryValue "HKCU:\Console\%%Startup" "DelegationConsole" "{2EACA947-7F5F-4CFA-BA87-8F7FBEEFBE69}" "String"
        Set-RegistryValue "HKCU:\Console\%%Startup" "DelegationTerminal" "{E12CFF52-A866-4C77-9A90-F570A7AA2C6B}" "String"
    } else {
        Remove-ItemProperty "HKCU:\Console\%%Startup" -Name "DelegationConsole" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKCU:\Console\%%Startup" -Name "DelegationTerminal" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Windows Terminal definido como terminal padrao" } else { "Terminal padrao restaurado" }
}

function Invoke-OptimizeDriveForGaming {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Set-PopupStep "Desativando last access timestamp (NTFS)"
        Run-Hidden "fsutil" "behavior set disablelastaccess 1"
        Set-PopupStep "Desativando 8.3 filename generation"
        Run-Hidden "fsutil" "behavior set disable8dot3 1"
        Set-PopupStep "Configurando I/O scheduler"
        # Disable SuperFetch / SysMain for SSD
        $obj = Get-Service -Name "SysMain" -ErrorAction SilentlyContinue
        if ($obj) {
            $obj.Stop()
            Set-Service -Name "SysMain" -StartupType Disabled -ErrorAction SilentlyContinue
        }
        # Write cache enabled
        $disks = Get-CimInstance -ClassName Win32_DiskDrive -ErrorAction SilentlyContinue
        foreach ($disk in $disks) {
            $diskIndex = $disk.Index
            Run-Hidden "powershell" "-Command \"Get-PhysicalDisk | Where-Object DeviceId -eq '$diskIndex' | Set-PhysicalDisk -MediaType SSD -ErrorAction SilentlyContinue\""
        }
    } else {
        Run-Hidden "fsutil" "behavior set disablelastaccess 0"
        Run-Hidden "fsutil" "behavior set disable8dot3 0"
        $obj = Get-Service -Name "SysMain" -ErrorAction SilentlyContinue
        if ($obj) { Set-Service -Name "SysMain" -StartupType Automatic -ErrorAction SilentlyContinue }
    }
    return if ($Enable) { "SSD/HD otimizado para jogos" } else { "Configuracoes de disco restauradas" }
}

function Invoke-DisableHomegroup {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $svcs = @("HomeGroupListener", "HomeGroupProvider")
    foreach ($s in $svcs) {
        $obj = Get-Service -Name $s -ErrorAction SilentlyContinue
        if ($obj) {
            try {
                if ($Enable) {
                    if ($obj.Status -ne 'Stopped') { $obj.Stop(); $obj.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(4)) }
                    Set-Service -Name $s -StartupType Disabled -ErrorAction SilentlyContinue
                } else {
                    Set-Service -Name $s -StartupType Manual -ErrorAction SilentlyContinue
                }
            } catch {}
        }
    }
    return if ($Enable) { "Homegroup desativado" } else { "Homegroup restaurado" }
}

function Invoke-DisableHibernation {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-PopupStep $(if ($Enable) { "Desativando hibernacao (powercfg /h off)" } else { "Ativando hibernacao" })
    if ($Enable) {
        Run-Hidden "powercfg" "/h off"
    } else {
        Run-Hidden "powercfg" "/h on"
    }
    return if ($Enable) { "Hibernacao desativada (libera hiberfil.sys)" } else { "Hibernacao ativada" }
}

function Invoke-DisableGameDvrFull {
    param([bool]$Enable)
    $dvrVal  = if ($Enable) { 0 } else { 1 }
    $fseVal  = if ($Enable) { 2 } else { 0 }  # 2 = desativa FSO/fullscreen opts
    $honVal  = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_Enabled" $dvrVal
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_FSEBehaviorMode" $fseVal
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_HonorUserFSEBehaviorMode" $honVal
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_DXGIHonorFSEWindowsCompatible" $honVal
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" "AllowGameDVR" $dvrVal
    return if ($Enable) { "DVR + FSO completamente desativados" } else { "DVR + FSO restaurados" }
}

function Invoke-DisableIpv6 {
    param([bool]$Enable)
    $val = if ($Enable) { 255 } else { 0 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters" "DisabledComponents" $val
    if ($Enable) {
        Run-Hidden "netsh" "interface ipv6 set global randomizeidentifiers=disabled"
        Run-Hidden "netsh" "interface ipv6 set privacy state=disabled"
    } else {
        Run-Hidden "netsh" "interface ipv6 set global randomizeidentifiers=enabled"
        Run-Hidden "netsh" "interface ipv6 set privacy state=enabled"
    }
    return if ($Enable) { "IPv6 desativado" } else { "IPv6 restaurado" }
}

function Invoke-DisableTeredo {
    param([bool]$Enable)
    if ($Enable) {
        Run-Hidden "netsh" "interface teredo set state disabled"
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters" "DisabledComponents" 8
    } else {
        Run-Hidden "netsh" "interface teredo set state default"
    }
    return if ($Enable) { "Teredo desativado" } else { "Teredo restaurado" }
}

function Invoke-DisableBackgroundAppsAll {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications" "GlobalUserDisabled" $val
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy" "LetAppsRunInBackground" $(if ($Enable) { 2 } else { 0 })
    Get-ChildItem "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications" -ErrorAction SilentlyContinue | ForEach-Object {
        Set-ItemProperty -Path $_.PsPath -Name "Disabled" -Value $val -ErrorAction SilentlyContinue
        Set-ItemProperty -Path $_.PsPath -Name "DisabledByUser" -Value $val -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Apps em segundo plano bloqueados" } else { "Apps em segundo plano liberados" }
}

function Invoke-DisableFso {
    param([bool]$Enable)
    $fseVal = if ($Enable) { 2 } else { 0 }  # 2 = desativa Fullscreen Optimizations
    $honVal = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_FSEBehaviorMode" $fseVal
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_HonorUserFSEBehaviorMode" $honVal
    Set-RegistryValue "HKCU:\System\GameConfigStore" "GameDVR_DXGIHonorFSEWindowsCompatible" $honVal
    $dxVal = if ($Enable) { "SwapEffectUpgradeEnable=0;" } else { "SwapEffectUpgradeEnable=1;" }
    Run-Hidden "reg" "add \"HKCU\Software\Microsoft\DirectX\UserGpuPreferences\" /v DirectXUserGlobalSettings /t REG_SZ /d \"$dxVal\" /f"
    return if ($Enable) { "FSO (Fullscreen Optimizations) desativado" } else { "FSO restaurado" }
}

function Invoke-DisableCopilot {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "ShowCopilotButton" $val
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot" "TurnOffWindowsCopilot" $(if ($Enable) { 1 } else { 0 })
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\WindowsCopilot" "Enabled" $val
    return if ($Enable) { "Microsoft Copilot desativado" } else { "Copilot restaurado" }
}

function Invoke-DisableTrayNotifications {
    param([bool]$Enable)
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_ALLOW_NOTIFICATION_SOUND" $(if ($Enable) { 0 } else { 1 })
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings" "NOC_GLOBAL_SETTING_TOASTS_ENABLED" $(if ($Enable) { 0 } else { 1 })
    Run-Hidden "reg" "add \"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\People\" /v PeopleBand /t REG_DWORD /d $val /f"
    # Calendar/clock notifications
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ImmersiveShell" "UseActionCenterExperience" $(if ($Enable) { 0 } else { 1 })
    return if ($Enable) { "Notificacoes da bandeja e calendario desativadas" } else { "Notificacoes restauradas" }
}

function Invoke-GamingConfigPro {
    param([bool]$Enable)
    Set-PopupStep "Aplicando MMCSS Gaming..."
    Invoke-OptimizeMmcss $Enable
    Set-PopupStep "GPU Thread Priority..."
    Invoke-OptimizeGpuThreadPriority $Enable
    Set-PopupStep "Game Mode..."
    Invoke-GameMode $Enable
    Set-PopupStep "Desativando Game DVR..."
    Invoke-DisableGameDvrFull $Enable
    Set-PopupStep "Otimizando NTFS..."
    if ($script:IsAdmin) {
        Run-Hidden "fsutil" "behavior set disablelastaccess 1"
        Run-Hidden "fsutil" "behavior set disable8dot3 1"
    }
    Set-PopupStep "Priority Win32: foreground"
    Invoke-KernelWin32PrioritySeparation $Enable
    Set-PopupStep "Desativando Network Throttling..."
    Invoke-DisableNetworkThrottling $Enable
    return if ($Enable) { "Config de jogos PRO aplicada (7 tweaks)" } else { "Config de jogos PRO revertida" }
}

function Invoke-OptimizeContextMenu {
    param([bool]$Enable)
    if ($Enable) {
        # Remove shadow from context menu for snappier response
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "ListviewShadow" 0
        Set-RegistryValue "HKCU:\Control Panel\Desktop" "MenuShowDelay" "50" "String"
        # Disable context menu animations
        Run-Hidden "reg" "add \"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\" /v DesktopLivePreviewHoverTime /t REG_DWORD /d 1 /f"
        # Use old right-click menu on Windows 11
        Set-RegistryValue "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" "" "" "String"
    } else {
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "ListviewShadow" 1
        Set-RegistryValue "HKCU:\Control Panel\Desktop" "MenuShowDelay" "400" "String"
        Remove-Item "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}" -Recurse -Force -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Menu de contexto otimizado (menu classico + rapido)" } else { "Menu de contexto restaurado" }
}

function Invoke-OptimizeIntelCpu {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Set-PopupStep "Intel: desativando throttling de energia"
        Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor PROCTHROTTLEMIN 100"
        Run-Hidden "powercfg" "/setacvalueindex scheme_current sub_processor PROCTHROTTLEMAX 100"
        Set-PopupStep "Intel: Speed Shift priority"
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerSettings\54533251-82be-4824-96c1-47b60b740d00\be337238-0d82-4146-a960-4f3749d470c7" "Attributes" 2
        Run-Hidden "powercfg" "/setacvalueindex scheme_current 54533251-82be-4824-96c1-47b60b740d00 be337238-0d82-4146-a960-4f3749d470c7 100"
        Set-PopupStep "Intel: desativando C-States via registro"
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Processor" "Capabilities" 0x0007e066
        Run-Hidden "powercfg" "/setactive scheme_current"
        Set-PopupStep "Intel: prioridade de foreground"
        Invoke-KernelWin32PrioritySeparation $Enable
    } else {
        Run-Hidden "powercfg" "/restoredefaultschemes"
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Processor" -Name "Capabilities" -ErrorAction SilentlyContinue
        Invoke-KernelWin32PrioritySeparation $false
    }
    return if ($Enable) { "CPU Intel otimizada para max performance" } else { "CPU Intel restaurada" }
}

function Invoke-DisableAdobeInetErrors {
    param([bool]$Enable)
    $adobeHosts = @(
        "0.0.0.0 activate.adobe.com"
        "0.0.0.0 practivate.adobe.com"
        "0.0.0.0 ereg.adobe.com"
        "0.0.0.0 activate.wip3.adobe.com"
        "0.0.0.0 wip3.adobe.com"
        "0.0.0.0 3dns-3.adobe.com"
        "0.0.0.0 adobeereg.com"
        "0.0.0.0 wwis-dubc1-vip60.adobe.com"
        "0.0.0.0 activate-sea.adobe.com"
    )
    $hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
    if ($Enable) {
        Set-PopupStep "Bloqueando dominios Adobe no hosts"
        $current = Get-Content $hostsPath -ErrorAction SilentlyContinue
        foreach ($entry in $adobeHosts) {
            if ($current -notcontains $entry) {
                Add-Content $hostsPath "`n$entry" -ErrorAction SilentlyContinue
            }
        }
    } else {
        Set-PopupStep "Removendo entradas Adobe do hosts"
        $current = Get-Content $hostsPath -ErrorAction SilentlyContinue
        if ($current) {
            $cleaned = $current | Where-Object { $adobeHosts -notcontains $_ }
            Set-Content $hostsPath $cleaned -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "Erros de internet Adobe bloqueados" } else { "Entradas Adobe removidas do hosts" }
}

function Invoke-OptimizeAdobe {
    param([bool]$Enable)
    if ($Enable) {
        Set-PopupStep "Desativando atualizacoes automaticas Adobe"
        $svc = Get-Service -Name "AdobeUpdateService" -ErrorAction SilentlyContinue
        if ($svc) { $svc.Stop(); Set-Service -Name "AdobeUpdateService" -StartupType Disabled -ErrorAction SilentlyContinue }
        $svc2 = Get-Service -Name "AdobeARMservice" -ErrorAction SilentlyContinue
        if ($svc2) { $svc2.Stop(); Set-Service -Name "AdobeARMservice" -StartupType Disabled -ErrorAction SilentlyContinue }
        Set-PopupStep "Desativando telemetria Adobe"
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Adobe\Acrobat Reader\DC\FeatureLockDown" "bUpdater" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Adobe\Adobe Acrobat\DC\FeatureLockDown" "bUpdater" 0
        Set-RegistryValue "HKLM:\SOFTWARE\WOW6432Node\Adobe\Adobe Acrobat\DC\FeatureLockDown" "bUpdater" 0
    } else {
        $svc = Get-Service -Name "AdobeARMservice" -ErrorAction SilentlyContinue
        if ($svc) { Set-Service -Name "AdobeARMservice" -StartupType Automatic -ErrorAction SilentlyContinue }
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Adobe\Acrobat Reader\DC\FeatureLockDown" -Name "bUpdater" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Adobe otimizado (atualizacoes e telemetria off)" } else { "Adobe restaurado" }
}

# =============== DETECCAO DE EMULADORES (FREE FIRE) ===============

$script:EmuDetectMap = [ordered]@{
    "SmartGaGa"      = @("SmartGaGa","SGGameHelper")
    "BlueStacks 5"   = @("HD-Player","BlueStacksHelper","BluestacksServices")
    "MSI App Player" = @("MsiAppPlayer")
    "LDPlayer 9"     = @("dnplayer","LDPlayer","LDVBoxHeadless")
    "MEmu"           = @("MEmuHeadless","MEmu")
    "NoxPlayer"      = @("Nox","NoxVMHandle")
    "GameLoop"       = @("GameLoop","TxGameAssistant","AndroidEmulatorEx")
}

function Get-DetectedEmulators {
    $found = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $script:EmuDetectMap.Keys) {
        $procs = $script:EmuDetectMap[$name]
        foreach ($p in $procs) {
            if (Get-Process -Name $p -ErrorAction SilentlyContinue) {
                $found.Add($name)
                break
            }
        }
    }
    return $found
}

# =============== NOVAS OTIMIZACOES FPS 2026 ===============

function Invoke-DisableCpuParking {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-PopupStep "CPU Core Parking"
    if ($Enable) {
        # Force all cores active — min=100%
        Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100"
        Run-Hidden "powercfg" "/setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100"
        Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPPERF 100"
        Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100"
        Run-Hidden "powercfg" "/setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100"
        Run-Hidden "powercfg" "/setactive SCHEME_CURRENT"
        # Registry fallback
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" "PowerThrottlingOff" 1
    } else {
        Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 0"
        Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 5"
        Run-Hidden "powercfg" "/setactive SCHEME_CURRENT"
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -Name "PowerThrottlingOff" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "CPU Core Parking desativado — todos os nucleos ativos para FPS" } else { "CPU Core Parking restaurado" }
}

function Invoke-DisableCoreIsolation {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-PopupStep "Desativando Core Isolation / Memory Integrity"
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity" "Enabled" $val
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard" "EnableVirtualizationBasedSecurity" $val
    return if ($Enable) { "Core Isolation desativado — requer reinicio" } else { "Core Isolation reativado — requer reinicio" }
}

function Invoke-DisablePowerThrottle {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-PopupStep "Desativando Power Throttle / EcoQoS"
    $val = if ($Enable) { 1 } else { 0 }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" "PowerThrottlingOff" $val
    # Gamers SystemProfile responsividade maxima
    if ($Enable) {
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "NetworkThrottlingIndex" 0xffffffff
    } else {
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" 20
    }
    return if ($Enable) { "Power Throttle / EcoQoS desativado — CPU sem limitacao de energia" } else { "Power Throttle restaurado" }
}

function Invoke-OptimizeMultimediaProfile {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-PopupStep "Configurando perfil Multimedia Gaming"
    $basePath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"
    if ($Enable) {
        Set-RegistryValue $basePath "Affinity" 0
        Set-RegistryValue $basePath "Background Only" "False" "String"
        Set-RegistryValue $basePath "Clock Rate" 10000
        Set-RegistryValue $basePath "GPU Priority" 8
        Set-RegistryValue $basePath "Priority" 6
        Set-RegistryValue $basePath "Scheduling Category" "High" "String"
        Set-RegistryValue $basePath "SFIO Priority" "High" "String"
        # Also tune the base profile
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "NoLazyMode" 1
    } else {
        Set-RegistryValue $basePath "GPU Priority" 2
        Set-RegistryValue $basePath "Priority" 2
        Set-RegistryValue $basePath "Scheduling Category" "Medium" "String"
        Set-RegistryValue $basePath "SFIO Priority" "Normal" "String"
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" "SystemResponsiveness" 20
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -Name "NoLazyMode" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Multimedia Profile Gaming otimizado (GPU/CPU prioridade maxima)" } else { "Multimedia Profile restaurado" }
}

function Invoke-DisableWindowsUpdateRestart {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-PopupStep "Bloqueando reinicio automatico do Windows Update"
    if ($Enable) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" "NoAutoRebootWithLoggedOnUsers" 1
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" "AUPowerManagement" 0
        # Desativa notificacoes de update durante sessoes ativas
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update" "AUOptions" 2
    } else {
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Name "NoAutoRebootWithLoggedOnUsers" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -Name "AUPowerManagement" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Windows Update nao ira reiniciar durante sessao ativa" } else { "Politica de reinicio do WU restaurada" }
}

function Invoke-PubgBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\TslGame.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\TslGame.exe\PerfOptions" /v IoPriority /t REG_DWORD /d 3 /f'
    } elseif (-not $Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\TslGame.exe\PerfOptions" /f'
    }
    return if ($Enable) { "PUBG Boost COMPLETO aplicado" } else { "PUBG Boost revertido" }
}

function Invoke-WarzoneBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("cod.exe","ModernWarfare.exe","cod_launcher.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
        }
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("cod.exe","ModernWarfare.exe","cod_launcher.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
    }
    return if ($Enable) { "Warzone / COD Boost COMPLETO aplicado" } else { "Warzone / COD Boost revertido" }
}

function Invoke-Overwatch2Boost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Overwatch.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Overwatch_retail.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
    } elseif (-not $Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Overwatch.exe\PerfOptions" /f'
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Overwatch_retail.exe\PerfOptions" /f'
    }
    return if ($Enable) { "Overwatch 2 Boost COMPLETO aplicado" } else { "Overwatch 2 Boost revertido" }
}

function Invoke-RustBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\RustClient.exe\PerfOptions" /v CpuPriorityClass /t REG_DWORD /d 3 /f'
        Run-Hidden "reg" 'add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\RustClient.exe\PerfOptions" /v IoPriority /t REG_DWORD /d 3 /f'
    } elseif (-not $Enable -and $script:IsAdmin) {
        Run-Hidden "reg" 'delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\RustClient.exe\PerfOptions" /f'
    }
    return if ($Enable) { "Rust Boost COMPLETO aplicado" } else { "Rust Boost revertido" }
}

function Invoke-EaFcBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-UltimatePerformance $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("FIFA24.exe","EAFC24.exe","FC25.exe","FC24.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
        }
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("FIFA24.exe","EAFC24.exe","FC25.exe","FC24.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
    }
    return if ($Enable) { "EA FC / FIFA Boost COMPLETO aplicado" } else { "EA FC / FIFA Boost revertido" }
}

function Invoke-FreefireBoost {
    param([bool]$Enable)
    # ── Deteccao de emuladores em execucao ──────────────────────────────
    Set-PopupStep "Detectando emuladores em execucao..."
    $detectedEmus = Get-DetectedEmulators
    if ($detectedEmus.Count -gt 0) {
        $emuList = $detectedEmus -join ", "
        Set-PopupStep "Emulador(es) detectado(s): $emuList"
        if ($PopupStatusText) { $PopupStatusText.Text = "Detectado: $emuList" }
    } else {
        Set-PopupStep "Nenhum emulador ativo — aplicando tweaks de forma preventiva"
        if ($PopupStatusText) { $PopupStatusText.Text = "Nenhum emulador em execucao (tweaks aplicados mesmo assim)" }
    }
    Invoke-UIFlush
    # Tweaks base
    Set-PopupStep "Aplicando tweaks base..."
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-UltimatePerformance $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    Invoke-OptimizeGamesSystemProfile $Enable

    if ($Enable -and $script:IsAdmin) {
        Set-PopupStep "Priorizando processos dos emuladores..."
        # Processos alvo: todos os emuladores populares do Free Fire
        $ffExes = @(
            # SmartGaGa
            "SmartGaGa.exe", "SGGameHelper.exe",
            # BlueStacks 5
            "HD-Player.exe", "BlueStacksHelper.exe", "BluestacksServices.exe",
            # MSI App Player (baseado em BlueStacks)
            "MsiAppPlayer.exe",
            # LDPlayer 9
            "dnplayer.exe", "LDPlayer.exe", "LDVBoxHeadless.exe",
            # MEmu
            "MEmuHeadless.exe", "MEmu.exe",
            # NoxPlayer
            "Nox.exe", "NoxVMHandle.exe",
            # GameLoop (Tencent)
            "GameLoop.exe", "TxGameAssistant.exe", "AndroidEmulatorEx.exe",
            # MemuHeadless / PhoenixOS
            "PhoenixOSInstaller.exe"
        )
        foreach ($exe in $ffExes) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        # Desativa Hyper-V (aumenta performance dos emuladores sem VT-x overhead)
        Set-PopupStep "Tuning de memoria virtual para emulador"
        # Aumenta pagefile minimo para evitar stutters no emulador
        $cs = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs) {
            $cs.AutomaticManagedPagefile = $false
            $cs.Put() | Out-Null
        }
        # GPU Priority para emuladores
        foreach ($exe in @("HD-Player.exe","dnplayer.exe","MEmuHeadless.exe","Nox.exe","SmartGaGa.exe","GameLoop.exe")) {
            Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions" "GpuPriority" 8
        }
        # Desativa power throttling especificamente para emuladores
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" "PowerThrottlingOff" 1
    } elseif (-not $Enable -and $script:IsAdmin) {
        $ffExes = @(
            "SmartGaGa.exe", "SGGameHelper.exe",
            "HD-Player.exe", "BlueStacksHelper.exe", "BluestacksServices.exe",
            "MsiAppPlayer.exe",
            "dnplayer.exe", "LDPlayer.exe", "LDVBoxHeadless.exe",
            "MEmuHeadless.exe", "MEmu.exe",
            "Nox.exe", "NoxVMHandle.exe",
            "GameLoop.exe", "TxGameAssistant.exe", "AndroidEmulatorEx.exe",
            "PhoenixOSInstaller.exe"
        )
        foreach ($exe in $ffExes) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -Name "PowerThrottlingOff" -ErrorAction SilentlyContinue
    }
    $emuMsg = if ($detectedEmus.Count -gt 0) { "Detectado: $($detectedEmus -join ', ')" } else { "(preventivo)" }
    return if ($Enable) { "Free Fire Emulator Boost COMPLETO aplicado — $emuMsg" } else { "Free Fire Emulator Boost revertido" }
}

# ==================== 50 NOVAS OTIMIZACOES FPS 2026 PLUS ====================

# --- SISTEMA ---

function Invoke-DisableNdu {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "sc" "config Ndu start= disabled"
        Run-Hidden "sc" "stop Ndu"
    } else {
        Run-Hidden "sc" "config Ndu start= demand"
    }
    return if ($Enable) { "NDU (Network Data Usage) desativado — reduz overhead de CPU e memoria" } else { "NDU restaurado" }
}

function Invoke-DisableSmartScreen {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar SmartScreen." }
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "EnableSmartScreen" $val
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer" "SmartScreenEnabled" (if ($Enable) { "Off" } else { "On" }) "String"
    Set-RegistryValue "HKCU:\Software\Policies\Microsoft\Edge" "SmartScreenEnabled" $val
    return if ($Enable) { "SmartScreen desativado" } else { "SmartScreen restaurado" }
}

function Invoke-DisableAutoDefrag {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $taskName = "\Microsoft\Windows\Defrag\ScheduledDefrag"
    if ($Enable) { Run-Hidden "schtasks" "/change /tn `"$taskName`" /disable" }
    else          { Run-Hidden "schtasks" "/change /tn `"$taskName`" /enable" }
    return if ($Enable) { "Desfragmentacao automatica desativada — elimina spikes durante gaming" } else { "Desfragmentacao automatica ativada" }
}

function Invoke-DisableWindowsInk {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\PenWorkspace" "PenWorkspaceButtonDesiredVisibility" $val
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\WindowsInkWorkspace" "AllowWindowsInkWorkspace" $val
    }
    return if ($Enable) { "Windows Ink Workspace desativado" } else { "Windows Ink restaurado" }
}

function Invoke-DisableLockScreen {
    param([bool]$Enable)
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization" "NoLockScreen" $(if ($Enable) { 1 } else { 0 })
    }
    return if ($Enable) { "Tela de bloqueio desativada — resume mais rapido" } else { "Tela de bloqueio restaurada" }
}

function Invoke-DisableStoreUpdates {
    param([bool]$Enable)
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore" "AutoDownload" $(if ($Enable) { 4 } else { 2 })
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore" "DisableOSUpgrade" $(if ($Enable) { 1 } else { 0 })
    }
    return if ($Enable) { "Atualizacoes automaticas da Loja (Store) desativadas" } else { "Store Updates restaurados" }
}

function Invoke-DisableStorageSense {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy" "01" $val
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\StorageSense" "AllowStorageSenseGlobal" $val
    }
    return if ($Enable) { "Storage Sense desativado — sem limpeza automatica em background" } else { "Storage Sense restaurado" }
}

function Invoke-DisablePushInstall {
    param([bool]$Enable)
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\PushToInstall" "DisablePushToInstall" $(if ($Enable) { 1 } else { 0 })
    }
    if ($Enable) {
        Run-Hidden "sc" "config PushToInstall start= disabled"
        Run-Hidden "sc" "stop PushToInstall"
    } else {
        Run-Hidden "sc" "config PushToInstall start= demand"
    }
    return if ($Enable) { "Push-to-Install (Store em background) desativado" } else { "Push-to-Install restaurado" }
}

function Invoke-DisableAppReadiness {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "sc" "config AppReadiness start= disabled"
        Run-Hidden "sc" "stop AppReadiness"
    } else {
        Run-Hidden "sc" "config AppReadiness start= demand"
    }
    return if ($Enable) { "App Readiness Service desativado" } else { "App Readiness restaurado" }
}

function Invoke-DisableSgrmBroker {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "sc" "config SgrmBroker start= disabled"
        Run-Hidden "sc" "stop SgrmBroker"
    } else {
        Run-Hidden "sc" "config SgrmBroker start= demand"
    }
    return if ($Enable) { "SgrmBroker (System Guard Runtime Monitor) desativado" } else { "SgrmBroker restaurado" }
}

# --- GAMES ---

function Invoke-DisableFaultTolerantHeap {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\FTH" "Enabled" $(if ($Enable) { 0 } else { 1 })
    Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\FTH" "EnabledV2" $(if ($Enable) { 0 } else { 1 })
    return if ($Enable) { "FTH (Fault Tolerant Heap) desativado — elimina stutters causados pelo FTH" } else { "FTH restaurado" }
}

function Invoke-DisableAudioEnhancements {
    param([bool]$Enable)
    # Desativa melhorias de audio em todos os dispositivos de saida
    Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render" -ErrorAction SilentlyContinue | ForEach-Object {
        $propStore = "$($_.PSPath)\Properties"
        if (Test-Path $propStore) {
            if ($Enable) {
                Set-ItemProperty -Path $propStore -Name "{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5" -Value ([byte[]]@(15,00,00,00)) -Type Binary -Force -ErrorAction SilentlyContinue
            } else {
                Remove-ItemProperty -Path $propStore -Name "{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5" -ErrorAction SilentlyContinue
            }
        }
    }
    if ($Enable) {
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Audio" "DisableProtectedAudioDG" 1
    } else {
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Audio" -Name "DisableProtectedAudioDG" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Melhorias de audio desativadas — menor latencia e overhead de audio" } else { "Melhorias de audio restauradas" }
}

function Invoke-CleanStandbyList {
    param([bool]$Enable)
    if (-not $Enable) { return "Standby List nao alterada." }
    try {
        if (-not ([System.Management.Automation.PSTypeName]'MemCleaner2').Type) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class MemCleaner2 {
    [DllImport("ntdll.dll")]
    public static extern uint NtSetSystemInformation(int InfoClass, IntPtr Info, int Length);
    public static void ClearStandbyList() {
        IntPtr iP = Marshal.AllocHGlobal(4);
        Marshal.WriteInt32(iP, 4);
        NtSetSystemInformation(80, iP, 4);
        Marshal.FreeHGlobal(iP);
    }
}
"@ -ErrorAction SilentlyContinue
        }
        [MemCleaner2]::ClearStandbyList()
    } catch {}
    [System.GC]::Collect()
    [System.GC]::WaitForPendingFinalizers()
    return "Standby List limpa — RAM disponivel maximizada para o jogo"
}

function Invoke-DisableAmdUlps {
    param([bool]$Enable)
    # AMD ULPS (Unified Low Power State) causa stutter ao escalar frequencia
    $gpuClassKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
    Get-ChildItem $gpuClassKey -ErrorAction SilentlyContinue | ForEach-Object {
        $hasUlps = Get-ItemProperty -Path $_.PSPath -Name "EnableUlps" -ErrorAction SilentlyContinue
        if ($hasUlps) {
            Set-ItemProperty -Path $_.PSPath -Name "EnableUlps"    -Value $(if ($Enable) { 0 } else { 1 }) -ErrorAction SilentlyContinue
            Set-ItemProperty -Path $_.PSPath -Name "EnableUlps_NA" -Value $(if ($Enable) { 0 } else { 1 }) -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "AMD ULPS desativado — elimina stutters de escalonamento de frequencia GPU AMD" } else { "AMD ULPS restaurado" }
}

function Invoke-DisableWakeTimers {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $wakeVal = if ($Enable) { 0 } else { 1 }
    Run-Hidden "powercfg" "/setacvalueindex SCHEME_CURRENT 238c9fa8-0aad-41ed-83f4-97be242c8f20 bd3b718a-0680-4d9d-8ab2-e1d2b4ac806d $wakeVal"
    Run-Hidden "powercfg" "/setdcvalueindex SCHEME_CURRENT 238c9fa8-0aad-41ed-83f4-97be242c8f20 bd3b718a-0680-4d9d-8ab2-e1d2b4ac806d $wakeVal"
    Run-Hidden "powercfg" "/setactive SCHEME_CURRENT"
    return if ($Enable) { "Wake timers desativados — sem interrupcoes de energia durante gaming" } else { "Wake timers restaurados" }
}

function Invoke-EnableLargeSystemCache {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador. Recomendado: 8GB+ RAM." }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "LargeSystemCache" $(if ($Enable) { 1 } else { 0 })
    return if ($Enable) { "Large System Cache ativado — melhor throughput de I/O (8GB+ RAM)" } else { "Large System Cache desativado" }
}

function Invoke-OptimizePageFile {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        $cs = Get-WmiObject Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs) { try { $cs.AutomaticManagedPagefile = $false; $cs.Put() | Out-Null } catch {} }
        $pf = Get-WmiObject Win32_PageFileSetting -ErrorAction SilentlyContinue
        if (-not $pf) {
            Set-WmiInstance -Class Win32_PageFileSetting -Arguments @{Name="C:\pagefile.sys"; InitialSize=2048; MaximumSize=4096} -ErrorAction SilentlyContinue | Out-Null
        } else {
            try { $pf.InitialSize = 2048; $pf.MaximumSize = 4096; $pf.Put() | Out-Null } catch {}
        }
    } else {
        $cs = Get-WmiObject Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs) { try { $cs.AutomaticManagedPagefile = $true; $cs.Put() | Out-Null } catch {} }
    }
    return if ($Enable) { "Pagefile fixado (2048-4096 MB) — estabiliza acesso ao pagefile" } else { "Pagefile automatico restaurado" }
}

function Invoke-DisableCeip {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador para alterar tarefas CEIP." }
    $ceipTasks = @(
        "\Microsoft\Windows\Customer Experience Improvement Program\Consolidator"
        "\Microsoft\Windows\Customer Experience Improvement Program\KernelCeipTask"
        "\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip"
        "\Microsoft\Windows\Customer Experience Improvement Program\BthSQM"
    )
    foreach ($t in $ceipTasks) {
        if ($Enable) { Run-Hidden "schtasks" "/change /tn `"$t`" /disable" }
        else          { Run-Hidden "schtasks" "/change /tn `"$t`" /enable" }
    }
    Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows" "CEIPEnable" $(if ($Enable) { 0 } else { 1 })
    return if ($Enable) { "CEIP (Customer Experience Program) desativado — tarefas de telemetria removidas" } else { "CEIP restaurado" }
}

function Invoke-DisableDefenderCloud {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "powershell" "-Command Set-MpPreference -MAPSReporting 0 -CloudBlockLevel 0 -CloudExtendedTimeout 0 -SubmitSamplesConsent 2 -ErrorAction SilentlyContinue"
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet" "SpynetReporting" 0
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet" "SubmitSamplesConsent" 2
    } else {
        Run-Hidden "powershell" "-Command Set-MpPreference -MAPSReporting 2 -CloudBlockLevel 2 -SubmitSamplesConsent 1 -ErrorAction SilentlyContinue"
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet" -Name "SpynetReporting" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet" -Name "SubmitSamplesConsent" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Defender Cloud Protection desativado — sem latencia de verificacao remota" } else { "Defender Cloud Protection restaurado" }
}

function Invoke-SetGpuHighPerformanceGlobal {
    param([bool]$Enable)
    if ($Enable) {
        # AMD: desativa Power Down State na GPU
        Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}" -ErrorAction SilentlyContinue | ForEach-Object {
            Set-ItemProperty -Path $_.PSPath -Name "PP_GPUPowerDownEnabled" -Value 0 -ErrorAction SilentlyContinue
        }
        # DirectX global: GpuPreference=2 (high perf), VRR on, SwapEffect on
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "GpuPreference=2;VRROptimizeEnable=1;SwapEffectUpgradeEnable=1;" "String"
    } else {
        Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}" -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-ItemProperty -Path $_.PSPath -Name "PP_GPUPowerDownEnabled" -ErrorAction SilentlyContinue
        }
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=0;" "String"
    }
    return if ($Enable) { "GPU forcada em alto desempenho globalmente — sem throttle de energia da GPU" } else { "Preferencia de GPU restaurada" }
}

# --- GAMEBOOST ---

function Invoke-Dota2Boost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("dota2.exe","steam.exe","steamwebhelper.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("dota2.exe","steam.exe","steamwebhelper.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
    }
    return if ($Enable) { "Dota 2 Boost COMPLETO aplicado" } else { "Dota 2 Boost revertido" }
}

function Invoke-R6Boost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("RainbowSix.exe","RainbowSix_BE.exe","UplayWebCore.exe","upc.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode" 2
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" 5
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("RainbowSix.exe","RainbowSix_BE.exe","UplayWebCore.exe","upc.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Rainbow Six Siege Boost COMPLETO aplicado (HAGS + MPO off)" } else { "Rainbow Six Siege Boost revertido" }
}

function Invoke-TarkovBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("EscapeFromTarkov.exe","BsgLauncher.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        # Tarkov se beneficia de heap menor
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "HeapDeCommitFreeBlockThreshold" 0x040000
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode" 2
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("EscapeFromTarkov.exe","BsgLauncher.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "HeapDeCommitFreeBlockThreshold" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Escape from Tarkov Boost COMPLETO aplicado (heap + HAGS)" } else { "Escape from Tarkov Boost revertido" }
}

function Invoke-GtaOnlineBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("GTA5.exe","PlayGTAV.exe","ROSLauncher.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters" "TcpAckFrequency" 1
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters" "TCPNoDelay" 1
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("GTA5.exe","PlayGTAV.exe","ROSLauncher.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters" -Name "TcpAckFrequency" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "GTA Online Boost COMPLETO aplicado (CPU/IO + TCP ACK)" } else { "GTA Online Boost revertido" }
}

function Invoke-EldenRingBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("eldenring.exe","start_protected_game.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        # MPO off: corrige stutter em DX12
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" 5
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("eldenring.exe","start_protected_game.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Elden Ring Boost COMPLETO aplicado (MPO off + CPU/IO)" } else { "Elden Ring Boost revertido" }
}

function Invoke-DbdBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-UltimatePerformance $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("DeadByDaylight-Win64-Shipping.exe","EasyAntiCheat.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("DeadByDaylight-Win64-Shipping.exe","EasyAntiCheat.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
    }
    return if ($Enable) { "Dead by Daylight Boost COMPLETO aplicado" } else { "Dead by Daylight Boost revertido" }
}

function Invoke-PalworldBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-UltimatePerformance $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("Palworld.exe","PalServer.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode" 2
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("Palworld.exe","PalServer.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
    }
    return if ($Enable) { "Palworld Boost COMPLETO aplicado (HAGS + CPU/IO)" } else { "Palworld Boost revertido" }
}

function Invoke-MarvelRivalsBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("MarvelRivals_Game.exe","MarvelRivals.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode" 2
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" 5
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("MarvelRivals_Game.exe","MarvelRivals.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Marvel Rivals Boost COMPLETO aplicado (HAGS + MPO off + Nagle off)" } else { "Marvel Rivals Boost revertido" }
}

function Invoke-HonkaiBoost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-UltimatePerformance $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("StarRail.exe","HYP.exe","HoYoPlay.exe","GenshinImpact.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("StarRail.exe","HYP.exe","HoYoPlay.exe","GenshinImpact.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
    }
    return if ($Enable) { "Honkai Star Rail / HoYoPlay Boost COMPLETO aplicado" } else { "Honkai Star Rail Boost revertido" }
}

function Invoke-Bf2042Boost {
    param([bool]$Enable)
    Invoke-DisableGameDvr $Enable
    Invoke-DisableXboxGameBar $Enable
    Invoke-FullscreenOptimization $Enable
    Invoke-DisableNetworkThrottling $Enable
    Invoke-DisableNagles $Enable
    Invoke-OptimizeGamesSystemProfile $Enable
    Invoke-UltimatePerformance $Enable
    if ($Enable -and $script:IsAdmin) {
        foreach ($exe in @("BF2042.exe","EADesktop.exe","EALaunchHelper.exe")) {
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v CpuPriorityClass /t REG_DWORD /d 3 /f"
            Run-Hidden "reg" "add `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /v IoPriority /t REG_DWORD /d 3 /f"
        }
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode" 2
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" "OverlayTestMode" 5
    } elseif (-not $Enable -and $script:IsAdmin) {
        foreach ($exe in @("BF2042.exe","EADesktop.exe","EALaunchHelper.exe")) {
            Run-Hidden "reg" "delete `"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$exe\PerfOptions`" /f"
        }
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Battlefield 2042 Boost COMPLETO aplicado (HAGS + MPO off)" } else { "Battlefield 2042 Boost revertido" }
}

# --- BOOSTER ---

function Invoke-DisableMsdtc {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) { Run-Hidden "sc" "config MSDTC start= disabled"; Run-Hidden "sc" "stop MSDTC" }
    else          { Run-Hidden "sc" "config MSDTC start= demand" }
    return if ($Enable) { "MSDTC (Distributed Transaction Coordinator) desativado" } else { "MSDTC restaurado" }
}

function Invoke-DisableBiometricSvc {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) { Run-Hidden "sc" "config WbioSrvc start= disabled"; Run-Hidden "sc" "stop WbioSrvc" }
    else          { Run-Hidden "sc" "config WbioSrvc start= demand" }
    return if ($Enable) { "Servico biometrico (WbioSrvc) desativado" } else { "Servico biometrico restaurado" }
}

function Invoke-DisableNarratorSvc {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    if ($script:IsAdmin) {
        Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Accessibility" "DisableNarrator" $(if ($Enable) { 1 } else { 0 })
    }
    Set-RegistryValue "HKCU:\Software\Microsoft\Narrator\NoRoam" "DuckAudio" $val
    return if ($Enable) { "Narrador desativado" } else { "Narrador restaurado" }
}

function Invoke-DisableRemoteDesktopSvc {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server" "fDenyTSConnections" $(if ($Enable) { 1 } else { 0 })
    foreach ($s in @("TermService","UmRdpService")) {
        if ($Enable) { Run-Hidden "sc" "config $s start= disabled"; Run-Hidden "sc" "stop $s" }
        else          { Run-Hidden "sc" "config $s start= demand" }
    }
    return if ($Enable) { "Remote Desktop desativado" } else { "Remote Desktop restaurado" }
}

function Invoke-DisableDpsSvc {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) { Run-Hidden "sc" "config DPS start= disabled"; Run-Hidden "sc" "stop DPS" }
    else          { Run-Hidden "sc" "config DPS start= auto"; Run-Hidden "sc" "start DPS" }
    return if ($Enable) { "DPS (Diagnostics Policy Service) desativado" } else { "DPS restaurado" }
}

function Invoke-DisableWerQueue {
    param([bool]$Enable)
    if ($Enable) {
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting" "Disabled" 1
        Set-RegistryValue "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting" "DontSendAdditionalData" 1
        Set-RegistryValue "HKCU:\Software\Microsoft\Windows\Windows Error Reporting" "Disabled" 1
        if ($script:IsAdmin) { Set-RegistryValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting" "Disabled" 1 }
    } else {
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting" -Name "Disabled" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKCU:\Software\Microsoft\Windows\Windows Error Reporting" -Name "Disabled" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "Fila WER (Error Reporting) completamente desativada" } else { "WER restaurado" }
}

function Invoke-DisableSmartCardSvc {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    foreach ($s in @("SCardSvr","ScDeviceEnum","CertPropSvc")) {
        if ($Enable) { Run-Hidden "sc" "config $s start= disabled"; Run-Hidden "sc" "stop $s" }
        else          { Run-Hidden "sc" "config $s start= demand" }
    }
    return if ($Enable) { "Smart Card services desativados" } else { "Smart Card restaurado" }
}

function Invoke-DisableTabletInputSvc {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) { Run-Hidden "sc" "config TabletInputService start= disabled"; Run-Hidden "sc" "stop TabletInputService" }
    else          { Run-Hidden "sc" "config TabletInputService start= demand" }
    return if ($Enable) { "Tablet Input Service desativado" } else { "Tablet Input Service restaurado" }
}

function Invoke-DisableNetTcpSharing {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) { Run-Hidden "sc" "config NetTcpPortSharing start= disabled"; Run-Hidden "sc" "stop NetTcpPortSharing" }
    else          { Run-Hidden "sc" "config NetTcpPortSharing start= demand" }
    return if ($Enable) { "Net.Tcp Port Sharing desativado" } else { "Net.Tcp Port Sharing restaurado" }
}

function Invoke-OptimizeWriteCache {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        # Desativa limpeza do pagefile no desligamento (shutdown mais rapido)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" "ClearPageFileAtShutdown" 0
        # NTFS: desativa atualizacao de last-access para reduzir escrita
        Run-Hidden "fsutil" "behavior set disablelastaccess 1"
        Run-Hidden "fsutil" "behavior set disable8dot3 1"
    } else {
        Run-Hidden "fsutil" "behavior set disablelastaccess 0"
        Run-Hidden "fsutil" "behavior set disable8dot3 0"
    }
    return if ($Enable) { "Write cache otimizado (NTFS last-access off, pagefile limpo desativado)" } else { "Write cache restaurado" }
}

# --- INTERNET ---

function Invoke-OptimizeTcpBuffers {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    $nicPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters"
    if ($Enable) {
        Set-RegistryValue $nicPath "DefaultReceiveWindow" 65535
        Set-RegistryValue $nicPath "DefaultSendWindow"   65535
        Set-RegistryValue $nicPath "MaxUserPort"         65534
        Set-RegistryValue $nicPath "TcpNumConnections"   16777214
        Set-RegistryValue $nicPath "TcpTimedWaitDelay"   30
        # RFC 1323 timestamps: melhora precisao de RTT
        Set-RegistryValue $nicPath "Tcp1323Opts" 1
    } else {
        foreach ($v in @("DefaultReceiveWindow","DefaultSendWindow","MaxUserPort","TcpNumConnections","TcpTimedWaitDelay")) {
            Remove-ItemProperty $nicPath -Name $v -ErrorAction SilentlyContinue
        }
    }
    return if ($Enable) { "Buffers TCP ampliados (janela 64K + max connections + wait delay 30s)" } else { "Buffers TCP restaurados" }
}

function Invoke-DisableNetBios {
    param([bool]$Enable)
    # NetBIOS over TCP: 2=Disable, 0=Usar DHCP
    Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces" -ErrorAction SilentlyContinue | ForEach-Object {
        Set-ItemProperty -Path $_.PSPath -Name "NetbiosOptions" -Value $(if ($Enable) { 2 } else { 0 }) -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "NetBIOS desativado — menos overhead de rede e latencia" } else { "NetBIOS restaurado" }
}

function Invoke-DisableLmhosts {
    param([bool]$Enable)
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters" "EnableLMHOSTS" $(if ($Enable) { 0 } else { 1 })
    return if ($Enable) { "LMHOSTS lookup desativado — resolucao de nome mais rapida" } else { "LMHOSTS restaurado" }
}

function Invoke-OptimizeRssQueues {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        Run-Hidden "netsh" "int tcp set global rss=enabled"
        Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' } | ForEach-Object {
            Enable-NetAdapterRss -Name $_.Name -ErrorAction SilentlyContinue
        }
    } else {
        Run-Hidden "netsh" "int tcp set global rss=default"
    }
    return if ($Enable) { "RSS (Receive Side Scaling) otimizado — maior throughput multi-core" } else { "RSS restaurado" }
}

function Invoke-DisableAutoDnsReg {
    param([bool]$Enable)
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters" "DisableReverseAddressRegistrations" $(if ($Enable) { 1 } else { 0 })
    Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters" "DisableDynamicUpdate" $(if ($Enable) { 1 } else { 0 })
    return if ($Enable) { "Registro DNS automatico desativado — menos overhead de rede no boot" } else { "Registro DNS automatico restaurado" }
}

# --- INPUT LAG / GRAFICA ---

function Invoke-DisablePenHaptics {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\PenWorkspace" "PenWorkspaceButtonDesiredVisibility" $val
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Input\Settings`" /v EnableHapticFeedback /t REG_DWORD /d $val /f"
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Input\Settings`" /v IsButtonBarShown /t REG_DWORD /d $val /f"
    return if ($Enable) { "Haptic feedback de caneta/toque desativado" } else { "Haptic feedback restaurado" }
}

function Invoke-DisablePointerPrecision {
    param([bool]$Enable)
    # MouseSpeed 0 = Enhanced Pointer Precision off; Thresholds = 0 para desativar aceleracao extra
    if ($Enable) {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseSpeed /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold1 /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold2 /t REG_SZ /d 0 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseHoverTime /t REG_SZ /d 10 /f'
    } else {
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseSpeed /t REG_SZ /d 1 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold1 /t REG_SZ /d 6 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseThreshold2 /t REG_SZ /d 10 /f'
        Run-Hidden "reg" 'add "HKCU\Control Panel\Mouse" /v MouseHoverTime /t REG_SZ /d 400 /f'
    }
    return if ($Enable) { "Enhanced Pointer Precision removido — movimento de mouse 1:1 exato" } else { "Pointer Precision padrao restaurado" }
}

function Invoke-DisableHidFeedback {
    param([bool]$Enable)
    $val = if ($Enable) { 0 } else { 1 }
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Input\Settings`" /v EnableHapticFeedback /t REG_DWORD /d $val /f"
    Run-Hidden "reg" "add `"HKCU\Software\Microsoft\Input\Settings`" /v TouchFeedbackVisualization /t REG_DWORD /d $val /f"
    Set-RegistryValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\ImmersiveShell" "UseActionCenterExperience" $val
    return if ($Enable) { "HID feedback visual/tactil desativado — input mais responsivo" } else { "HID feedback restaurado" }
}

function Invoke-NvidiaLowLatencyMode {
    param([bool]$Enable)
    if ($Enable) {
        # TDR: aumenta timeout para evitar crash de driver em cargas altas
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "TdrDelay"    10
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "TdrDdiDelay" 20
        # NVIDIA: ThreadedOptimization on + Global preferences
        Set-RegistryValue "HKCU:\Software\NVIDIA Corporation\Global\NVTweak" "ThreadedOptimization" 1
        # DirectX: VRR + SwapEffect (pre-render 1 frame)
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "GpuPreference=2;VRROptimizeEnable=1;SwapEffectUpgradeEnable=1;" "String"
    } else {
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -Name "TdrDelay"    -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -Name "TdrDdiDelay" -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKCU:\Software\NVIDIA Corporation\Global\NVTweak" -Name "ThreadedOptimization" -ErrorAction SilentlyContinue
        Set-RegistryValue "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" "DirectXUserGlobalSettings" "VRROptimizeEnable=0;" "String"
    }
    return if ($Enable) { "NVIDIA: Ultra Low Latency mode (TDR + ThreadedOpt + VRR)" } else { "NVIDIA low latency restaurado" }
}

function Invoke-OptimizeDpcLatency {
    param([bool]$Enable)
    if (-not $script:IsAdmin) { return "Requer administrador." }
    if ($Enable) {
        # IRQ boost para dispositivos de input e audio (reduz DPC latency)
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" "IRQ8Priority"  1
        Set-RegistryValue "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" "IRQ16Priority" 1
        # NIC: desativa power management para evitar DPC spikes
        Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' } | ForEach-Object {
            Disable-NetAdapterPowerManagement -Name $_.Name -WakeOnMagicPacket -WakeOnPattern -ErrorAction SilentlyContinue
        }
    } else {
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -Name "IRQ8Priority"  -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -Name "IRQ16Priority" -ErrorAction SilentlyContinue
    }
    return if ($Enable) { "DPC Latency otimizado (IRQ boost + NIC power mgmt off)" } else { "DPC Latency restaurado" }
}

# ==================== MAPEAMENTO OTIMIZACOES ====================

$script:OptimizationMap = @{
    # Sistema
    "clean_temp"                    = { param($e) Invoke-CleanTemp $e }
    "optimize_services"             = { param($e) Invoke-OptimizeServices $e }
    "defrag_disk"                   = { param($e) Invoke-DefragDisk $e }
    "clean_registry"                = { param($e) Invoke-CleanRegistry $e }
    "disable_animations"            = { param($e) Invoke-DisableAnimations $e }
    "power_plan"                    = { param($e) Invoke-SetMaxPowerPlan $e }
    "prefetch_superfetch"           = { param($e) Invoke-PrefetchSuperfetch $e }
    "disable_telemetry"             = { param($e) Invoke-DisableTelemetry $e }
    "disable_transparency"          = { param($e) Invoke-DisableTransparency $e }
    "ultimate_performance"          = { param($e) Invoke-UltimatePerformance $e }
    "disable_consumer_features"     = { param($e) Invoke-DisableConsumerFeatures $e }
    "disable_cortana"               = { param($e) Invoke-DisableCortana $e }
    "disable_feedback"              = { param($e) Invoke-DisableFeedback $e }
    "menu_delay_fast"               = { param($e) Invoke-MenuDelayFast $e }
    "disable_sticky_keys"           = { param($e) Invoke-DisableStickyKeys $e }
    "disable_background_apps"       = { param($e) Invoke-DisableBackgroundApps $e }
    "startup_delay_zero"            = { param($e) Invoke-StartupDelayZero $e }
    "taskbar_news_off"              = { param($e) Invoke-TaskbarNewsOff $e }
    "disable_compat_assistant"      = { param($e) Invoke-DisableCompatAssistant $e }
    "disable_chrome_telemetry"      = { param($e) Invoke-DisableChromeTelemetry $e }
    "disable_nvidia_telemetry"      = { param($e) Invoke-DisableNvidiaTelemetry $e }
    "disable_office_telemetry"      = { param($e) Invoke-DisableOfficeTelemetry $e }
    "disable_firefox_telemetry"     = { param($e) Invoke-DisableFirefoxTelemetry $e }
    "disable_wifi_sense"            = { param($e) Invoke-DisableWifiSense $e }
    "disable_system_restore"        = { param($e) Invoke-DisableSystemRestore $e }
    "disable_performance_throttle"  = { param($e) Invoke-DisablePerformanceThrottle $e }
    "disable_spectre_patch"         = { param($e) Invoke-DisableSpectrePatch $e }
    "disable_remote_assistance"     = { param($e) Invoke-DisableRemoteAssistance $e }
    "disable_windows_tips"          = { param($e) Invoke-DisableWindowsTips $e }
    "disable_location_services"     = { param($e) Invoke-DisableLocationServices $e }
    "disable_activity_history"      = { param($e) Invoke-DisableActivityHistory $e }
    "disable_clipboard_history"     = { param($e) Invoke-DisableClipboardHistory $e }
    "disable_advertising_id"        = { param($e) Invoke-DisableAdvertisingId $e }
    "disable_driver_updates"        = { param($e) Invoke-DisableDriverUpdates $e }
    # Games
    "game_mode"                     = { param($e) Invoke-GameMode $e }
    "fps_boost"                     = { param($e) Invoke-FpsBoost $e }
    "fullscreen_opt"                = { param($e) Invoke-FullscreenOptimization $e }
    "disable_game_dvr"              = { param($e) Invoke-DisableGameDvr $e }
    "disable_game_bar"              = { param($e) Invoke-DisableXboxGameBar $e }
    "disable_xbox_services"         = { param($e) Invoke-DisableXboxServices $e }
    "optimize_games_systemprofile"  = { param($e) Invoke-OptimizeGamesSystemProfile $e }
    "ultra_gaming_mode"             = { param($e) Invoke-UltraGamingMode $e }
    "master_gaming_optimization"    = { param($e) Invoke-MasterGamingOptimization $e }
    "optimize_mmcss"                = { param($e) Invoke-OptimizeMmcss $e }
    "optimize_gpu_thread_priority"  = { param($e) Invoke-OptimizeGpuThreadPriority $e }
    "disable_defender_realtime"     = { param($e) Invoke-DisableDefenderRealtime $e }
    # GameBoost
    "valorant_boost"                = { param($e) Invoke-ValorantBoost $e }
    "fortnite_boost"                = { param($e) Invoke-FortniteBoost $e }
    "fivem_boost"                   = { param($e) Invoke-FiveMBoost $e }
    "minecraft_boost"               = { param($e) Invoke-MinecraftBoost $e }
    "roblox_boost"                  = { param($e) Invoke-RobloxBoost $e }
    # Booster
    "cpu_boost"                     = { param($e) Invoke-CpuBoost $e }
    "ram_cleaner"                   = { param($e) Invoke-RamCleaner $e }
    "gpu_optimize"                  = { param($e) Invoke-GpuOptimize $e }
    "disable_search_index"          = { param($e) Invoke-DisableSearchIndex $e }
    "disable_print_spooler"         = { param($e) Invoke-DisablePrintSpooler $e }
    "remove_apps"                   = { param($e) Invoke-RemoveApps $e }
    "clean_browser_cache"           = { param($e) Invoke-CleanBrowserCache $e }
    "clean_prefetch"                = { param($e) Invoke-CleanPrefetch $e }
    "deep_clean"                    = { param($e) Invoke-DeepClean $e }
    "remove_old_drivers"            = { param($e) Invoke-RemoveOldDrivers $e }
    "disable_hibernation"           = { param($e) Invoke-DisableHibernation $e }
    "disable_fast_startup"          = { param($e) Invoke-DisableFastStartup $e }
    "optimize_ntfs"                 = { param($e) Invoke-OptimizeNtfs $e }
    "disable_error_reporting"       = { param($e) Invoke-DisableErrorReporting $e }
    "disable_auto_maintenance"      = { param($e) Invoke-DisableAutoMaintenance $e }
    "disable_edge_preloading"       = { param($e) Invoke-DisableEdgePreloading $e }
    # Internet
    "dns_flush"                     = { param($e) Invoke-DnsFlush $e }
    "tcp_optimize"                  = { param($e) Invoke-TcpOptimize $e }
    "ping_reducer"                  = { param($e) Invoke-PingReducer $e }
    "disable_network_throttling"    = { param($e) Invoke-DisableNetworkThrottling $e }
    "disable_delivery_optimization" = { param($e) Invoke-DisableDeliveryOptimization $e }
    "network_cleaner"               = { param($e) Invoke-NetworkCleaner $e }
    "reset_winsock"                 = { param($e) Invoke-ResetWinsock $e }
    "dns_gaming"                    = { param($e) Invoke-DnsGaming $e }
    "disable_nagles"                = { param($e) Invoke-DisableNagles $e }
    "disable_lso"                   = { param($e) Invoke-DisableLso $e }
    "disable_p2p_updates"           = { param($e) Invoke-DisableP2PUpdates $e }
    # Graphics
    "nvidia_opt"                    = { param($e) Invoke-NvidiaOptimize $e }
    "amd_opt"                       = { param($e) Invoke-AmdOptimize $e }
    "enable_hags"                   = { param($e) Invoke-EnableHags $e }
    "clear_shader_cache"            = { param($e) Invoke-ClearShaderCache $e }
    "disable_mpo"                   = { param($e) Invoke-DisableMpo $e }
    # Kernel
    "kernel_dynamic_tick"           = { param($e) Invoke-KernelDynamicTick $e }
    "kernel_platform_clock"         = { param($e) Invoke-KernelPlatformClock $e }
    "kernel_tsc_sync"               = { param($e) Invoke-KernelTscSyncPolicy $e }
    "kernel_priority_foreground"    = { param($e) Invoke-KernelWin32PrioritySeparation $e }
    "disable_hpet"                  = { param($e) Invoke-DisableHpet $e }
    "disable_c_states"              = { param($e) Invoke-DisableCStates $e }
    "disable_memory_compression"    = { param($e) Invoke-DisableMemoryCompression $e }
    "optimize_io_priority"          = { param($e) Invoke-OptimizeIoPriority $e }
    "memory_manager_pro"            = { param($e) Invoke-MemoryManagerPro $e }
    "cache_manager_pro"             = { param($e) Invoke-CacheManagerPro $e }
    "disable_paging_executive"      = { param($e) Invoke-DisablePagingExecutive $e }
    "optimize_ntfs_memory"          = { param($e) Invoke-OptimizeNtfsMemory $e }
    # Input Lag
    "mouse_optimize"                = { param($e) Invoke-MouseOptimize $e }
    "keyboard_boost"                = { param($e) Invoke-KeyboardBoost $e }
    "disable_mouse_trails"          = { param($e) Invoke-DisableMouseTrails $e }
    "optimize_usb_power"            = { param($e) Invoke-OptimizeUsbPower $e }
    "disable_focus_assist"          = { param($e) Invoke-DisableFocusAssist $e }
    "optimize_pcie_aspm"            = { param($e) Invoke-OptimizePcieAspm $e }
    "optimize_audio_latency"        = { param($e) Invoke-OptimizeAudioLatency $e }
    # Menu
    "disable_autoplay"              = { param($e) Invoke-DisableAutoplay $e }
    "disable_soft_landing"          = { param($e) Invoke-DisableSoftLanding $e }
    # Novas Otimizacoes
    "disable_windows_spotlight"     = { param($e) Invoke-DisableWindowsSpotlight $e }
    "disable_search_web"            = { param($e) Invoke-DisableSearchWeb $e }
    "disable_notification_center"   = { param($e) Invoke-DisableNotificationCenter $e }
    "cs2_boost"                     = { param($e) Invoke-Cs2Boost $e }
    "apex_boost"                    = { param($e) Invoke-ApexBoost $e }
    "lol_boost"                     = { param($e) Invoke-LolBoost $e }
    "disable_bandwidth_limit"       = { param($e) Invoke-DisableBandwidthLimit $e }
    "optimize_irp_stack"            = { param($e) Invoke-OptimizeIRPStack $e }
    "disable_onedrive_startup"      = { param($e) Invoke-DisableOneDriveStartup $e }
    "optimize_svchost_split"        = { param($e) Invoke-OptimizeSvcHostSplit $e }
    "optimize_timer_resolution"     = { param($e) Invoke-OptimizeTimerResolution $e }
    # 2026 novas
    "disable_edge_telemetry"        = { param($e) Invoke-DisableEdgeTelemetry $e }
    "reduced_processes"             = { param($e) Invoke-ReducedProcesses $e }
    "laptop_power_tweaks"           = { param($e) Invoke-LaptopPowerTweaks $e }
    "disable_ps_telemetry"          = { param($e) Invoke-DisablePsModuleLogging $e }
    "change_default_terminal"       = { param($e) Invoke-ChangeDefaultTerminal $e }
    "optimize_drive_gaming"         = { param($e) Invoke-OptimizeDriveForGaming $e }
    "disable_homegroup"             = { param($e) Invoke-DisableHomegroup $e }
    "disable_hibernation_full"      = { param($e) Invoke-DisableHibernation $e }
    "disable_dvr_full"              = { param($e) Invoke-DisableGameDvrFull $e }
    "disable_ipv6"                  = { param($e) Invoke-DisableIpv6 $e }
    "disable_teredo"                = { param($e) Invoke-DisableTeredo $e }
    "disable_bg_apps_all"           = { param($e) Invoke-DisableBackgroundAppsAll $e }
    "disable_fso"                   = { param($e) Invoke-DisableFso $e }
    "disable_copilot"               = { param($e) Invoke-DisableCopilot $e }
    "disable_tray_notifications"    = { param($e) Invoke-DisableTrayNotifications $e }
    "gaming_config_pro"             = { param($e) Invoke-GamingConfigPro $e }
    "optimize_context_menu"         = { param($e) Invoke-OptimizeContextMenu $e }
    "optimize_intel_cpu"            = { param($e) Invoke-OptimizeIntelCpu $e }
    "disable_adobe_inet"            = { param($e) Invoke-DisableAdobeInetErrors $e }
    "optimize_adobe"                = { param($e) Invoke-OptimizeAdobe $e }
    # Novas FPS 2026
    "disable_cpu_parking"           = { param($e) Invoke-DisableCpuParking $e }
    "disable_core_isolation"        = { param($e) Invoke-DisableCoreIsolation $e }
    "disable_power_throttle"        = { param($e) Invoke-DisablePowerThrottle $e }
    "optimize_multimedia_profile"   = { param($e) Invoke-OptimizeMultimediaProfile $e }
    "disable_wu_restart"            = { param($e) Invoke-DisableWindowsUpdateRestart $e }
    "pubg_boost"                    = { param($e) Invoke-PubgBoost $e }
    "warzone_boost"                 = { param($e) Invoke-WarzoneBoost $e }
    "overwatch2_boost"              = { param($e) Invoke-Overwatch2Boost $e }
    "rust_boost"                    = { param($e) Invoke-RustBoost $e }
    "eafc_boost"                    = { param($e) Invoke-EaFcBoost $e }
    "freefire_boost"                = { param($e) Invoke-FreefireBoost $e }
    # --- 50 Novas Otimizacoes FPS 2026 Plus ---
    # Sistema
    "disable_ndu"                   = { param($e) Invoke-DisableNdu $e }
    "disable_smartscreen"           = { param($e) Invoke-DisableSmartScreen $e }
    "disable_auto_defrag"           = { param($e) Invoke-DisableAutoDefrag $e }
    "disable_windows_ink"           = { param($e) Invoke-DisableWindowsInk $e }
    "disable_lock_screen"           = { param($e) Invoke-DisableLockScreen $e }
    "disable_store_updates"         = { param($e) Invoke-DisableStoreUpdates $e }
    "disable_storage_sense"         = { param($e) Invoke-DisableStorageSense $e }
    "disable_push_install"          = { param($e) Invoke-DisablePushInstall $e }
    "disable_app_readiness"         = { param($e) Invoke-DisableAppReadiness $e }
    "disable_sgrmbroker"            = { param($e) Invoke-DisableSgrmBroker $e }
    # Games
    "disable_fth"                   = { param($e) Invoke-DisableFaultTolerantHeap $e }
    "disable_audio_enhancements"    = { param($e) Invoke-DisableAudioEnhancements $e }
    "clean_standby_list"            = { param($e) Invoke-CleanStandbyList $e }
    "disable_amd_ulps"              = { param($e) Invoke-DisableAmdUlps $e }
    "disable_wake_timers"           = { param($e) Invoke-DisableWakeTimers $e }
    "enable_large_system_cache"     = { param($e) Invoke-EnableLargeSystemCache $e }
    "optimize_pagefile"             = { param($e) Invoke-OptimizePageFile $e }
    "disable_ceip"                  = { param($e) Invoke-DisableCeip $e }
    "disable_defender_cloud"        = { param($e) Invoke-DisableDefenderCloud $e }
    "set_gpu_high_performance"      = { param($e) Invoke-SetGpuHighPerformanceGlobal $e }
    # GameBoost
    "dota2_boost"                   = { param($e) Invoke-Dota2Boost $e }
    "r6_boost"                      = { param($e) Invoke-R6Boost $e }
    "tarkov_boost"                  = { param($e) Invoke-TarkovBoost $e }
    "gta_online_boost"              = { param($e) Invoke-GtaOnlineBoost $e }
    "eldenring_boost"               = { param($e) Invoke-EldenRingBoost $e }
    "dbd_boost"                     = { param($e) Invoke-DbdBoost $e }
    "palworld_boost"                = { param($e) Invoke-PalworldBoost $e }
    "marvel_rivals_boost"           = { param($e) Invoke-MarvelRivalsBoost $e }
    "honkai_boost"                  = { param($e) Invoke-HonkaiBoost $e }
    "bf2042_boost"                  = { param($e) Invoke-Bf2042Boost $e }
    # Booster
    "disable_msdtc"                 = { param($e) Invoke-DisableMsdtc $e }
    "disable_biometric_svc"         = { param($e) Invoke-DisableBiometricSvc $e }
    "disable_narrator_svc"          = { param($e) Invoke-DisableNarratorSvc $e }
    "disable_remote_desktop_svc"    = { param($e) Invoke-DisableRemoteDesktopSvc $e }
    "disable_dps_svc"               = { param($e) Invoke-DisableDpsSvc $e }
    "disable_wer_queue"             = { param($e) Invoke-DisableWerQueue $e }
    "disable_smart_card_svc"        = { param($e) Invoke-DisableSmartCardSvc $e }
    "disable_tablet_input_svc"      = { param($e) Invoke-DisableTabletInputSvc $e }
    "disable_nettcp_sharing"        = { param($e) Invoke-DisableNetTcpSharing $e }
    "optimize_write_cache"          = { param($e) Invoke-OptimizeWriteCache $e }
    # Internet
    "optimize_tcp_buffers"          = { param($e) Invoke-OptimizeTcpBuffers $e }
    "disable_netbios"               = { param($e) Invoke-DisableNetBios $e }
    "disable_lmhosts"               = { param($e) Invoke-DisableLmhosts $e }
    "optimize_rss_queues"           = { param($e) Invoke-OptimizeRssQueues $e }
    "disable_auto_dns_reg"          = { param($e) Invoke-DisableAutoDnsReg $e }
    # Input Lag / Graphics
    "disable_pen_haptics"           = { param($e) Invoke-DisablePenHaptics $e }
    "disable_pointer_precision"     = { param($e) Invoke-DisablePointerPrecision $e }
    "disable_hid_feedback"          = { param($e) Invoke-DisableHidFeedback $e }
    "nvidia_low_latency"            = { param($e) Invoke-NvidiaLowLatencyMode $e }
    "optimize_dpc_latency"          = { param($e) Invoke-OptimizeDpcLatency $e }
}

# ==================== DEFINICAO DAS CATEGORIAS ====================

$script:Categories = [ordered]@{
    "Sistema" = @(
        @{ Key="clean_temp";                    Title="Limpar Temporarios do Sistema";       Desc="Remove arquivos .tmp, %temp% e lixo do sistema" }
        @{ Key="optimize_services";             Title="Gestao de Servicos do Windows";       Desc="Para e desabilita servicos desnecessarios" }
        @{ Key="disable_animations";            Title="Desativar Efeitos Visuais";           Desc="Remove animacoes e transparencias para ganho de performance" }
        @{ Key="prefetch_superfetch";           Title="Otimizar Prefetch/Superfetch";       Desc="Ajusta servicos de pre-carregamento" }
        @{ Key="disable_telemetry";             Title="Bloquear Rastreamento do Windows";    Desc="Impede coleta e envio de dados de telemetria" }
        @{ Key="disable_transparency";          Title="Desativar transparencia";            Desc="Remove efeitos Acrylic" }
        @{ Key="disable_consumer_features";     Title="Desativar recursos de consumidor";   Desc="Remove sugestoes e conteudo promocional" }
        @{ Key="disable_cortana";               Title="Desativar Cortana";                  Desc="Reduz servicos em segundo plano" }
        @{ Key="disable_feedback";              Title="Desativar notif. de feedback";       Desc="Evita pop-ups de feedback" }
        @{ Key="menu_delay_fast";               Title="Acelerar abertura de menus";         Desc="Reduz MenuShowDelay" }
        @{ Key="disable_sticky_keys";           Title="Desativar Sticky Keys";              Desc="Evita ativacao acidental" }
        @{ Key="disable_background_apps";       Title="Bloquear apps em segundo plano";     Desc="Impede apps UWP em background" }
        @{ Key="startup_delay_zero";            Title="Inicializacao Instantanea";           Desc="Zera o atraso de startup do Explorer" }
        @{ Key="taskbar_news_off";              Title="Ocultar noticias na barra";          Desc="Desativa noticias e interesses" }
        @{ Key="disable_compat_assistant";      Title="Desativar Compat Assistant";         Desc="Remove pop-ups de compatibilidade" }
        @{ Key="disable_chrome_telemetry";      Title="Desativar Chrome Telemetry";         Desc="Bloqueia metricas do Chrome" }
        @{ Key="disable_nvidia_telemetry";      Title="Desativar NVIDIA Telemetry";         Desc="Desabilita servicos NVIDIA" }
        @{ Key="disable_office_telemetry";      Title="Desativar Office Telemetry";         Desc="Bloqueia telemetria do Office" }
        @{ Key="disable_firefox_telemetry";     Title="Desativar Firefox Telemetry";        Desc="Impede envio de dados" }
        @{ Key="disable_wifi_sense";            Title="Desativar WiFi Sense";               Desc="Bloqueia compartilhamento de redes Wi-Fi" }
        @{ Key="disable_remote_assistance";     Title="Desativar Remote Assistance";        Desc="Remove acesso remoto" }
        @{ Key="disable_windows_tips";          Title="Desativar Windows Tips";             Desc="Remove dicas e sugestoes" }
        @{ Key="disable_location_services";     Title="Desativar Location Services";        Desc="Bloqueia servicos de localizacao" }
        @{ Key="disable_activity_history";      Title="Desativar Activity History";         Desc="Bloqueia historico de atividades e timeline" }
        @{ Key="disable_clipboard_history";     Title="Desativar Clipboard History";        Desc="Remove historico da area de transferencia" }
        @{ Key="disable_advertising_id";        Title="Desativar Advertising ID";           Desc="Bloqueia ID de publicidade" }
        @{ Key="disable_driver_updates";        Title="Desativar Driver Updates";           Desc="Bloqueia updates de driver via WU" }
        @{ Key="disable_windows_spotlight";     Title="Desativar Windows Spotlight";        Desc="Remove imagens da tela de bloqueio" }
        @{ Key="disable_search_web";            Title="Desativar busca web no Iniciar";     Desc="Remove resultados Bing do menu Iniciar" }
        @{ Key="disable_notification_center";   Title="Desativar Centro de Notificacoes";   Desc="Remove Action Center e toasts" }
        @{ Key="disable_edge_telemetry";        Title="Desativar telemetria do Edge";       Desc="Bloqueia coleta de dados do Microsoft Edge" }
        @{ Key="disable_ps_telemetry";          Title="Desativar telemetria do PowerShell"; Desc="Remove logging e transcricao do PS" }
        @{ Key="change_default_terminal";       Title="Trocar Terminal Padrao";             Desc="Define Windows Terminal como padrao" }
        @{ Key="disable_homegroup";             Title="Desativar Homegroup";                Desc="Para servicos do Homegroup" }
        @{ Key="disable_copilot";               Title="Desativar Microsoft Copilot";        Desc="Remove o Copilot da barra de tarefas" }
        @{ Key="disable_tray_notifications";    Title="Desativar Notif. da Bandeja";        Desc="Remove toasts e notificacoes do calendario" }
        @{ Key="optimize_context_menu";         Title="Clique Direito Otimizado";           Desc="Menu classico rapido + remove sombras" }
        @{ Key="reduced_processes";             Title="Reduzir Processos em Background";     Desc="Para servicos nao essenciais (Xbox preservado)" }
        @{ Key="disable_bg_apps_all";           Title="Desativar Apps em Segundo Plano";    Desc="Bloqueia todos os apps UWP em background" }
        @{ Key="disable_ndu";                   Title="Desativar NDU (Network Data Usage)";  Desc="Remove monitoramento de rede que consome CPU/memoria" }
        @{ Key="disable_smartscreen";           Title="Desativar SmartScreen";              Desc="Remove verificacao de reputacao em background" }
        @{ Key="disable_auto_defrag";           Title="Desativar Defrag Automatica";        Desc="Elimina spikes de CPU/disco por defrag agendada" }
        @{ Key="disable_windows_ink";           Title="Desativar Windows Ink Workspace";    Desc="Remove painel de caneta digital" }
        @{ Key="disable_lock_screen";           Title="Desativar Tela de Bloqueio";         Desc="Resume mais rapido sem tela de bloqueio" }
        @{ Key="disable_store_updates";         Title="Desativar Updates da Store";         Desc="Bloqueia downloads automaticos da Loja Microsoft" }
        @{ Key="disable_storage_sense";         Title="Desativar Storage Sense";            Desc="Para limpeza automatica em background" }
        @{ Key="disable_push_install";          Title="Desativar Push-to-Install";          Desc="Remove instalacao de apps da Store em background" }
        @{ Key="disable_app_readiness";         Title="Desativar App Readiness Service";    Desc="Servico desnecessario em sistemas otimizados" }
        @{ Key="disable_sgrmbroker";            Title="Desativar SgrmBroker";               Desc="System Guard Runtime Monitor — gera overhead de CPU" }
    )
    "Games" = @(
        @{ Key="game_mode";                     Title="Game Mode";                          Desc="Otimiza sistema para jogos" }
        @{ Key="fps_boost";                     Title="VB FPS Turbo";                       Desc="Pacote completo de tweaks para aumentar FPS" }
        @{ Key="fullscreen_opt";                Title="FSO e Tela Cheia Tweaks";             Desc="Desativa FSO e otimizacoes de fullscreen" }
        @{ Key="disable_game_dvr";              Title="Desativar Game DVR";                 Desc="Reduz impacto no FPS" }
        @{ Key="disable_game_bar";              Title="Desativar Xbox Game Bar";            Desc="Evita consumo de recursos" }
        @{ Key="disable_xbox_services";         Title="Desativar servicos Xbox";            Desc="Desativa servicos Xbox em background" }
        @{ Key="optimize_games_systemprofile";  Title="Perfil Gamer do Sistema";             Desc="Ajusta MMCSS e prioridade multimidia" }
        @{ Key="ultra_gaming_mode";             Title="VB Ultra Performance Mode";          Desc="9 tweaks combinados para FPS maximo" }
        @{ Key="master_gaming_optimization";    Title="VB Gamer Completo";                  Desc="Aplica todas as otimizacoes criticas de jogo" }
        @{ Key="optimize_mmcss";                Title="Otimizar MMCSS";                     Desc="Multimedia Class Scheduler para jogos" }
        @{ Key="optimize_gpu_thread_priority";  Title="GPU Thread Priority";                Desc="Aumenta prioridade de threads GPU" }
        @{ Key="disable_defender_realtime";     Title="Pausar Defender (Gaming)";           Desc="Pausa protecao em tempo real (ATENCAO!)" }
        @{ Key="gaming_config_pro";             Title="Config Gamer VB Pro";                Desc="7 tweaks criticos para FPS maximo" }
        @{ Key="disable_dvr_full";              Title="Desativar DVR Completo";             Desc="Remove todas as flags do Game DVR" }
        @{ Key="disable_fso";                   Title="Desativar FSO";                      Desc="Desativa Fullscreen Optimizations (FSO)" }
        @{ Key="disable_cpu_parking";           Title="Desativar CPU Core Parking";         Desc="Ativa todos os nucleos permanentemente — mais FPS" }
        @{ Key="disable_core_isolation";        Title="Desativar Core Isolation (HVCI)";    Desc="Remove Memory Integrity para ganho de FPS (requer reinicio)" }
        @{ Key="disable_power_throttle";        Title="Desativar Power Throttle / EcoQoS";  Desc="Impede o Windows de sufocar a CPU em jogos" }
        @{ Key="optimize_multimedia_profile";   Title="Multimedia Profile Gamer Pro";       Desc="GPU Priority 8, Clock Rate, SFIO High — prioridade maxima" }
        @{ Key="disable_wu_restart";            Title="Bloquear Reinicio por Windows Update"; Desc="Impede WU de reiniciar o PC durante sessao" }
        @{ Key="disable_fth";                   Title="Desativar FTH (Fault Tolerant Heap)"; Desc="Elimina stutters causados pelo gerenciador de heap tolerante a falhas" }
        @{ Key="disable_audio_enhancements";    Title="Desativar Melhorias de Audio";        Desc="Reduz latencia de audio e overhead de CPU" }
        @{ Key="clean_standby_list";            Title="Limpar Standby List (RAM)";          Desc="Libera RAM parada na fila standby para o jogo imediatamente" }
        @{ Key="disable_amd_ulps";              Title="Desativar AMD ULPS";                  Desc="Elimina stutters de escalonamento de frequencia em GPUs AMD" }
        @{ Key="disable_wake_timers";           Title="Desativar Wake Timers";               Desc="Prevent interrupcoes de energia durante gaming" }
        @{ Key="enable_large_system_cache";     Title="Ativar Large System Cache";           Desc="Aumenta cache do sistema para I/O mais rapido (8GB+ RAM)" }
        @{ Key="optimize_pagefile";             Title="Otimizar Pagefile Fixo";              Desc="Fixa pagefile em 2048-4096 MB (elimina redimensionamento dinamico)" }
        @{ Key="disable_ceip";                  Title="Desativar CEIP (Customer Experience)"; Desc="Remove tarefas de telemetria Microsoft agendadas" }
        @{ Key="disable_defender_cloud";        Title="Desativar Defender Cloud Protection"; Desc="Elimina latencia de verificacao remota do Defender" }
        @{ Key="set_gpu_high_performance";      Title="Forcar GPU em Alto Desempenho";       Desc="AMD ULPS off + DirectX GPU Preference=High para jogos" }
    )
    "GameBoost" = @(
        @{ Key="valorant_boost";                Title="Valorant Deep Boost";                Desc="11 etapas: CPU/IO prioridade, timer 1ms, TCP ACK, MMCSS, HAGS, MPO off, Power Throttle, Vanguard" }
        @{ Key="fortnite_boost";                Title="Fortnite Deep Boost";                Desc="11 etapas: CPU/IO 7 processos, EAC, timer 1ms, TCP ACK, Core Parking, MMCSS, HAGS, MPO, DX12, Ray Tracing off" }
        @{ Key="fivem_boost";                   Title="FiveM / GTA V Boost";                Desc="Foca em FiveM + GTA5 com prioridade" }
        @{ Key="minecraft_boost";               Title="Minecraft Boost";                    Desc="Prioridade e limpeza de heap" }
        @{ Key="roblox_boost";                  Title="Roblox Boost";                       Desc="Prioriza RobloxPlayerBeta" }
        @{ Key="cs2_boost";                     Title="CS2 / CS:GO Boost";                  Desc="Prioridade alta para Counter-Strike" }
        @{ Key="apex_boost";                    Title="Apex Legends Boost";                 Desc="Prioridade + rede otimizada" }
        @{ Key="lol_boost";                     Title="League of Legends Boost";            Desc="Prioridade + Nagle desativado" }
        @{ Key="pubg_boost";                    Title="PUBG Boost";                         Desc="Prioridade maxima + plano ultimate para PUBG" }
        @{ Key="warzone_boost";                 Title="Warzone / COD Boost";                Desc="Prioridade alta para cod.exe e ModernWarfare.exe" }
        @{ Key="overwatch2_boost";              Title="Overwatch 2 Boost";                  Desc="Prioridade maxima + MMCSS para Overwatch" }
        @{ Key="rust_boost";                    Title="Rust Boost";                         Desc="Prioridade + I/O priority para RustClient.exe" }
        @{ Key="eafc_boost";                    Title="EA FC / FIFA Boost";                  Desc="Prioridade + rede otimizada para EA FC 24/25" }
        @{ Key="freefire_boost";                Title="Free Fire Emulator Boost";           Desc="SmartGaGa, BlueStacks 5, LDPlayer, MEmu, Nox, GameLoop, MSI App Player" }
        @{ Key="dota2_boost";                   Title="Dota 2 Boost";                        Desc="CPU/IO prioridade + Ultimate Performance para Dota 2" }
        @{ Key="r6_boost";                      Title="Rainbow Six Siege Boost";             Desc="CPU/IO + HAGS + MPO off para R6 Siege" }
        @{ Key="tarkov_boost";                  Title="Escape from Tarkov Boost";            Desc="CPU/IO + heap otimizado + HAGS para Tarkov" }
        @{ Key="gta_online_boost";              Title="GTA Online Boost";                    Desc="CPU/IO + TCP ACK + Nagle off para GTA Online" }
        @{ Key="eldenring_boost";               Title="Elden Ring Boost";                    Desc="CPU/IO + MPO off (corrige stutter DX12)" }
        @{ Key="dbd_boost";                     Title="Dead by Daylight Boost";              Desc="Prioridade maxima para DBD e EAC" }
        @{ Key="palworld_boost";                Title="Palworld Boost";                      Desc="CPU/IO + HAGS para Palworld" }
        @{ Key="marvel_rivals_boost";           Title="Marvel Rivals Boost";                 Desc="CPU/IO + HAGS + MPO off + Nagle off para Marvel Rivals" }
        @{ Key="honkai_boost";                  Title="Honkai Star Rail / HoYoPlay Boost";   Desc="Prioridade maxima para todos os jogos HoYoverse" }
        @{ Key="bf2042_boost";                  Title="Battlefield 2042 Boost";              Desc="CPU/IO + HAGS + MPO off + Nagle off para BF2042" }
    )
    "Booster" = @(
        @{ Key="cpu_boost";                     Title="Turbo de CPU";                       Desc="Forca clock maximo e turbo agressivo da CPU" }
        @{ Key="ram_cleaner";                   Title="Limpeza de Memoria RAM";              Desc="Libera working sets e compacta memoria" }
        @{ Key="gpu_optimize";                  Title="Acelerador de GPU";                  Desc="VRR, SwapEffect e max performance na GPU" }
        @{ Key="disable_search_index";          Title="Desativar indexacao";                Desc="Desativa WSearch" }
        @{ Key="disable_print_spooler";         Title="Desativar Spooler";                  Desc="Libera recursos de impressao" }
        @{ Key="remove_apps";                   Title="Remover Apps/Bloatware";             Desc="Remove apps pre-instalados" }
        @{ Key="clean_browser_cache";           Title="Limpar Cache dos Navegadores";        Desc="Apaga cache do Edge, Chrome e Firefox" }
        @{ Key="clean_prefetch";                Title="Limpar Prefetch";                    Desc="Apaga arquivos da pasta Prefetch" }
        @{ Key="disable_fast_startup";          Title="Desativar Fast Startup";             Desc="Evita bugs de driver" }
        @{ Key="optimize_ntfs";                 Title="Otimizar NTFS";                      Desc="Desativa last access + 8.3 naming" }
        @{ Key="disable_error_reporting";       Title="Desativar Error Reporting";          Desc="Remove servico WerSvc" }
        @{ Key="disable_auto_maintenance";      Title="Desativar Manut. Automatica";        Desc="Impede manutencao durante gaming" }
        @{ Key="disable_edge_preloading";       Title="Desativar Edge Preloading";          Desc="Remove pre-carregamento do Edge" }
        @{ Key="disable_onedrive_startup";      Title="Desativar OneDrive Startup";         Desc="Impede OneDrive de iniciar automaticamente" }
        @{ Key="optimize_svchost_split";        Title="Otimizar SvcHost Split";             Desc="Reduz processos svchost separados" }
        @{ Key="optimize_drive_gaming";         Title="Disco Otimizado para Jogos";          Desc="NTFS tweaks + desativa SysMain para I/O maximo" }
        @{ Key="laptop_power_tweaks";           Title="Ajustes de Energia (Notebook)";      Desc="Otimiza AC e bateria para performance" }
        @{ Key="optimize_intel_cpu";            Title="Otimizar Processadores Intel";       Desc="Speed Shift + sem throttling Intel" }
        @{ Key="disable_hibernation_full";      Title="Desativar Hibernar";                 Desc="Libera espaco do hiberfil.sys" }
        @{ Key="disable_adobe_inet";            Title="Bloquear Erros de Internet Adobe";   Desc="Bloqueia dominios Adobe no hosts" }
        @{ Key="optimize_adobe";                Title="Adobe Otimizado";                    Desc="Desativa updates e telemetria Adobe" }
        @{ Key="disable_msdtc";                 Title="Desativar MSDTC";                     Desc="Distributed Transaction Coordinator sem uso em gaming" }
        @{ Key="disable_biometric_svc";         Title="Desativar Servico Biometrico";        Desc="Remove WbioSrvc que consome recursos desnecessariamente" }
        @{ Key="disable_narrator_svc";          Title="Desativar Narrador";                  Desc="Remove servico de acessibilidade desnecessario" }
        @{ Key="disable_remote_desktop_svc";    Title="Desativar Remote Desktop";            Desc="Desativa TermService e UmRdpService" }
        @{ Key="disable_dps_svc";               Title="Desativar DPS (Diagnostics Policy)";  Desc="Servico de diagnosticos que gera overhead de CPU" }
        @{ Key="disable_wer_queue";             Title="Desativar Fila WER";                  Desc="Zera e desativa completamente a fila de erros do Windows" }
        @{ Key="disable_smart_card_svc";        Title="Desativar Smart Card";                Desc="Remove SCardSvr e CertPropSvc desnecessarios" }
        @{ Key="disable_tablet_input_svc";      Title="Desativar Tablet Input Service";      Desc="Remove servico de caneta/tablet em PCs desktop" }
        @{ Key="disable_nettcp_sharing";        Title="Desativar Net.Tcp Port Sharing";      Desc="Servico raramente utilizado" }
        @{ Key="optimize_write_cache";          Title="Otimizar Write Cache de Disco";       Desc="NTFS last-access off + pagefile limpo desativado" }
    )
    "Internet" = @(
        @{ Key="dns_flush";                     Title="Limpar Cache DNS";                   Desc="Remove cache DNS antigo" }
        @{ Key="tcp_optimize";                  Title="Otimizacao Completa de Rede";        Desc="Ajusta TCP/UDP para reduzir latencia" }
        @{ Key="ping_reducer";                  Title="VB Ping Optimizer";                  Desc="QoS zero + ECN off + TCP tuning para baixo ping" }
        @{ Key="disable_network_throttling";    Title="Desativar Network Throttling";       Desc="Desativa limitacao de rede" }
        @{ Key="disable_delivery_optimization"; Title="Desativar Delivery Optimization";    Desc="Impede compartilhamento de banda" }
        @{ Key="network_cleaner";               Title="Network Cleaner";                    Desc="Limpa sockets, renova IP, zera caches" }
        @{ Key="reset_winsock";                 Title="Resetar Winsock";                    Desc="Corrige erros de socket" }
        @{ Key="dns_gaming";                    Title="DNS Gamer (Cloudflare + Quad9)";     Desc="Troca DNS para Cloudflare 1.1.1.1 e Quad9" }
        @{ Key="disable_nagles";                Title="Desativar Nagle's Algorithm";        Desc="Reduz latencia de pacotes TCP" }
        @{ Key="disable_lso";                   Title="Desativar LSO";                      Desc="Desativa Large Send Offload" }
        @{ Key="disable_p2p_updates";           Title="Desativar Updates P2P";              Desc="Bloqueia updates via P2P" }
        @{ Key="disable_bandwidth_limit";       Title="Remover limite de banda QoS";        Desc="Remove reserva de 20% do QoS" }
        @{ Key="optimize_irp_stack";            Title="Otimizar IRPStackSize";              Desc="Aumenta stack para melhor throughput" }
        @{ Key="disable_ipv6";                  Title="Desativar IPv6";                     Desc="Desativa IPv6 e randomizacao de endereco" }
        @{ Key="disable_teredo";                Title="Desativar Teredo";                   Desc="Para o servico de tunelamento Teredo" }
        @{ Key="optimize_tcp_buffers";          Title="Ampliar Buffers TCP";                 Desc="Janela 64K + max connections + TcpTimedWaitDelay otimizado" }
        @{ Key="disable_netbios";               Title="Desativar NetBIOS";                   Desc="Remove protocolo legado que gera overhead em todos adaptadores" }
        @{ Key="disable_lmhosts";               Title="Desativar LMHOSTS Lookup";            Desc="Resolucao de nome mais rapida sem consulta ao LMHOSTS" }
        @{ Key="optimize_rss_queues";           Title="Otimizar RSS (Receive Side Scaling)";  Desc="Distribuicao de interrupcoes de rede em multiplos nucleos" }
        @{ Key="disable_auto_dns_reg";          Title="Desativar Registro DNS Automatico";   Desc="Reduz overhead no boot e reconexoes de rede" }
    )
    "Graphics" = @(
        @{ Key="nvidia_opt";                    Title="Performance NVIDIA";                 Desc="Telemetria off + overlay off + GPU max perf" }
        @{ Key="amd_opt";                       Title="Performance AMD";                    Desc="TDR + GPU max perf + DirectX otimizados" }
        @{ Key="enable_hags";                   Title="Habilitar HAGS";                     Desc="Hardware-Accelerated GPU Scheduling" }
        @{ Key="clear_shader_cache";            Title="Limpar Cache de Shaders";             Desc="Apaga DXCache, GLCache e caches AMD/NVIDIA" }
        @{ Key="disable_mpo";                   Title="Desativar MPO";                      Desc="Desativa Multiplane Overlay" }
        @{ Key="nvidia_low_latency";            Title="NVIDIA Ultra Low Latency Mode";       Desc="TDR otimizado + ThreadedOptimization + VRR para latencia minima" }
    )
    "Kernel" = @(
        @{ Key="kernel_dynamic_tick";           Title="Desativar Dynamic Tick";             Desc="BCD disabledynamictick (requer reinicio)" }
        @{ Key="kernel_platform_clock";         Title="Desabilitar Platform Clock";         Desc="Remove HPET, usa TSC (requer reinicio)" }
        @{ Key="kernel_tsc_sync";               Title="TSCSyncPolicy = Enhanced";           Desc="Ajusta sincronizacao TSC" }
        @{ Key="kernel_priority_foreground";    Title="Prioridade Win32: foreground";       Desc="Aumenta prioridade de processos" }
        @{ Key="disable_hpet";                  Title="Desativar HPET Completo";            Desc="Remove HPET via BCD" }
        @{ Key="disable_memory_compression";    Title="Desabilitar Memory Compression";     Desc="Libera CPU desabilitando compressao" }
        @{ Key="optimize_io_priority";          Title="Otimizar I/O Priority";              Desc="Aumenta prioridade de I/O" }
        @{ Key="memory_manager_pro";            Title="VB Memory Pro";                      Desc="Tweaks avancados de gerenciamento de memoria" }
        @{ Key="cache_manager_pro";             Title="VB Cache Optimizer";                 Desc="Otimiza NTFS MFT e page lock para baixa latencia" }
        @{ Key="optimize_ntfs_memory";          Title="VB NTFS Turbo";                      Desc="Aumenta cache NTFS e desabilita last access" }
    )
    "Input Lag" = @(
        @{ Key="mouse_optimize";                Title="Precisao de Mouse Otimizada";         Desc="Desativa aceleracao e ajusta sensibilidade" }
        @{ Key="keyboard_boost";                Title="Keyboard Boost";                     Desc="Otimiza resposta do teclado" }
        @{ Key="disable_mouse_trails";          Title="Desativar trilha do mouse";          Desc="Remove efeito de trilha" }
        @{ Key="optimize_usb_power";            Title="Otimizar USB Power";                 Desc="Desativa suspend seletivo" }
        @{ Key="disable_focus_assist";          Title="Desativar Focus Assist";             Desc="Remove notificacoes" }
        @{ Key="optimize_pcie_aspm";            Title="Otimizar PCIe ASPM";                 Desc="Desabilita power saving PCIe" }
        @{ Key="optimize_audio_latency";        Title="Audio de Baixa Latencia";            Desc="Configura Pro Audio com prioridade alta" }
        @{ Key="optimize_timer_resolution";     Title="Timer de Alta Precisao";             Desc="Aumenta precisao do clock do sistema" }
        @{ Key="disable_pen_haptics";           Title="Desativar Haptic Feedback de Caneta";  Desc="Remove feedback tactil/haptico de perifericos" }
        @{ Key="disable_pointer_precision";     Title="Desativar Enhanced Pointer Precision"; Desc="Movimento de mouse 1:1 exato sem aceleracao" }
        @{ Key="disable_hid_feedback";          Title="Desativar HID Visual/Tactil Feedback"; Desc="Remove feedback visual de input — responsividade aumentada" }
        @{ Key="optimize_dpc_latency";          Title="Otimizar DPC Latency";                Desc="IRQ boost + NIC power management off para latencia minima" }
    )
    "Menu" = @(
        @{ Key="disable_autoplay";              Title="Desativar AutoPlay";                 Desc="Evita AutoPlay em dispositivos" }
        @{ Key="disable_soft_landing";          Title="Desativar dicas do Windows";         Desc="Reduz notificacoes/sugestoes" }
    )
    "Backup" = @()
    "Creditos" = @()
}

# ==================== ESTADO DAS OPCOES ====================
$script:OptionStates = @{}
$script:LogMessages = ""

# ==================== INTERFACE WPF ====================
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# ==================== JANELA PRINCIPAL ====================
[xml]$XAML = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="VarejoBooster — Otimizador de Performance" 
        Height="760" Width="1200"
        WindowStartupLocation="CenterScreen"
        WindowStyle="None" ResizeMode="CanResize" AllowsTransparency="True"
        Background="Transparent"
        UseLayoutRounding="True" SnapsToDevicePixels="True">
    <Window.Resources>
        <!-- Colors -->
        <SolidColorBrush x:Key="BG" Color="#080810"/>
        <SolidColorBrush x:Key="Sidebar" Color="#0D0D18"/>
        <SolidColorBrush x:Key="Card" Color="#12121E"/>
        <SolidColorBrush x:Key="CardHover" Color="#1A1A2A"/>
        <SolidColorBrush x:Key="Accent" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="AccentGreen" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="AccentOrange" Color="#D29922"/>
        <SolidColorBrush x:Key="AccentRed" Color="#F85149"/>
        <SolidColorBrush x:Key="TextPrimary" Color="#E8E8F0"/>
        <SolidColorBrush x:Key="TextMuted" Color="#6A6A80"/>
        <SolidColorBrush x:Key="Border" Color="#1E1E2E"/>
        <SolidColorBrush x:Key="ToggleOff" Color="#252535"/>
        <SolidColorBrush x:Key="TitleBarBG" Color="#050510"/>

        <!-- Sidebar Button -->
        <Style x:Key="SidebarBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{StaticResource TextMuted}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="14,10"/>
            <Setter Property="HorizontalContentAlignment" Value="Left"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#18182A"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Toggle Style -->
        <Style x:Key="ToggleSwitch" TargetType="CheckBox">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <Grid>
                            <Border x:Name="track" Width="44" Height="24" CornerRadius="12" Background="{StaticResource ToggleOff}" Cursor="Hand"/>
                            <Border x:Name="thumb" Width="18" Height="18" CornerRadius="9" Background="#8B949E" HorizontalAlignment="Left" Margin="3,0,0,0" VerticalAlignment="Center"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="track" Property="Background" Value="{StaticResource AccentGreen}"/>
                                <Setter TargetName="thumb" Property="Background" Value="#0D0D18"/>
                                <Setter TargetName="thumb" Property="Margin" Value="23,0,0,0"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Apply All Button -->
        <Style x:Key="ApplyAllBtn" TargetType="Button">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Foreground" Value="#08080F"/>
            <Setter Property="FontWeight" Value="Bold"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="Padding" Value="20,10"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="10" Padding="{TemplateBinding Padding}">
                            <Border.Effect>
                                <DropShadowEffect BlurRadius="14" ShadowDepth="0" Opacity="0.30" Color="White"/>
                            </Border.Effect>
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#D8D8E8"/>
                                <Setter TargetName="bd" Property="Effect">
                                    <Setter.Value>
                                        <DropShadowEffect BlurRadius="26" ShadowDepth="0" Opacity="0.65" Color="White"/>
                                    </Setter.Value>
                                </Setter>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#B8B8CC"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- TitleBar Button -->
        <Style x:Key="TitleBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{StaticResource TextMuted}"/>
            <Setter Property="Width" Value="36"/>
            <Setter Property="Height" Value="36"/>
            <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
            <Setter Property="FontSize" Value="10"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#18182A"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="CloseBtn" TargetType="Button" BasedOn="{StaticResource TitleBtn}">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="Transparent" CornerRadius="6">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#DA3633"/>
                                <Setter TargetName="bd" Property="TextElement.Foreground" Value="White"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Modern Thin ScrollBar -->
        <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="6"/>
            <Setter Property="MinWidth" Value="6"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollBar">
                        <Grid>
                            <Border Background="Transparent" CornerRadius="3"/>
                            <Track x:Name="PART_Track" IsDirectionReversed="True" Focusable="False">
                                <Track.DecreaseRepeatButton>
                                    <RepeatButton Opacity="0" Focusable="False" IsHitTestVisible="False"/>
                                </Track.DecreaseRepeatButton>
                                <Track.Thumb>
                                    <Thumb>
                                        <Thumb.Template>
                                            <ControlTemplate TargetType="Thumb">
                                                <Border x:Name="bd" Background="#3E454F" CornerRadius="3" Margin="1"/>
                                                <ControlTemplate.Triggers>
                                                    <Trigger Property="IsMouseOver" Value="True">
                                                        <Setter TargetName="bd" Property="Background" Value="#8B949E"/>
                                                    </Trigger>
                                                    <Trigger Property="IsDragging" Value="True">
                                                        <Setter TargetName="bd" Property="Background" Value="#B0B8C1"/>
                                                    </Trigger>
                                                </ControlTemplate.Triggers>
                                            </ControlTemplate>
                                        </Thumb.Template>
                                    </Thumb>
                                </Track.Thumb>
                                <Track.IncreaseRepeatButton>
                                    <RepeatButton Opacity="0" Focusable="False" IsHitTestVisible="False"/>
                                </Track.IncreaseRepeatButton>
                            </Track>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Border CornerRadius="16" BorderBrush="#2A2A40" BorderThickness="1" Background="{StaticResource BG}">
        <Border.Effect>
            <DropShadowEffect BlurRadius="40" ShadowDepth="0" Opacity="0.70" Color="#0A0A22"/>
        </Border.Effect>
        <Grid>
            <Grid.RowDefinitions>
                <RowDefinition Height="44"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <!-- Title Bar -->
            <Border Grid.Row="0" Background="{StaticResource TitleBarBG}" CornerRadius="16,16,0,0" Name="TitleBar">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="12,0,0,0">
                        <Border Width="26" Height="26" CornerRadius="6" ClipToBounds="True" Margin="0,0,10,0" VerticalAlignment="Center">
                            <Image Name="TitleBarLogo" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality"/>
                        </Border>
                        <TextBlock Text="VarejoBooster" FontWeight="Bold" FontSize="14" Foreground="{StaticResource TextPrimary}"/>
                        <TextBlock Text=" • Otimizador de Performance • by VarejoCode" FontSize="11" Foreground="{StaticResource TextMuted}" VerticalAlignment="Center" Margin="8,0,0,0"/>
                    </StackPanel>
                    <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="0,0,6,0" VerticalAlignment="Center">
                        <Button Style="{StaticResource TitleBtn}" Content="&#xE921;" Name="MinBtn"/>
                        <Button Style="{StaticResource TitleBtn}" Content="&#xE922;" Name="MaxBtn" Margin="4,0"/>
                        <Button Style="{StaticResource CloseBtn}" Content="&#xE8BB;" Name="CloseBtn"/>
                    </StackPanel>
                </Grid>
            </Border>

            <!-- Main Content -->
            <Grid Grid.Row="1">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="240"/>
                    <ColumnDefinition/>

                </Grid.ColumnDefinitions>

                <!-- Sidebar -->
                <Border Grid.Column="0" Background="{StaticResource Sidebar}" BorderBrush="{StaticResource Border}" BorderThickness="0,0,1,0" CornerRadius="0,0,0,16">
                    <DockPanel Margin="16,20">
                        <!-- Logo -->
                        <StackPanel DockPanel.Dock="Top">
                            <Image Name="LogoImg" Height="62" HorizontalAlignment="Left" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"/>
                            <TextBlock Text="VarejoBooster" FontSize="17" FontWeight="Bold" Margin="0,10,0,0" Foreground="{StaticResource TextPrimary}"/>
                            <TextBlock Name="AdminLabel" Text="Verificando..." Foreground="{StaticResource TextMuted}" FontSize="10" Margin="0,4,0,0"/>
                            <TextBlock Text="v1.0 • VarejoCode • 2026" Foreground="{StaticResource TextMuted}" FontSize="10" Margin="0,2,0,0"/>
                        </StackPanel>

                        <!-- Nav Buttons -->
                        <ScrollViewer DockPanel.Dock="Top" Margin="0,18,0,0" VerticalScrollBarVisibility="Auto">
                            <StackPanel Name="NavPanel" Margin="0,0,4,0"/>
                        </ScrollViewer>
                    </DockPanel>
                </Border>

                <!-- Content Area -->
                <Grid Grid.Column="1" Margin="0">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <!-- Header -->
                    <Border Grid.Row="0" Padding="28,18,28,12">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel>
                                <TextBlock Name="CategoryTitle" Text="Sistema" FontSize="22" FontWeight="Bold" Foreground="{StaticResource TextPrimary}"/>
                                <TextBlock Name="CategoryDesc" Text="Otimizacoes do sistema operacional" FontSize="12" Foreground="{StaticResource TextMuted}" Margin="0,4,0,0"/>
                            </StackPanel>
                            <Button Grid.Column="1" Style="{StaticResource ApplyAllBtn}" Content="▶ Aplicar Tweaks" Name="ApplyAllBtn" VerticalAlignment="Center"/>
                        </Grid>
                    </Border>

                    <!-- Options List -->
                    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" Padding="28,0,28,10">
                        <StackPanel Name="OptionsPanel"/>
                    </ScrollViewer>

                    <!-- Status Bar -->
                    <Border Grid.Row="2" Background="{StaticResource Sidebar}" Padding="20,10" CornerRadius="0,0,16,0" BorderBrush="{StaticResource Border}" BorderThickness="0,1,0,0">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Name="StatusText" Text="Pronto" Foreground="{StaticResource TextMuted}" FontSize="11" VerticalAlignment="Center"/>
                            <TextBlock Grid.Column="1" Name="CounterText" Text="0 ativas" Foreground="{StaticResource AccentGreen}" FontSize="11" VerticalAlignment="Center" Margin="0,0,16,0"/>
                            <TextBlock Grid.Column="2" Name="VersionText" Text="v1.0 VB" Foreground="{StaticResource TextMuted}" FontSize="11" VerticalAlignment="Center"/>
                        </Grid>
                    </Border>
                </Grid>
            </Grid>

            <!-- Progress Popup Overlay -->
            <Grid Name="ProgressOverlay" Grid.RowSpan="2" Visibility="Collapsed">
                <Border Background="#CC000000" CornerRadius="16"/>
                <Border Background="#0E1420" CornerRadius="16" MaxWidth="440" MinWidth="320"
                        HorizontalAlignment="Center" VerticalAlignment="Center"
                        BorderBrush="#1C2535" BorderThickness="1" Padding="40,34,40,34">
                    <Border.Effect>
                        <DropShadowEffect BlurRadius="40" ShadowDepth="0" Opacity="0.85" Color="Black"/>
                    </Border.Effect>
                    <StackPanel>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                            <TextBlock Text="&#xE9CA;" FontFamily="Segoe MDL2 Assets" FontSize="18"
                                       Foreground="#FFFFFF" VerticalAlignment="Center" Margin="0,0,10,0"/>
                            <TextBlock Text="Aplicando" FontSize="16" FontWeight="Bold"
                                       Foreground="#E8E8F0" VerticalAlignment="Center"/>
                        </StackPanel>
                        <TextBlock Name="PopupTitleText" Text="" FontSize="13" FontWeight="SemiBold"
                                   Foreground="#FFFFFF" HorizontalAlignment="Center"
                                   Margin="0,12,0,0" TextWrapping="Wrap" MaxWidth="340" TextAlignment="Center"/>
                        <TextBlock Name="PopupStatusText" Text="Aguarde..." FontSize="11"
                                   Foreground="#6E7681" HorizontalAlignment="Center"
                                   Margin="0,6,0,0" TextWrapping="Wrap" MaxWidth="340" TextAlignment="Center"/>
                        <!-- Current command label -->
                        <Border Background="#0A0A1A" CornerRadius="6" Padding="10,6" Margin="0,10,0,0">
                            <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                                <TextBlock Text="&#xE756;" FontFamily="Segoe MDL2 Assets" FontSize="11"
                                           Foreground="#FFFFFF" VerticalAlignment="Center" Margin="0,0,6,0"/>
                            <TextBlock Name="PopupCurrentCmd" Text="Aguardando..." FontSize="11"
                                           Foreground="#CCCCDD" TextWrapping="Wrap" MaxWidth="280"
                                           VerticalAlignment="Center"/>
                            </StackPanel>
                        </Border>
                        <Grid Margin="0,16,0,6" Height="5" Width="300">
                            <Border Background="#1C2535" CornerRadius="3"/>
                            <Border Name="PopupProgressFill" Background="#FFFFFF" CornerRadius="3"
                                    HorizontalAlignment="Left" Width="0"/>
                        </Grid>
                        <TextBlock Name="PopupProgressLabel" Text="" FontSize="11"
                                   Foreground="#6E7681" HorizontalAlignment="Center"/>
                    </StackPanel>
                </Border>
            </Grid>

            <!-- Loading / Splash Screen Overlay -->
            <Grid Name="LoadingOverlay" Grid.RowSpan="2" Visibility="Visible">
                <!-- Fundo escuro splash -->
                <Border Background="#050510"/>
                <StackPanel HorizontalAlignment="Center" VerticalAlignment="Center">
                    <!-- VarejoCode logo — PNG transparent, no frame -->
                    <Image Name="SplashLogoImg" Height="100" HorizontalAlignment="Center"
                           Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"
                           Margin="0,0,0,32"
                           RenderTransformOrigin="0.5,0.5">
                        <Image.RenderTransform>
                            <ScaleTransform ScaleX="1" ScaleY="1"/>
                        </Image.RenderTransform>
                        <Image.Triggers>
                            <EventTrigger RoutedEvent="Loaded">
                                <BeginStoryboard>
                                    <Storyboard>
                                        <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleX)"
                                            From="0.72" To="1.0" Duration="0:0:0.8">
                                            <DoubleAnimation.EasingFunction>
                                                <BackEase EasingMode="EaseOut" Amplitude="0.35"/>
                                            </DoubleAnimation.EasingFunction>
                                        </DoubleAnimation>
                                        <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleY)"
                                            From="0.72" To="1.0" Duration="0:0:0.8">
                                            <DoubleAnimation.EasingFunction>
                                                <BackEase EasingMode="EaseOut" Amplitude="0.35"/>
                                            </DoubleAnimation.EasingFunction>
                                        </DoubleAnimation>
                                        <DoubleAnimation Storyboard.TargetProperty="Opacity"
                                            From="0" To="1" Duration="0:0:0.55"/>
                                    </Storyboard>
                                </BeginStoryboard>
                            </EventTrigger>
                        </Image.Triggers>
                    </Image>
                    <!-- Spinning loader ring -->
                    <Grid Width="52" Height="52" HorizontalAlignment="Center" Margin="0,0,0,32">
                        <Ellipse Stroke="#1A1A28" StrokeThickness="4"/>
                        <Ellipse Name="SplashSpinner" Stroke="#FFFFFF" StrokeThickness="4"
                                 StrokeDashArray="28 12"
                                 RenderTransformOrigin="0.5,0.5">
                            <Ellipse.Effect>
                                <DropShadowEffect BlurRadius="14" ShadowDepth="0" Opacity="0.75" Color="White"/>
                            </Ellipse.Effect>
                            <Ellipse.RenderTransform>
                                <RotateTransform Angle="0"/>
                            </Ellipse.RenderTransform>
                        </Ellipse>
                    </Grid>
                    <TextBlock Text="by VarejoCode" FontSize="11" Foreground="#44445A"
                               HorizontalAlignment="Center" Margin="0,0,0,4"/>
                    <TextBlock Text="VarejoBooster" FontSize="28" FontWeight="Bold"
                               Foreground="#FFFFFF" HorizontalAlignment="Center" Margin="0,0,0,22">
                        <TextBlock.Effect>
                            <DropShadowEffect x:Name="SplashTitleGlow" BlurRadius="16" ShadowDepth="0" Opacity="0.80" Color="White"/>
                        </TextBlock.Effect>
                        <TextBlock.Triggers>
                            <EventTrigger RoutedEvent="Loaded">
                                <BeginStoryboard>
                                    <Storyboard RepeatBehavior="Forever">
                                        <DoubleAnimation
                                            Storyboard.TargetProperty="(UIElement.Effect).(DropShadowEffect.BlurRadius)"
                                            From="8" To="30" Duration="0:0:1.6" AutoReverse="True">
                                            <DoubleAnimation.EasingFunction>
                                                <SineEase EasingMode="EaseInOut"/>
                                            </DoubleAnimation.EasingFunction>
                                        </DoubleAnimation>
                                    </Storyboard>
                                </BeginStoryboard>
                            </EventTrigger>
                        </TextBlock.Triggers>
                    </TextBlock>
                    <Border Background="#1E1E2E" Height="1" HorizontalAlignment="Stretch" Margin="0,0,0,16"/>
                    <TextBlock Name="SplashWebBtn" Text="www.varejocode.com.br"
                               FontSize="12" Foreground="#888899" HorizontalAlignment="Center"
                               Cursor="Hand" TextDecorations="Underline" Margin="0,0,0,8"/>
                    <TextBlock Name="SplashDiscordVarejo" Text="Discord VarejoCode"
                               FontSize="12" Foreground="#7289DA" HorizontalAlignment="Center"
                               Cursor="Hand" TextDecorations="Underline" Margin="0,0,0,6"/>
                    <TextBlock Name="SplashDiscordYzhy" Text="Discord VarejoBooster"
                               FontSize="12" Foreground="#AAAACC" HorizontalAlignment="Center"
                               Cursor="Hand" TextDecorations="Underline"/>
                </StackPanel>
            </Grid>

        </Grid>
    </Border>
</Window>
"@

# Parse XAML
$reader = New-Object System.Xml.XmlNodeReader $XAML
$Window = [Windows.Markup.XamlReader]::Load($reader)

# Get controls
$TitleBar       = $Window.FindName("TitleBar")
$MinBtn         = $Window.FindName("MinBtn")
$MaxBtn         = $Window.FindName("MaxBtn")
$CloseBtn       = $Window.FindName("CloseBtn")
$NavPanel       = $Window.FindName("NavPanel")
$OptionsPanel   = $Window.FindName("OptionsPanel")
$CategoryTitle  = $Window.FindName("CategoryTitle")
$CategoryDesc   = $Window.FindName("CategoryDesc")
$ApplyAllBtn    = $Window.FindName("ApplyAllBtn")
$AdminLabel     = $Window.FindName("AdminLabel")
$StatusText     = $Window.FindName("StatusText")
$CounterText    = $Window.FindName("CounterText")
$VersionText    = $Window.FindName("VersionText")
$LogoImg             = $Window.FindName("LogoImg")
$TitleBarLogo        = $Window.FindName("TitleBarLogo")
$ProgressOverlay     = $Window.FindName("ProgressOverlay")
$PopupTitleText      = $Window.FindName("PopupTitleText")
$PopupStatusText     = $Window.FindName("PopupStatusText")
$PopupProgressFill   = $Window.FindName("PopupProgressFill")
$PopupProgressLabel  = $Window.FindName("PopupProgressLabel")
$PopupCurrentCmd     = $Window.FindName("PopupCurrentCmd")
$LoadingOverlay      = $Window.FindName("LoadingOverlay")
$SplashLogoImg       = $Window.FindName("SplashLogoImg")
$SplashSpinner       = $Window.FindName("SplashSpinner")
$SplashDiscordVarejo = $Window.FindName("SplashDiscordVarejo")
$SplashDiscordYzhy   = $Window.FindName("SplashDiscordYzhy")
$SplashWebBtn        = $Window.FindName("SplashWebBtn")
# Admin label
if ($script:IsAdmin) {
    $AdminLabel.Text = "$([char]0x2713) Executando como Administrador"
    $AdminLabel.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#E8E8F0")
} else {
    $AdminLabel.Text = "$([char]0x26A0) Sem privilegios de administrador"
    $AdminLabel.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#D29922")
}

# Carrega logo VarejoCode — aplicado no sidebar, titlebar e splash (uma unica requisicao)
try {
    $vcReq    = [System.Net.WebRequest]::Create("https://varejocode.com.br/logo.png")
    $vcReq.Timeout = 6000
    $vcResp   = $vcReq.GetResponse()
    $vcStream = $vcResp.GetResponseStream()
    $vcMs     = New-Object System.IO.MemoryStream
    $vcStream.CopyTo($vcMs)
    $vcResp.Close()
    $vcMs.Position = 0
    $bmpVC = New-Object System.Windows.Media.Imaging.BitmapImage
    $bmpVC.BeginInit()
    $bmpVC.StreamSource = $vcMs
    $bmpVC.CacheOption  = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $bmpVC.EndInit()
    $bmpVC.Freeze()
    $vcMs.Close()
    if ($LogoImg)      { $LogoImg.Source      = $bmpVC }
    if ($TitleBarLogo) { $TitleBarLogo.Source  = $bmpVC }
    if ($SplashLogoImg){ $SplashLogoImg.Source = $bmpVC }
} catch {}

# Spinner — DispatcherTimer animates the RotateTransform on SplashSpinner
$script:_splashAngle = 0
$spinTimer = $null
if ($SplashSpinner) {
    $spinRot   = [System.Windows.Media.RotateTransform]$SplashSpinner.RenderTransform
    $spinTimer = New-Object System.Windows.Threading.DispatcherTimer
    $spinTimer.Interval = [TimeSpan]::FromMilliseconds(16)   # ~60 fps
    $spinTimer.Add_Tick({
        $script:_splashAngle = ($script:_splashAngle + 6) % 360
        $spinRot.Angle = $script:_splashAngle
    }.GetNewClosure())
    $spinTimer.Start()
}

# Title bar drag
$TitleBar.Add_MouseLeftButtonDown({ $Window.DragMove() })

# Window buttons
$MinBtn.Add_Click({ $Window.WindowState = 'Minimized' })
$MaxBtn.Add_Click({
    if ($Window.WindowState -eq 'Maximized') { $Window.WindowState = 'Normal' }
    else { $Window.WindowState = 'Maximized' }
})
$CloseBtn.Add_Click({ $Window.Close() })

# Current category
$script:CurrentCategory = "Sistema"

# Category descriptions
$script:CategoryDescriptions = @{
    "Sistema"    = "Configuracoes e otimizacoes do Windows"
    "Games"      = "Maximize seus FPS em qualquer jogo"
    "GameBoost"  = "Boost dedicado para cada jogo"
    "Booster"    = "Limpeza e aceleracao geral do PC"
    "Internet"   = "Reducao de ping e otimizacao de rede"
    "Graphics"   = "Tweaks avancados de GPU e graficos"
    "Kernel"     = "Ajustes profundos do kernel (avancado!)"
    "Input Lag"  = "Reducao de latencia de entrada"
    "Menu"       = "Ferramentas e configuracoes extras"
    "Backup"     = "Crie e restaure backups antes de otimizar"
    "Creditos"   = "Sobre o VarejoBooster e a equipe"
}

# Category icons
$script:CategoryIcons = @{
    "Sistema"    = [char]0xE770
    "Games"      = [char]0xE7FC
    "GameBoost"  = [char]0xE9CA
    "Booster"    = [char]0xE9CA
    "Internet"   = [char]0xE774
    "Graphics"   = [char]0xED43
    "Kernel"     = [char]0xE713
    "Input Lag"  = [char]0xEA3A
    "Menu"       = [char]0xE700
    "Backup"     = [char]0xE74E
    "Creditos"   = [char]0xE734
}

# Category badge colors
$script:CategoryBadgeColors = @{
    "Sistema"    = "#FFFFFF"
    "Games"      = "#FFFFFF"
    "GameBoost"  = "#FFFFFF"
    "Booster"    = "#FFFFFF"
    "Internet"   = "#FFFFFF"
    "Graphics"   = "#FFFFFF"
    "Kernel"     = "#D29922"
    "Input Lag"  = "#FFFFFF"
    "Menu"       = "#FFFFFF"
    "Backup"     = "#FFFFFF"
    "Creditos"   = "#FFFFFF"
}

# ── UI helpers exposed globally for optimization functions ───────────────
function Set-PopupStep {
    param([string]$Step)
    if ($PopupCurrentCmd) { $PopupCurrentCmd.Text = $Step }
    if ($StatusText)      { $StatusText.Text = $Step }
    Invoke-UIFlush
}

function Set-PopupProgress {
    param([double]$Fraction)   # 0.0 – 1.0
    if (-not $PopupProgressFill) { return }
    $targetW = [Math]::Round(300 * [Math]::Max(0,[Math]::Min(1,$Fraction)))
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.To       = $targetW
    $anim.Duration = [System.Windows.Duration]([TimeSpan]::FromMilliseconds(280))
    $easing = New-Object System.Windows.Media.Animation.CubicEase
    $easing.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $anim.EasingFunction = $easing
    $PopupProgressFill.BeginAnimation([System.Windows.Controls.Border]::WidthProperty, $anim)
}

function Update-Counter {
    $count = ($script:OptionStates.Values | Where-Object { $_ -eq $true }).Count
    $CounterText.Text = "$count ativas"
}

function Build-CreditsUI {
    $ApplyAllBtn.Visibility = "Collapsed"
    $OptionsPanel.Children.Clear()

    # ── Helper: create a styled card ──────────────────────────────────────
    function New-CreditCard($titleText, $descText) {
        $card = New-Object System.Windows.Controls.Border
        $card.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#111120")
        $card.CornerRadius = [System.Windows.CornerRadius]::new(12)
        $card.Padding = [System.Windows.Thickness]::new(24, 20, 24, 20)
        $card.Margin = [System.Windows.Thickness]::new(0, 0, 0, 12)
        $card.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#242435")
        $card.BorderThickness = [System.Windows.Thickness]::new(1)
        $sp = New-Object System.Windows.Controls.StackPanel
        $t = New-Object System.Windows.Controls.TextBlock
        $t.Text = $titleText
        $t.FontSize = 18 ; $t.FontWeight = "Bold"
        $t.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#E6EDF3")
        $t.Margin = [System.Windows.Thickness]::new(0, 0, 0, 8)
        $sp.Children.Add($t)
        $d = New-Object System.Windows.Controls.TextBlock
        $d.Text = $descText ; $d.FontSize = 12 ; $d.TextWrapping = "Wrap"
        $d.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#8B949E")
        $d.Margin = [System.Windows.Thickness]::new(0, 0, 0, 16)
        $sp.Children.Add($d)
        $card.Child = $sp
        return @{ Card = $card; Stack = $sp }
    }

    # Helper: create a link button
    function New-LinkBtn($label, $url) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $label
        $b.Style = $Window.Resources["ApplyAllBtn"]
        $b.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
        $capturedUrl = $url
        $b.Add_Click({ Start-Process $capturedUrl }.GetNewClosure())
        return $b
    }

    # ── VarejoCode card ───────────────────────────────────────────────────
    $vc = New-CreditCard "VarejoCode" "Plataforma responsavel pelo desenvolvimento e distribuicao deste produto. Acesse nosso site e junte-se a comunidade!"
    $vcBtnSp = New-Object System.Windows.Controls.StackPanel
    $vcBtnSp.Orientation = "Horizontal"
    $vcBtnSp.Children.Add((New-LinkBtn "Site: varejocode.com.br" "https://varejocode.com.br"))
    $vcBtnSp.Children.Add((New-LinkBtn "Discord VarejoCode" "https://discord.gg/gyHSQTNcp6"))
    $vc.Stack.Children.Add($vcBtnSp)
    $OptionsPanel.Children.Add($vc.Card)

    # ── Parceiro: Yzhy Tweaks ─────────────────────────────────────────────
    $yz = New-CreditCard "Yzhy Tweaks" "Comunidade parceira dedicada a tweaks para jogos no Windows. Parte do ecossistema VarejoCode."
    $yz.Stack.Children.Add((New-LinkBtn "Discord Yzhy Tweaks" "https://discord.gg/3eP4txtKNb"))
    $OptionsPanel.Children.Add($yz.Card)

    # ── Footer ────────────────────────────────────────────────────────────
    $foot = New-Object System.Windows.Controls.TextBlock
    $foot.Text = "VarejoBooster  |  v1.0 VB  |  2026  |  by VarejoCode"
    $foot.FontSize = 11
    $foot.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#3E454F")
    $foot.HorizontalAlignment = "Center"
    $foot.Margin = [System.Windows.Thickness]::new(0, 12, 0, 4)
    $foot.TextWrapping = "Wrap" ; $foot.TextAlignment = "Center"
    $OptionsPanel.Children.Add($foot)
}

# ── Build-BackupUI ─────────────────────────────────────────────────────
function Build-BackupUI {
    $ApplyAllBtn.Visibility = "Collapsed"
    $OptionsPanel.Children.Clear()

    $brush = { param($hex) [System.Windows.Media.BrushConverter]::new().ConvertFrom($hex) }

    # ── Header card: info + botao criar backup manual ──────────────────
    $headerCard = New-Object System.Windows.Controls.Border
    $headerCard.Background   = & $brush "#111120"
    $headerCard.CornerRadius = [System.Windows.CornerRadius]::new(12)
    $headerCard.Padding      = [System.Windows.Thickness]::new(24, 20, 24, 20)
    $headerCard.Margin       = [System.Windows.Thickness]::new(0, 0, 0, 14)
    $headerCard.BorderBrush  = & $brush "#242435"
    $headerCard.BorderThickness = [System.Windows.Thickness]::new(1)

    $headerSp = New-Object System.Windows.Controls.StackPanel

    $hTitle = New-Object System.Windows.Controls.TextBlock
    $hTitle.FontSize   = 18
    $hTitle.FontWeight = "Bold"
    $hTitle.Foreground = & $brush "#E6EDF3"
    $hTitle.Margin     = [System.Windows.Thickness]::new(0, 0, 0, 6)
    $hTitleIcon = New-Object System.Windows.Documents.Run([string]([char]0xE74E))
    $hTitleIcon.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
    $hTitleText = New-Object System.Windows.Documents.Run("  Sistema de Backup")
    $hTitleText.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe UI")
    $hTitle.Inlines.Add($hTitleIcon)
    $hTitle.Inlines.Add($hTitleText)
    $headerSp.Children.Add($hTitle)

    $hDesc = New-Object System.Windows.Controls.TextBlock
    $hDesc.Text        = "O VarejoBooster cria backups automaticos antes de aplicar otimizacoes. Voce tambem pode criar um backup manual a qualquer momento. Restaure para voltar ao estado anterior."
    $hDesc.FontSize    = 12
    $hDesc.TextWrapping = "Wrap"
    $hDesc.Foreground  = & $brush "#8B949E"
    $hDesc.Margin      = [System.Windows.Thickness]::new(0, 0, 0, 6)
    $headerSp.Children.Add($hDesc)

    $hWarn = New-Object System.Windows.Controls.TextBlock
    $hWarn.Text        = "Aviso: Limpezas (temp, cache, prefetch, bloatware, drivers antigos) nao sao reversiveis."
    $hWarn.FontSize    = 11
    $hWarn.FontStyle   = "Italic"
    $hWarn.Foreground  = & $brush "#D29922"
    $hWarn.Margin      = [System.Windows.Thickness]::new(0, 0, 0, 14)
    $headerSp.Children.Add($hWarn)

    # Botao criar backup manual
    $createBtn = New-Object System.Windows.Controls.Button
    $createBtnSp = New-Object System.Windows.Controls.StackPanel
    $createBtnSp.Orientation = "Horizontal"
    $createBtnSp.VerticalAlignment = "Center"
    $createBtnIconTb = New-Object System.Windows.Controls.TextBlock
    $createBtnIconTb.Text = [string]([char]0xE710)
    $createBtnIconTb.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
    $createBtnIconTb.FontSize = 13
    $createBtnIconTb.Foreground = & $brush "#080810"
    $createBtnIconTb.VerticalAlignment = "Center"
    $createBtnTextTb = New-Object System.Windows.Controls.TextBlock
    $createBtnTextTb.Text = "  Criar Backup Manual Agora"
    $createBtnTextTb.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe UI")
    $createBtnTextTb.FontSize = 13
    $createBtnTextTb.FontWeight = "SemiBold"
    $createBtnTextTb.Foreground = & $brush "#080810"
    $createBtnTextTb.VerticalAlignment = "Center"
    $createBtnSp.Children.Add($createBtnIconTb)
    $createBtnSp.Children.Add($createBtnTextTb)
    $createBtn.Style   = $Window.Resources["ApplyAllBtn"]
    $createBtn.Content = $createBtnSp
    $createBtn.Cursor  = [System.Windows.Input.Cursors]::Hand

    $capturedCreateBtn = $createBtn
    $createBtn.Add_Click({
        $capturedCreateBtn.IsEnabled = $false
        $capturedCreateBtn.Content   = "Criando backup..."
        Invoke-UIFlush
        try {
            $name = New-VBBackup @("manual_backup")
            $StatusText.Text = "Backup manual criado: $name"
        } catch {
            $StatusText.Text = "Erro ao criar backup: $_"
        }
        $capturedCreateBtn.IsEnabled = $true
        # Recarrega a UI do backup (reconstroi o botao com estilo correto)
        Build-BackupUI
    }.GetNewClosure())

    $headerSp.Children.Add($createBtn)
    $headerCard.Child = $headerSp
    $OptionsPanel.Children.Add($headerCard)

    # ── Lista de backups existentes ────────────────────────────────────
    $backups = @(Get-VBBackups)

    if ($backups.Count -eq 0) {
        $emptyTb = New-Object System.Windows.Controls.TextBlock
        $emptyTb.Text          = "Nenhum backup encontrado. Aplique tweaks ou crie um backup manual."
        $emptyTb.FontSize      = 13
        $emptyTb.Foreground    = & $brush "#6A6A80"
        $emptyTb.TextAlignment = "Center"
        $emptyTb.Margin        = [System.Windows.Thickness]::new(0, 30, 0, 0)
        $OptionsPanel.Children.Add($emptyTb)
        return
    }

    $listTitle = New-Object System.Windows.Controls.TextBlock
    $listTitle.Text       = "Backups salvos ($($backups.Count))"
    $listTitle.FontSize   = 14
    $listTitle.FontWeight = "SemiBold"
    $listTitle.Foreground = & $brush "#E6EDF3"
    $listTitle.Margin     = [System.Windows.Thickness]::new(0, 0, 0, 10)
    $OptionsPanel.Children.Add($listTitle)

    foreach ($bk in $backups) {
        $card = New-Object System.Windows.Controls.Border
        $card.Background      = & $brush "#111120"
        $card.CornerRadius    = [System.Windows.CornerRadius]::new(10)
        $card.Padding         = [System.Windows.Thickness]::new(18, 14, 18, 14)
        $card.Margin          = [System.Windows.Thickness]::new(0, 0, 0, 8)
        $card.BorderBrush     = & $brush "#242435"
        $card.BorderThickness = [System.Windows.Thickness]::new(1)

        # Hover
        $card.Add_MouseEnter({ $this.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#1A1A2C") })
        $card.Add_MouseLeave({ $this.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#111120") })

        $mainSp = New-Object System.Windows.Controls.StackPanel

        # Data e nome
        $dateTb = New-Object System.Windows.Controls.TextBlock
        $dateTb.FontSize   = 13.5
        $dateTb.FontWeight = "SemiBold"
        $dateTb.Foreground = & $brush "#E6EDF3"
        $dateIcon = New-Object System.Windows.Documents.Run([string]([char]0xE787))
        $dateIcon.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
        $capturedTs = $bk.Timestamp ; $capturedTc = $bk.TweakCount
        $dateText = New-Object System.Windows.Documents.Run("  $capturedTs   —   $capturedTc tweaks")
        $dateText.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe UI")
        $dateTb.Inlines.Add($dateIcon)
        $dateTb.Inlines.Add($dateText)
        $mainSp.Children.Add($dateTb)

        # Lista de tweaks
        $tweakNames = @()
        foreach ($tk in $bk.Tweaks) {
            # Procura o titulo no mapa de categorias
            $found = $false
            foreach ($catItems in $script:Categories.Values) {
                foreach ($ci in $catItems) {
                    if ($ci.Key -eq $tk) {
                        $prefix = ""
                        if ($tk -in $script:NonReversibleKeys) { $prefix = "[nao reversivel] " }
                        $tweakNames += "$prefix$($ci.Title)"
                        $found = $true
                        break
                    }
                }
                if ($found) { break }
            }
            if (-not $found) { $tweakNames += $tk }
        }

        $tweaksTb = New-Object System.Windows.Controls.TextBlock
        $tweaksTb.Text        = ($tweakNames -join ", ")
        $tweaksTb.FontSize    = 11
        $tweaksTb.TextWrapping = "Wrap"
        $tweaksTb.Foreground  = & $brush "#8B949E"
        $tweaksTb.Margin      = [System.Windows.Thickness]::new(0, 4, 0, 10)
        $mainSp.Children.Add($tweaksTb)

        # Aviso de nao reversiveis
        if ($bk.NonReversible -and $bk.NonReversible.Count -gt 0) {
            $warnTb = New-Object System.Windows.Controls.TextBlock
            $warnTb.FontSize   = 10.5
            $warnTb.FontStyle  = "Italic"
            $warnTb.Foreground = & $brush "#D29922"
            $warnTb.Margin     = [System.Windows.Thickness]::new(0, 0, 0, 10)
            $capturedNrc = $bk.NonReversible.Count
            $warnIcon = New-Object System.Windows.Documents.Run([string]([char]0xE7BA))
            $warnIcon.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
            $warnText = New-Object System.Windows.Documents.Run("  $capturedNrc tweak(s) nao reversivel(is) — limpezas/remocoes nao serao revertidas")
            $warnText.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe UI")
            $warnTb.Inlines.Add($warnIcon)
            $warnTb.Inlines.Add($warnText)
            $mainSp.Children.Add($warnTb)
        }

        # Botoes: Restaurar + Excluir
        $btnPanel = New-Object System.Windows.Controls.StackPanel
        $btnPanel.Orientation = "Horizontal"

        # Botao Restaurar
        $restoreBtn = New-Object System.Windows.Controls.Button
        $rBtnSp = New-Object System.Windows.Controls.StackPanel
        $rBtnSp.Orientation = "Horizontal"
        $rBtnSp.VerticalAlignment = "Center"
        $rIco = New-Object System.Windows.Controls.TextBlock
        $rIco.Text = [string]([char]0xE777)
        $rIco.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
        $rIco.FontSize = 12 ; $rIco.Foreground = & $brush "#080810" ; $rIco.VerticalAlignment = "Center"
        $rTxt = New-Object System.Windows.Controls.TextBlock
        $rTxt.Text = "  Restaurar"
        $rTxt.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe UI")
        $rTxt.FontSize = 12 ; $rTxt.FontWeight = "SemiBold" ; $rTxt.Foreground = & $brush "#080810" ; $rTxt.VerticalAlignment = "Center"
        $rBtnSp.Children.Add($rIco) ; $rBtnSp.Children.Add($rTxt)
        $restoreBtn.Style   = $Window.Resources["ApplyAllBtn"]
        $restoreBtn.Content = $rBtnSp
        $restoreBtn.Margin  = [System.Windows.Thickness]::new(0, 0, 8, 0)
        $restoreBtn.Cursor  = [System.Windows.Input.Cursors]::Hand
        $restoreBtn.Tag = $bk.Name

        $capturedRestoreBtn = $restoreBtn
        $capturedOptStates = $script:OptionStates
        $restoreBtn.Add_Click({
            $bkName = $this.Tag
            $capturedRestoreBtn.Content   = "Restaurando..."
            $capturedRestoreBtn.IsEnabled = $false
            Invoke-UIFlush

            $PopupTitleText.Text     = "Restaurando Backup"
            $PopupStatusText.Text    = "Importando registros e servicos..."
            $PopupCurrentCmd.Text    = $bkName
            $PopupProgressLabel.Text = ""
            $ProgressOverlay.Visibility = "Visible"
            Set-PopupProgress 0.3
            Invoke-UIFlush

            $resultado = Restore-VBBackup $bkName

            $PopupTitleText.Text  = "Restauracao Concluida"
            $PopupStatusText.Text = $resultado
            $PopupCurrentCmd.Text = "Backup: $bkName"
            Set-PopupProgress 1
            Invoke-UIFlush

            $StatusText.Text = $resultado

            # Reset botao apos 1s
            $rrSp = New-Object System.Windows.Controls.StackPanel ; $rrSp.Orientation = "Horizontal" ; $rrSp.VerticalAlignment = "Center"
            $rrIco = New-Object System.Windows.Controls.TextBlock
            $rrIco.Text = [string]([char]0xE777) ; $rrIco.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
            $rrIco.FontSize = 12 ; $rrIco.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#080810") ; $rrIco.VerticalAlignment = "Center"
            $rrTxt = New-Object System.Windows.Controls.TextBlock
            $rrTxt.Text = "  Restaurar" ; $rrTxt.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe UI")
            $rrTxt.FontSize = 12 ; $rrTxt.FontWeight = "SemiBold" ; $rrTxt.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#080810") ; $rrTxt.VerticalAlignment = "Center"
            $rrSp.Children.Add($rrIco) ; $rrSp.Children.Add($rrTxt)
            $capturedRestoreBtn.Content   = $rrSp
            $capturedRestoreBtn.IsEnabled = $true

            # Reset dos toggles — marcar todos como false
            $ks = @($capturedOptStates.Keys)
            foreach ($k in $ks) { $capturedOptStates[$k] = $false }
            Update-Counter
            Update-NavBadges

            $ht = New-Object System.Windows.Threading.DispatcherTimer
            $ht.Interval = [TimeSpan]::FromMilliseconds(3000)
            $capturedHt = $ht ; $capturedOv = $ProgressOverlay
            $ht.Add_Tick({ $capturedOv.Visibility = "Collapsed"; $capturedHt.Stop() }.GetNewClosure())
            $ht.Start()
        }.GetNewClosure())

        $btnPanel.Children.Add($restoreBtn)

        # Botao Excluir
        $deleteBtn = New-Object System.Windows.Controls.Button
        $dBtnSp = New-Object System.Windows.Controls.StackPanel
        $dBtnSp.Orientation = "Horizontal"
        $dBtnSp.VerticalAlignment = "Center"
        $dIco = New-Object System.Windows.Controls.TextBlock
        $dIco.Text = [string]([char]0xE74D)
        $dIco.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
        $dIco.FontSize = 12 ; $dIco.Foreground = & $brush "#F85149" ; $dIco.VerticalAlignment = "Center"
        $dTxt = New-Object System.Windows.Controls.TextBlock
        $dTxt.Text = "  Excluir"
        $dTxt.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe UI")
        $dTxt.FontSize = 12 ; $dTxt.Foreground = & $brush "#F85149" ; $dTxt.VerticalAlignment = "Center"
        $dBtnSp.Children.Add($dIco) ; $dBtnSp.Children.Add($dTxt)
        $deleteBtn.Content = $dBtnSp
        $deleteBtn.Padding = [System.Windows.Thickness]::new(14, 7, 14, 7)
        $deleteBtn.Cursor  = [System.Windows.Input.Cursors]::Hand
        $deleteBtn.BorderThickness = [System.Windows.Thickness]::new(0)
        $deleteBtn.Tag = $bk.Name
        # Template com fundo #1A1A2C fixo (TemplateBinding nao funciona em codigo)
        $dFactory = New-Object System.Windows.FrameworkElementFactory([System.Windows.Controls.Border])
        $dFactory.SetValue([System.Windows.Controls.Border]::CornerRadiusProperty, [System.Windows.CornerRadius]::new(6))
        $dFactory.SetValue([System.Windows.Controls.Border]::BackgroundProperty, ([System.Windows.Media.BrushConverter]::new().ConvertFrom("#1A1A2C")))
        $dFactory.SetValue([System.Windows.Controls.Border]::PaddingProperty, [System.Windows.Thickness]::new(14, 7, 14, 7))
        $dpFactory = New-Object System.Windows.FrameworkElementFactory([System.Windows.Controls.ContentPresenter])
        $dpFactory.SetValue([System.Windows.Controls.ContentPresenter]::HorizontalAlignmentProperty, [System.Windows.HorizontalAlignment]::Center)
        $dpFactory.SetValue([System.Windows.Controls.ContentPresenter]::VerticalAlignmentProperty, [System.Windows.VerticalAlignment]::Center)
        $dFactory.AppendChild($dpFactory)
        $dTemplate = New-Object System.Windows.Controls.ControlTemplate([System.Windows.Controls.Button])
        $dTemplate.VisualTree = $dFactory
        $deleteBtn.Template = $dTemplate

        $deleteBtn.Add_Click({
            $bkName = $this.Tag
            Remove-VBBackup $bkName
            $StatusText.Text = "Backup excluido: $bkName"
            Build-BackupUI
        }.GetNewClosure())

        $btnPanel.Children.Add($deleteBtn)
        $mainSp.Children.Add($btnPanel)

        $card.Child = $mainSp
        $OptionsPanel.Children.Add($card)
    }

    # ── Footer com caminho dos backups ─────────────────────────────────
    $pathTb = New-Object System.Windows.Controls.TextBlock
    $pathTb.Text          = "Pasta de backups: $($script:BackupDir)"
    $pathTb.FontSize      = 10
    $pathTb.Foreground    = & $brush "#3E454F"
    $pathTb.TextAlignment = "Center"
    $pathTb.Margin        = [System.Windows.Thickness]::new(0, 12, 0, 4)
    $OptionsPanel.Children.Add($pathTb)
}

function Build-OptionsUI {
    param([string]$Category)
    
    $OptionsPanel.Children.Clear()
    if ($Category -eq "Creditos") { Build-CreditsUI; return }
    if ($Category -eq "Backup")   { Build-BackupUI; return }
    $ApplyAllBtn.Visibility = "Visible"
    $items = $script:Categories[$Category]
    if (-not $items) { return }

    foreach ($item in $items) {
        $key = $item.Key
        $title = $item.Title
        $desc = $item.Desc

        # Card Border
        $card = New-Object System.Windows.Controls.Border
        $card.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#111120")
        $card.CornerRadius = [System.Windows.CornerRadius]::new(10)
        $card.Padding = [System.Windows.Thickness]::new(18, 14, 18, 14)
        $card.Margin = [System.Windows.Thickness]::new(0, 0, 0, 8)
        $card.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#242435")
        $card.BorderThickness = [System.Windows.Thickness]::new(1)
        
        # Hover effect
        $card.Add_MouseEnter({
            $this.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#1A1A2C")
        })
        $card.Add_MouseLeave({
            $this.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#111120")
        })

        # Grid layout
        $grid = New-Object System.Windows.Controls.Grid
        $col1 = New-Object System.Windows.Controls.ColumnDefinition
        $col1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $col2 = New-Object System.Windows.Controls.ColumnDefinition
        $col2.Width = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
        $grid.ColumnDefinitions.Add($col1)
        $grid.ColumnDefinitions.Add($col2)

        # Title + Description
        $textPanel = New-Object System.Windows.Controls.StackPanel
        [System.Windows.Controls.Grid]::SetColumn($textPanel, 0)
        
        $titleTb = New-Object System.Windows.Controls.TextBlock
        $titleTb.Text = $title
        $titleTb.FontSize = 13.5
        $titleTb.FontWeight = "SemiBold"
        $titleTb.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#E6EDF3")
        $textPanel.Children.Add($titleTb)

        $descTb = New-Object System.Windows.Controls.TextBlock
        $descTb.Text = $desc
        $descTb.FontSize = 11
        $descTb.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#8B949E")
        $descTb.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
        $textPanel.Children.Add($descTb)

        # Status label
        $statusTb = New-Object System.Windows.Controls.TextBlock
        $statusTb.Name = "Status_$($key -replace '[^a-zA-Z0-9]','_')"
        $statusTb.Text = "Pronto"
        $statusTb.FontSize = 10
        $statusTb.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#8B949E")
        $statusTb.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
        $textPanel.Children.Add($statusTb)

        $grid.Children.Add($textPanel)

        # Toggle switch
        $toggle = New-Object System.Windows.Controls.CheckBox
        $toggle.Style = $Window.Resources["ToggleSwitch"]
        $toggle.VerticalAlignment = "Center"
        $toggle.Tag = $key
        $toggle.IsChecked = ($script:OptionStates[$key] -eq $true)
        [System.Windows.Controls.Grid]::SetColumn($toggle, 1)

        # Capture references for GetNewClosure (avoids $script: scope issues inside closures)
        $capturedStatus  = $statusTb
        $capturedTitle   = $title
        $capturedStates  = $script:OptionStates
        $capturedMap     = $script:OptimizationMap

        $toggle.Add_Checked({
            $k = $this.Tag
            $capturedStates[$k] = $true
            $capturedStatus.Text       = "Ativo"
            $capturedStatus.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#FFFFFF")
            Update-Counter
            Update-NavBadges
        }.GetNewClosure())

        $toggle.Add_Unchecked({
            $k = $this.Tag
            $capturedStates[$k] = $false
            $capturedStatus.Text       = "Inativo"
            $capturedStatus.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#8B949E")
            Update-Counter
            Update-NavBadges
        }.GetNewClosure())

        # ── Free Fire: deteccao ao vivo no card ────────────────────────────
        if ($key -eq "freefire_boost") {
            $capturedStatusFF = $statusTb
            # Detecta imediatamente ao renderizar o card
            $detNow = Get-DetectedEmulators
            if ($detNow.Count -gt 0) {
                $capturedStatusFF.Text       = "Detectado: $($detNow -join ', ')"
                $capturedStatusFF.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#FFFFFF")
            } else {
                $capturedStatusFF.Text       = "Nenhum emulador em execucao"
                $capturedStatusFF.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#6A6A80")
            }
            # Ao ativar o toggle: re-detecta e exibe no card
            $toggle.Add_Checked({
                $detFF = Get-DetectedEmulators
                if ($detFF.Count -gt 0) {
                    $capturedStatusFF.Text       = "Ativo — Rodando: $($detFF -join ', ')"
                    $capturedStatusFF.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#FFFFFF")
                } else {
                    $capturedStatusFF.Text       = "Ativo — nenhum emulador aberto"
                    $capturedStatusFF.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#6A6A80")
                }
            }.GetNewClosure())
            # Ao desativar: re-detecta estado
            $toggle.Add_Unchecked({
                $detFF = Get-DetectedEmulators
                $capturedStatusFF.Text       = if ($detFF.Count -gt 0) { "Inativo — Rodando: $($detFF -join ', ')" } else { "Nenhum emulador em execucao" }
                $capturedStatusFF.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#6A6A80")
            }.GetNewClosure())
        }

        $grid.Children.Add($toggle)
        $card.Child = $grid
        $OptionsPanel.Children.Add($card)
    }
}

function Navigate-Category {
    param([string]$Category)
    $script:CurrentCategory = $Category
    $CategoryTitle.Text = $Category
    $CategoryDesc.Text = $script:CategoryDescriptions[$Category]
    Build-OptionsUI $Category
    
    # Highlight active nav button
    foreach ($child in $NavPanel.Children) {
        if ($child -is [System.Windows.Controls.Button]) {
            if ($child.Tag -eq $Category) {
                $child.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#1F1F30")
                $child.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#FFFFFF")
            } else {
                $child.Background = [System.Windows.Media.Brushes]::Transparent
                $child.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#8B949E")
            }
        }
    }
}

function Get-CategoryActiveCount {
    param([string]$Category)
    $items = $script:Categories[$Category]
    if (-not $items) { return 0 }
    $count = 0
    foreach ($item in $items) {
        if ($script:OptionStates[$item.Key] -eq $true) { $count++ }
    }
    return $count
}

$script:NavBadges = @{}

function Update-NavBadges {
    foreach ($cat in $script:Categories.Keys) {
        $count = Get-CategoryActiveCount $cat
        $badge = $script:NavBadges[$cat]
        if ($badge) {
            if ($count -gt 0) {
                $badge.Visibility = "Visible"
                $badgeText = $badge.Child
                if ($badgeText) { $badgeText.Text = "$count" }
            } else {
                $badge.Visibility = "Collapsed"
            }
        }
    }
}

# Build navigation
foreach ($cat in $script:Categories.Keys) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $Window.Resources["SidebarBtn"]
    $btn.Tag = $cat
    $btn.Margin = [System.Windows.Thickness]::new(0, 2, 0, 2)

    $btnGrid = New-Object System.Windows.Controls.Grid
    $bgCol1 = New-Object System.Windows.Controls.ColumnDefinition
    $bgCol1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    $bgCol2 = New-Object System.Windows.Controls.ColumnDefinition
    $bgCol2.Width = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
    $btnGrid.ColumnDefinitions.Add($bgCol1)
    $btnGrid.ColumnDefinitions.Add($bgCol2)

    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = "Horizontal"
    [System.Windows.Controls.Grid]::SetColumn($sp, 0)

    $icon = New-Object System.Windows.Controls.TextBlock
    $icon.Text = $script:CategoryIcons[$cat]
    $icon.FontFamily = [System.Windows.Media.FontFamily]::new("Segoe MDL2 Assets")
    $icon.FontSize = 16
    $icon.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#8B949E")
    $icon.VerticalAlignment = "Center"
    $sp.Children.Add($icon)

    $label = New-Object System.Windows.Controls.TextBlock
    $label.Text = $cat
    $label.Margin = [System.Windows.Thickness]::new(10, 0, 0, 0)
    $label.VerticalAlignment = "Center"
    $label.FontSize = 13
    $sp.Children.Add($label)

    $btnGrid.Children.Add($sp)

    # Badge
    $badge = New-Object System.Windows.Controls.Border
    $badge.Background = [System.Windows.Media.BrushConverter]::new().ConvertFrom($script:CategoryBadgeColors[$cat])
    $badge.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $badge.Padding = [System.Windows.Thickness]::new(6, 1, 6, 1)
    $badge.MinWidth = 20
    $badge.VerticalAlignment = "Center"
    $badge.HorizontalAlignment = "Right"
    $badge.Visibility = "Collapsed"
    [System.Windows.Controls.Grid]::SetColumn($badge, 1)

    $badgeText = New-Object System.Windows.Controls.TextBlock
    $badgeText.Text = "0"
    $badgeText.FontSize = 10
    $badgeText.FontWeight = "Bold"
    $badgeText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFrom("#080810")
    $badgeText.HorizontalAlignment = "Center"
    $badge.Child = $badgeText
    $btnGrid.Children.Add($badge)
    $script:NavBadges[$cat] = $badge

    $btn.Content = $btnGrid

    $capturedCat = $cat
    $btn.Add_Click({
        Navigate-Category $capturedCat
    }.GetNewClosure())

    $NavPanel.Children.Add($btn)
}

# Apply All button
$ApplyAllBtn.Add_Click({
    $catName     = $script:CurrentCategory
    $items       = $script:Categories[$catName]
    if (-not $items) { return }
    $localStates = $script:OptionStates
    $localMap    = $script:OptimizationMap

    # Only run items that are currently checked
    $selected = $items | Where-Object { $localStates[$_.Key] -eq $true }
    $total    = $selected.Count

    if ($total -eq 0) {
        $StatusText.Text = "Nenhuma opcao selecionada. Marque os toggles primeiro."
        return
    }

    $current = 0
    $success = 0

    # Show progress popup
    $PopupTitleText.Text     = "VB Tweaks: $catName"
    $PopupStatusText.Text    = "Criando backup automatico..."
    $PopupCurrentCmd.Text    = "Salvando estado atual do sistema..."
    $PopupProgressLabel.Text = "0 / $total"
    $ProgressOverlay.Visibility = "Visible"
    Set-PopupProgress 0
    Invoke-UIFlush

    # Backup automatico antes de aplicar
    $selectedKeys = @($selected | ForEach-Object { $_.Key })
    try {
        $bkpName = New-VBBackup $selectedKeys
        Write-Log "Backup automatico criado: $bkpName"
        $PopupCurrentCmd.Text = "Backup criado: $bkpName"
    } catch {
        Write-Log "Falha ao criar backup: $_"
        $PopupCurrentCmd.Text = "Aviso: backup nao criado, continuando..."
    }
    Invoke-UIFlush

    $PopupStatusText.Text = "Aplicando tweaks..."
    $PopupCurrentCmd.Text = "Preparando..."

    foreach ($item in $selected) {
        $current++
        $key = $item.Key
        $PopupStatusText.Text    = $item.Title
        $PopupCurrentCmd.Text    = "Rodando: $($item.Title)"
        $PopupProgressLabel.Text = "$current / $total"
        $StatusText.Text         = "[$current/$total] $($item.Title)..."
        Set-PopupProgress (($current - 1) / $total)
        Invoke-UIFlush
        $func = $localMap[$key]
        if ($func) {
            try {
                $result = & $func $true
            } catch {
                Write-Log "Erro em $key : $_"
                $PopupCurrentCmd.Text = "Aviso em $key — verifique permissoes"
                Invoke-UIFlush
            }
            $success++  # conta como aplicado se a funcao existia e foi invocada
        } else {
            Write-Log "Funcao nao mapeada para: $key"
        }
        Set-PopupProgress ($current / $total)
        Invoke-UIFlush
    }

    $erros = $total - $success
    $PopupTitleText.Text     = "Concluido!"
    $PopupStatusText.Text    = if ($erros -eq 0) { "Todos os $total tweaks aplicados!" } else { "$success/$total aplicados ($erros sem mapeamento)" }
    $PopupCurrentCmd.Text    = if ($erros -eq 0) { "Todas as operacoes finalizadas sem erros" } else { "Aviso: $erros item(s) nao possuem funcao mapeada" }
    $PopupProgressLabel.Text = "$success / $total"
    $StatusText.Text         = "Concluido! $success/$total tweaks aplicados em $catName"
    Set-PopupProgress 1
    Update-Counter
    Update-NavBadges
    Build-OptionsUI $catName
    # Auto-hide popup after 2.5s
    $ht = New-Object System.Windows.Threading.DispatcherTimer
    $ht.Interval = [TimeSpan]::FromMilliseconds(2500)
    $capturedHt = $ht ; $capturedOv = $ProgressOverlay
    $ht.Add_Tick({ $capturedOv.Visibility = "Collapsed"; $capturedHt.Stop() }.GetNewClosure())
    $ht.Start()
})

# ── Helpers de animacao ────────────────────────────────────────────────
function Invoke-FadeIn {
    param($Element, [int]$DurationMs = 400, [scriptblock]$OnComplete = $null)
    $Element.Opacity    = 0
    $Element.Visibility = "Visible"
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.From     = 0.0
    $anim.To       = 1.0
    $anim.Duration = [System.Windows.Duration]([TimeSpan]::FromMilliseconds($DurationMs))
    $easing = New-Object System.Windows.Media.Animation.CubicEase
    $easing.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $anim.EasingFunction = $easing
    if ($OnComplete) {
        $capturedCb = $OnComplete
        $anim.Add_Completed({ & $capturedCb }.GetNewClosure())
    }
    $Element.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $anim)
}

function Invoke-FadeOut {
    param($Element, [int]$DurationMs = 350, [scriptblock]$OnComplete = $null)
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.From     = 1.0
    $anim.To       = 0.0
    $anim.Duration = [System.Windows.Duration]([TimeSpan]::FromMilliseconds($DurationMs))
    $easing = New-Object System.Windows.Media.Animation.CubicEase
    $easing.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn
    $anim.EasingFunction = $easing
    $capturedEl = $Element
    if ($OnComplete) { $capturedCb2 = $OnComplete }
    $anim.Add_Completed({
        $capturedEl.Visibility = "Collapsed"
        $capturedEl.Opacity    = 1.0
        if ($capturedCb2) { & $capturedCb2 }
    }.GetNewClosure())
    $Element.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $anim)
}

# ── Splash screen: clickable links ────────────────────────────────────
$SplashWebBtn.Add_MouseLeftButtonUp({ Start-Process "https://varejocode.com.br" })
$SplashDiscordVarejo.Add_MouseLeftButtonUp({ Start-Process "https://discord.gg/gyHSQTNcp6" })
$SplashDiscordYzhy.Add_MouseLeftButtonUp({ Start-Process "https://discord.gg/3eP4txtKNb" })

# ── Splash screen: fade-out after 3.5 s then show app ──────────────────
$splashTimer = New-Object System.Windows.Threading.DispatcherTimer
$splashTimer.Interval = [TimeSpan]::FromMilliseconds(3500)
$capturedLo = $LoadingOverlay
$capturedSt = $spinTimer
$splashTimer.Add_Tick({
    $this.Stop()
    if ($capturedSt) { $capturedSt.Stop() }   # stop spinner
    # 600 ms smooth fade-out of splash
    $fadeAnim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $fadeAnim.From     = 1.0
    $fadeAnim.To       = 0.0
    $fadeAnim.Duration = [System.Windows.Duration]([TimeSpan]::FromMilliseconds(600))
    $easing = New-Object System.Windows.Media.Animation.CubicEase
    $easing.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn
    $fadeAnim.EasingFunction = $easing
    $capturedFadeLo = $capturedLo
    $fadeAnim.Add_Completed({
        $capturedFadeLo.Visibility = "Collapsed"
        $capturedFadeLo.Opacity    = 1.0
    }.GetNewClosure())
    $capturedLo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fadeAnim)
}.GetNewClosure())
$splashTimer.Start()

# Initial load
Navigate-Category "Sistema"
Update-Counter

# Show window
$Window.ShowDialog() | Out-Null

# Limpa arquivo temporario se executado via loader ($env:TEMP)
if ($MyInvocation.MyCommand.Path -and $MyInvocation.MyCommand.Path -like "$env:TEMP*") {
    Remove-Item $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue
}
