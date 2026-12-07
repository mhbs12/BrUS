<#
.SYNOPSIS
    Instalador automático do BrUS Keyboard Layout para Windows.
.DESCRIPTION
    Baixa a última release do BrUS no GitHub, instala silenciosamente (sem reiniciar),
    adiciona o layout ao idioma pt-BR e ativa imediatamente na sessão atual.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$RepoOwner = 'mhbs12'
$RepoName  = 'BrUS'
$ScriptUrl = "https://raw.githubusercontent.com/$RepoOwner/$RepoName/main/windows/install.ps1"
$ApiUrl    = "https://api.github.com/repos/$RepoOwner/$RepoName/releases/latest"

function Write-Step {
    param([string]$Message)
    Write-Host "-> $Message" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Message)
    Write-Host "[OK] $Message" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Message)
    Write-Host "[!] $Message" -ForegroundColor Yellow
}

function Test-IsAdministrator {
    $identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-SelfElevate {
    Write-Step 'Solicitando permissão de Administrador (UAC)...'
    $shellExe = (Get-Process -Id $PID).Path

    if (-not [string]::IsNullOrWhiteSpace($PSCommandPath) -and (Test-Path -LiteralPath $PSCommandPath)) {
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    }
    else {
        $cmd = "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; irm '$ScriptUrl' | iex"
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd)
    }

    Start-Process -FilePath $shellExe -Verb RunAs -ArgumentList $argList -Wait
}

function Select-ReleaseAsset {
    param([Parameter(Mandatory = $true)][array]$Assets)

    $zipAsset = $Assets | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1
    if ($zipAsset) { return $zipAsset }

    $msiAsset = $Assets | Where-Object { $_.name -match '\.msi$' } | Select-Object -First 1
    if ($msiAsset) { return $msiAsset }

    $exeAsset = $Assets | Where-Object { $_.name -match '\.exe$' } | Select-Object -First 1
    if ($exeAsset) { return $exeAsset }

    return $null
}

function Select-MsiFromDirectory {
    param([Parameter(Mandatory = $true)][string]$Directory)

    $msis = @(Get-ChildItem -Path $Directory -Filter '*.msi' -Recurse -File)
    if ($msis.Count -eq 0) {
        return $null
    }

    if ([Environment]::Is64BitOperatingSystem) {
        if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'ARM64') {
            $arm64 = $msis | Where-Object { $_.Name -match 'arm64' } | Select-Object -First 1
            if ($arm64) { return $arm64.FullName }
        }
        $amd64 = $msis | Where-Object { $_.Name -match '(amd64|x64)' -and $_.Name -notmatch 'ia64' } | Select-Object -First 1
        if ($amd64) { return $amd64.FullName }
    }
    else {
        $x86 = $msis | Where-Object { $_.Name -match '(i386|x86)' } | Select-Object -First 1
        if ($x86) { return $x86.FullName }
    }

    return ($msis | Select-Object -First 1).FullName
}

function Find-BrusKlid {
    $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Keyboard Layouts\*'
    $match = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue |
        Where-Object {
            ($_.'Layout Text' -like '*BrUS*') -or
            ($_.'Layout File' -like '*BrUS*')
        } |
        Select-Object -First 1

    if ($match) {
        return $match.PSChildName.ToUpperInvariant()
    }
    return $null
}

function Add-BrusToLanguageList {
    param([Parameter(Mandatory = $true)][string]$Klid)

    $tip = "0416:$Klid"
    $langs = Get-WinUserLanguageList
    $ptBr = $langs | Where-Object { $_.LanguageTag -ieq 'pt-BR' } | Select-Object -First 1

    if ($null -eq $ptBr) {
        $ptBr = (New-WinUserLanguageList -Language 'pt-BR')[0]
        $langs.Insert(0, $ptBr)
    }

    $existing = @($ptBr.InputMethodTips | Where-Object { $_ -ine $tip })
    $ptBr.InputMethodTips.Clear()
    $ptBr.InputMethodTips.Add($tip)
    foreach ($item in $existing) {
        $ptBr.InputMethodTips.Add($item)
    }

    Set-WinUserLanguageList -LanguageList $langs -Force
    Write-Ok "Layout '$tip' adicionado ao idioma pt-BR."
}

function Enable-KeyboardLayoutNow {
    param([Parameter(Mandatory = $true)][string]$Klid)

    if (-not ('BrusNative.KeyboardApi' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace BrusNative {
    public static class KeyboardApi {
        public const uint KLF_ACTIVATE      = 0x00000001;
        public const uint KLF_SUBSTITUTE_OK = 0x00000002;
        public const uint KLF_REORDER       = 0x00000008;

        public const uint SPI_SETDEFAULTINPUTLANG = 0x005A;
        public const uint SPIF_UPDATEINIFILE      = 0x0001;
        public const uint SPIF_SENDCHANGE         = 0x0002;

        public static readonly IntPtr HWND_BROADCAST = new IntPtr(0xFFFF);
        public const uint WM_INPUTLANGCHANGEREQUEST  = 0x0050;

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr LoadKeyboardLayout(string pwszKLID, uint Flags);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, ref IntPtr pvParam, uint fWinIni);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    }
}
'@
    }

    $flags = [BrusNative.KeyboardApi]::KLF_ACTIVATE -bor [BrusNative.KeyboardApi]::KLF_SUBSTITUTE_OK -bor [BrusNative.KeyboardApi]::KLF_REORDER
    $hkl = [BrusNative.KeyboardApi]::LoadKeyboardLayout($Klid, $flags)
    if ($hkl -eq [IntPtr]::Zero) {
        Write-Warn "Não foi possível carregar o layout '$Klid' via LoadKeyboardLayout."
        return $false
    }

    $spiFlags = [BrusNative.KeyboardApi]::SPIF_UPDATEINIFILE -bor [BrusNative.KeyboardApi]::SPIF_SENDCHANGE
    [void][BrusNative.KeyboardApi]::SystemParametersInfo([BrusNative.KeyboardApi]::SPI_SETDEFAULTINPUTLANG, 0, [ref]$hkl, $spiFlags)
    [void][BrusNative.KeyboardApi]::PostMessage([BrusNative.KeyboardApi]::HWND_BROADCAST, [BrusNative.KeyboardApi]::WM_INPUTLANGCHANGEREQUEST, [IntPtr]::Zero, $hkl)

    Write-Ok "Layout ativado imediatamente na sessão atual (sem reiniciar)."
    return $true
}

# ==============================================================================
# Fluxo principal
# ==============================================================================
if (-not (Test-IsAdministrator)) {
    Invoke-SelfElevate
    return
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$tempDir = Join-Path $env:TEMP ("BrUS-install-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

try {
    Write-Step 'Consultando última release do BrUS no GitHub...'
    $headers = @{ 'User-Agent' = 'BrUS-Windows-Installer' }
    $release = Invoke-RestMethod -Uri $ApiUrl -Headers $headers

    if (-not $release.assets -or $release.assets.Count -eq 0) {
        throw "Nenhum arquivo encontrado na última release ($($release.tag_name))."
    }

    $asset = Select-ReleaseAsset -Assets $release.assets
    if (-not $asset) {
        throw "Nenhum instalador (.zip, .msi ou .exe) encontrado na release $($release.tag_name)."
    }

    $downloadPath = Join-Path $tempDir $asset.name
    Write-Step "Baixando $($asset.name) ($($release.tag_name))..."
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $downloadPath -Headers $headers -UseBasicParsing
    Write-Ok 'Download concluído.'

    $msiPath = $null
    $exePath = $null

    if ($asset.name -match '\.zip$') {
        $extractDir = Join-Path $tempDir 'extracted'
        Write-Step 'Extraindo pacote...'
        Expand-Archive -Path $downloadPath -DestinationPath $extractDir -Force
        $msiPath = Select-MsiFromDirectory -Directory $extractDir
        if (-not $msiPath) {
            $setupExe = Get-ChildItem -Path $extractDir -Filter 'setup.exe' -Recurse -File | Select-Object -First 1
            if (-not $setupExe) {
                $setupExe = Get-ChildItem -Path $extractDir -Filter '*.exe' -Recurse -File | Select-Object -First 1
            }
            if ($setupExe) {
                $exePath = $setupExe.FullName
            }
        }
    }
    elseif ($asset.name -match '\.msi$') {
        $msiPath = $downloadPath
    }
    elseif ($asset.name -match '\.exe$') {
        $exePath = $downloadPath
    }

    if ($msiPath) {
        Write-Step "Instalando pacote MSI silenciosamente ($(Split-Path -Leaf $msiPath))..."
        $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "`"$msiPath`"", '/qn', '/norestart') -Wait -PassThru
        if ($proc.ExitCode -notin @(0, 3010)) {
            throw "msiexec falhou com código de saída $($proc.ExitCode)."
        }
        Write-Ok 'Pacote instalado.'
    }
    elseif ($exePath) {
        Write-Step "Executando instalador ($(Split-Path -Leaf $exePath))..."
        $proc = Start-Process -FilePath $exePath -Wait -PassThru
        if ($proc.ExitCode -ne 0) {
            throw "Instalador falhou com código de saída $($proc.ExitCode)."
        }
        Write-Ok 'Instalador concluído.'
    }
    else {
        throw 'Não foi possível encontrar um arquivo .msi ou .exe no pacote baixado.'
    }

    Write-Step 'Localizando KLID do BrUS no Registro do Windows...'
    $klid = Find-BrusKlid
    if (-not $klid) {
        Write-Warn 'Layout instalado, mas o KLID do BrUS não foi encontrado no Registro.'
        Write-Warn 'Ative manualmente em Configurações > Hora e idioma > Idioma e região (ou reinicie o PC).'
        return
    }
    Write-Ok "KLID encontrado: $klid"

    Write-Step 'Registrando BrUS na lista de teclados do usuário...'
    Add-BrusToLanguageList -Klid $klid

    Write-Step 'Ativando layout na sessão atual...'
    [void](Enable-KeyboardLayoutNow -Klid $klid)

    Write-Host ''
    Write-Ok 'BrUS instalado e pronto para uso! Use Win + Espaço para alternar entre layouts.'
    Write-Host 'Obs.: caso algum aplicativo já aberto não reconheça o novo layout na hora, reabra o aplicativo ou faça logout/login.' -ForegroundColor DarkGray
}
finally {
    if (Test-Path -LiteralPath $tempDir) {
        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
