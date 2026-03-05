# ╔══════════════════════════════════════════════════════════════════════╗
# ║  VarejoBooster — Loader v2 (Protected)                             ║
# ║  Uso:  irm <url_do_loader> | iex                                   ║
# ║  O conteudo real do app NUNCA e exposto. Nao redistribuir.         ║
# ╚══════════════════════════════════════════════════════════════════════╝
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ── Endpoint do servidor de autenticacao (oculto / fragmentado) ───────
# Edite os fragmentos abaixo com o dominio/path do SEU servidor de auth.
# O servidor retorna o script criptografado — nunca exponha a URL do .ps1 aqui.
$_f1 = 'https://'
$_f2 = 'api.'
$_f3 = 'seudominio'      # <-- altere
$_f4 = '.com'
$_f5 = '/v1/auth'        # <-- altere conforme sua rota
$_ep = "$_f1$_f2$_f3$_f4$_f5"
Remove-Variable _f1,_f2,_f3,_f4,_f5 -EA SilentlyContinue

# ── Segredo de sessao HMAC — identico ao VarejoBooster.ps1 ────────────
$_x  = @('7X','k2','mN','9p','Zv','4w','Q8','rL','1y','H5','jC','6b','D3','eA','0f','T')
$_sk = -join $_x
Remove-Variable _x -EA SilentlyContinue

# ── Helpers ───────────────────────────────────────────────────────────
function _VbHmac([string]$Data, [string]$Key) {
    $hm  = [System.Security.Cryptography.HMACSHA256]::new([Text.Encoding]::UTF8.GetBytes($Key))
    $out = [Convert]::ToBase64String($hm.ComputeHash([Text.Encoding]::UTF8.GetBytes($Data)))
    $hm.Dispose()
    return $out
}

function _VbAesDec([string]$B64Data, [string]$B64Key, [string]$B64IV) {
    $aes         = [System.Security.Cryptography.Aes]::Create()
    $aes.Mode    = [System.Security.Cryptography.CipherMode]::CBC
    $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
    $aes.Key     = [Convert]::FromBase64String($B64Key)
    $aes.IV      = [Convert]::FromBase64String($B64IV)
    $dc          = $aes.CreateDecryptor()
    $raw         = [Convert]::FromBase64String($B64Data)
    $ms          = New-Object IO.MemoryStream (,$raw)
    $cs          = New-Object System.Security.Cryptography.CryptoStream($ms, $dc, [System.Security.Cryptography.CryptoStreamMode]::Read)
    $sr          = New-Object IO.StreamReader($cs, [Text.Encoding]::UTF8)
    $result      = $sr.ReadToEnd()
    $sr.Close(); $cs.Close(); $ms.Close(); $aes.Dispose()
    return $result
}

function _VbHWID {
    try {
        $u  = (Get-WmiObject Win32_ComputerSystemProduct -EA SilentlyContinue).UUID
        $c  = (Get-WmiObject Win32_Processor -EA SilentlyContinue | Select-Object -First 1).ProcessorId
        $sh = [System.Security.Cryptography.SHA256]::Create()
        $id = [BitConverter]::ToString($sh.ComputeHash([Text.Encoding]::UTF8.GetBytes("$u|$c"))).Replace('-','').ToLower()
        $sh.Dispose()
        return $id
    } catch { return 'unknown' }
}

# ── Banner ─────────────────────────────────────────────────────────────
Clear-Host
Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║                                                      ║" -ForegroundColor Cyan
Write-Host "  ║   ██╗   ██╗ █████╗ ██████╗ ███████╗     ██╗ ██████╗ ║" -ForegroundColor Cyan
Write-Host "  ║   ██║   ██║██╔══██╗██╔══██╗██╔════╝     ██║██╔═══██╗║" -ForegroundColor Cyan
Write-Host "  ║   ██║   ██║███████║██████╔╝█████╗       ██║██║   ██║║" -ForegroundColor Cyan
Write-Host "  ║   ╚██╗ ██╔╝██╔══██║██╔══██╗██╔══╝  ██   ██║██║   ██║║" -ForegroundColor Cyan
Write-Host "  ║    ╚████╔╝ ██║  ██║██║  ██║███████╗╚█████╔╝╚██████╔╝║" -ForegroundColor Cyan
Write-Host "  ║                                                      ║" -ForegroundColor Cyan
Write-Host "  ║   Booster — Premium FPS • Powered by VarejoCode       ║" -ForegroundColor White
Write-Host "  ╚══════════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""

# ── Credenciais ────────────────────────────────────────────────────────
Write-Host "  Faca login para continuar." -ForegroundColor DarkGray
Write-Host ""
$_user    = (Read-Host "  Usuario").Trim()
$_passObj = Read-Host "  Senha" -AsSecureString
$_pass    = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
                [Runtime.InteropServices.Marshal]::SecureStringToBSTR($_passObj))

if (-not $_user -or -not $_pass) {
    Write-Host "`n  [!!] Usuario e senha sao obrigatorios." -ForegroundColor Red
    Remove-Variable _user,_pass,_passObj,_sk,_ep -EA SilentlyContinue
    exit
}

Write-Host ""
Write-Host "  [1/3] Verificando licenca..." -ForegroundColor Yellow
$_hwid = _VbHWID

# ── Chamada ao servidor ────────────────────────────────────────────────
try {
    $body = ConvertTo-Json @{ username=$_user; password=$_pass; hwid=$_hwid; version='2.0' } -Compress
    $resp = Invoke-RestMethod -Uri $_ep -Method POST -ContentType 'application/json' `
                              -Body $body -TimeoutSec 20 -ErrorAction Stop
} catch {
    $em = ($_.Exception.Message -split "`n")[0]
    Write-Host "  [!!] Erro de conexao: $em" -ForegroundColor Red
    Write-Host "  Verifique sua internet e tente novamente." -ForegroundColor DarkGray
    Remove-Variable _user,_pass,_passObj,_sk,_ep,_hwid -EA SilentlyContinue
    exit
} finally {
    Remove-Variable _user,_pass,_passObj -EA SilentlyContinue
}

# ── Validar resposta ───────────────────────────────────────────────────
$_authOk = ($resp.success -eq $true) -or ($resp.authenticated -eq $true) `
         -or ($resp.status -eq 'ok')  -or ($resp.status -eq 'success')

if (-not $_authOk -or -not $resp.key -or -not $resp.iv -or -not $resp.script) {
    $em = if ($resp.message) { [string]$resp.message }
          elseif ($resp.error) { [string]$resp.error }
          else { 'Credenciais invalidas ou licenca expirada.' }
    Write-Host "  [!!] $em" -ForegroundColor Red
    Remove-Variable _sk,_ep,_hwid,resp -EA SilentlyContinue
    exit
}

Write-Host "  [OK]  Licenca validada!" -ForegroundColor Green

# ── Descriptografar payload AES em memoria ─────────────────────────────
# O script NUNCA e gravado em disco em texto claro.
Write-Host "  [2/3] Carregando..." -ForegroundColor Yellow
try {
    $_code = _VbAesDec $resp.script $resp.key $resp.iv
} catch {
    Write-Host "  [!!] Falha ao decifrar conteudo: $_" -ForegroundColor Red
    Remove-Variable _sk,_ep,_hwid,resp -EA SilentlyContinue
    exit
}
Remove-Variable resp -EA SilentlyContinue

# ── Token de sessao (HMAC time-window, 5 min) ─────────────────────────
# O VarejoBooster.ps1 valida este token ao iniciar — sem ele, nao executa.
$_tw       = [string][math]::Floor(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) / 300)
$env:VB_ST = _VbHmac $_tw $_sk

# ── Limpar variaveis sensiveis da memoria ─────────────────────────────
Remove-Variable _sk,_ep,_hwid,_tw -EA SilentlyContinue
Remove-Item Function:_VbHmac,Function:_VbAesDec,Function:_VbHWID -EA SilentlyContinue
[GC]::Collect()

# ── Verificar admin e executar ────────────────────────────────────────
Write-Host "  [3/3] Iniciando VarejoBooster..." -ForegroundColor Yellow
Write-Host ""

$_isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($_isAdmin) {
    # Ja admin: executa direto em memoria — URL do script nunca toca o disco
    Invoke-Expression $_code
} else {
    # Nao admin: grava temp para relancar elevado (necessario para -Verb RunAs)
    $_tmp = Join-Path $env:TEMP ("vb_" + [System.IO.Path]::GetRandomFileName().Replace('.','') + ".ps1")
    [IO.File]::WriteAllText($_tmp, $_code, [Text.Encoding]::UTF8)
    Remove-Variable _code -EA SilentlyContinue
    $_st = $env:VB_ST
    try {
        # Passa o token de sessao via SetEnvironmentVariable para o processo elevado
        $argt = "-ExecutionPolicy Bypass -NoProfile -Command `"[Environment]::SetEnvironmentVariable('VB_ST','$_st','Process'); & '$_tmp'`""
        Start-Process powershell.exe -ArgumentList $argt -Verb RunAs -ErrorAction Stop
        Write-Host "  VarejoBooster aberto como Administrador!" -ForegroundColor Green
        # Agenda remocao do temp apos 60s
        Start-Job -ScriptBlock { param($f); Start-Sleep 60; Remove-Item $f -EA SilentlyContinue } -ArgumentList $_tmp | Out-Null
    } catch {
        Write-Host "  UAC negado. Abrindo sem privilegios de Administrador..." -ForegroundColor DarkGray
        $env:VB_ST = $_st
        $psContent = [IO.File]::ReadAllText($_tmp, [Text.Encoding]::UTF8)
        Start-Job -ScriptBlock { param($f); Start-Sleep 30; Remove-Item $f -EA SilentlyContinue } -ArgumentList $_tmp | Out-Null
        Invoke-Expression $psContent
    }
}

Remove-Variable _code,_isAdmin,_tmp,_st -EA SilentlyContinue
