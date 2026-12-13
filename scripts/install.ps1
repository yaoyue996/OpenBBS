# OpenBBS one-click installer for Windows.
#
# Usage (PowerShell):
#   irm https://raw.githubusercontent.com/yaoyue996/OpenBBS/main/scripts/install.ps1 | iex
#
# Re-run the same command to resume an interrupted installation. To overwrite a
# complete installation (keeping .env and data/), set OPENBBS_FORCE=1 first:
#   $env:OPENBBS_FORCE = '1'
#
# Optional environment variables:
#   OPENBBS_DIR, OPENBBS_PORT, OPENBBS_SITE_URL, OPENBBS_BRANCH,
#   OPENBBS_NODE_VERSION, OPENBBS_ADMIN_USERNAME, OPENBBS_ADMIN_EMAIL,
#   OPENBBS_FORCE, OPENBBS_NPM_REGISTRY
#
# NOTE: Keep this file ASCII-only and without a UTF-8 BOM. Windows PowerShell
# 5.1 does not strip a BOM when the script is piped from Invoke-RestMethod into
# Invoke-Expression. The service/update scripts are loaded with -File and are
# stored as UTF-8 with BOM so their Chinese messages decode correctly.

param(
  [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = 'yaoyue996/OpenBBS'
$Branch = if ($env:OPENBBS_BRANCH) { $env:OPENBBS_BRANCH } else { 'main' }
$NodeVersion = if ($env:OPENBBS_NODE_VERSION) { $env:OPENBBS_NODE_VERSION } else { '24.22.3' }
$InstallDir = if ($env:OPENBBS_DIR) { $env:OPENBBS_DIR } else { Join-Path $HOME 'OpenBBS' }
$Port = if ($env:OPENBBS_PORT) { $env:OPENBBS_PORT } else { '3000' }
$SiteUrl = if ($env:OPENBBS_SITE_URL) { $env:OPENBBS_SITE_URL } else { "http://localhost:$Port" }
$AdminUsername = if ($env:OPENBBS_ADMIN_USERNAME) { $env:OPENBBS_ADMIN_USERNAME } else { 'admin' }
$AdminEmail = if ($env:OPENBBS_ADMIN_EMAIL) { $env:OPENBBS_ADMIN_EMAIL } else { 'admin@example.com' }
$ForceReinstall = [bool]$Force -or ($env:OPENBBS_FORCE -in @('1', 'true', 'yes'))

function Write-Say([string]$Message) {
  Write-Host "[OpenBBS] $Message" -ForegroundColor Cyan
}

function Write-Fail([string]$Message) {
  Write-Host "[OpenBBS] Error: $Message" -ForegroundColor Red
  throw $Message
}

function Invoke-Download([string]$Uri, [string]$OutFile) {
  $LastError = $null
  for ($Attempt = 1; $Attempt -le 3; $Attempt++) {
    try {
      Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing
      return
    } catch {
      $LastError = $_.Exception.Message
      if ($Attempt -lt 3) { Start-Sleep -Seconds 2 }
    }
  }
  throw $LastError
}

function Test-CompleteInstallation([string]$Path) {
  foreach ($Item in @('server.js', 'package.json', 'package-lock.json', '.env')) {
    if (-not (Test-Path -LiteralPath (Join-Path $Path $Item))) { return $false }
  }
  if (-not (Test-Path -LiteralPath (Join-Path $Path 'node_modules'))) { return $false }
  if (Test-Path -LiteralPath (Join-Path $Path 'data\.install-complete')) { return $true }
  # Legacy installations created before the completion marker was introduced.
  return (Test-Path -LiteralPath (Join-Path $Path 'data\openbbs.db'))
}

function Get-NodeState {
  $NodeCmd = Get-Command node.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  $NpmCmd = Get-Command npm.cmd -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $NodeCmd -or -not $NpmCmd) {
    return [pscustomobject]@{ Ok = $false; Node = $NodeCmd; Npm = $NpmCmd; Version = $null }
  }
  try {
    $Version = (& $NodeCmd.Source -p "process.versions.node").Trim()
    $Parts = $Version.Split('.')
    $Major = [int]$Parts[0]
    $Minor = [int]$Parts[1]
    $Ok = $Major -gt 22 -or ($Major -eq 22 -and $Minor -ge 13)
    return [pscustomobject]@{ Ok = $Ok; Node = $NodeCmd; Npm = $NpmCmd; Version = $Version }
  } catch {
    return [pscustomobject]@{ Ok = $false; Node = $NodeCmd; Npm = $NpmCmd; Version = $null }
  }
}

# Start-Process isolates native stderr from PowerShell 5.1, which would
# otherwise treat npm notices/warnings as terminating errors.
function Invoke-Npm {
  param(
    [string]$NpmPath,
    [string[]]$Arguments,
    [string]$Name,
    [string]$WorkingDirectory,
    [string]$LogDirectory
  )
  $OutLog = Join-Path $LogDirectory "$Name.out.log"
  $ErrLog = Join-Path $LogDirectory "$Name.err.log"
  $Process = Start-Process -FilePath $NpmPath `
    -ArgumentList $Arguments `
    -WorkingDirectory $WorkingDirectory `
    -NoNewWindow `
    -Wait `
    -PassThru `
    -RedirectStandardOutput $OutLog `
    -RedirectStandardError $ErrLog
  if (Test-Path -LiteralPath $OutLog) {
    Get-Content -LiteralPath $OutLog | ForEach-Object { Write-Host $_ }
  }
  if (Test-Path -LiteralPath $ErrLog) {
    Get-Content -LiteralPath $ErrLog | ForEach-Object { Write-Host $_ }
  }
  return $Process.ExitCode
}

# Prefer the locally downloaded runtime, if one exists, before probing Node.
$RuntimeNodeDir = Join-Path $InstallDir '.runtime\node'
if (Test-Path -LiteralPath (Join-Path $RuntimeNodeDir 'node.exe')) {
  $env:PATH = "$RuntimeNodeDir;$env:PATH"
}

$HasSource = Test-Path -LiteralPath (Join-Path $InstallDir 'server.js')
$IsComplete = $HasSource -and (Test-CompleteInstallation -Path $InstallDir)
$NodeState = Get-NodeState

if ($IsComplete -and $NodeState.Ok -and -not $ForceReinstall) {
  Write-Host "[OpenBBS] An existing installation was found at $InstallDir." -ForegroundColor Yellow
  Write-Host ''
  Write-Host '  To update, run:'
  Write-Host "    powershell -ExecutionPolicy Bypass -File `"$InstallDir\scripts\update.ps1`""
  Write-Host ''
  Write-Host '  To reinstall the program files (keeps .env and data), run:'
  Write-Host "    `$env:OPENBBS_FORCE='1'; irm https://raw.githubusercontent.com/$Repo/$Branch/scripts/install.ps1 | iex"
  Write-Host ''
  return
}

if ($HasSource) {
  if ($ForceReinstall) {
    Write-Say 'Reinstalling OpenBBS (keeping .env and data)...'
  } elseif (-not $IsComplete) {
    Write-Say 'An incomplete installation was found; resuming installation...'
  } else {
    Write-Say 'The Node.js runtime is missing or too old; repairing installation...'
  }

  $ServiceScript = Join-Path $InstallDir 'scripts\service.ps1'
  if (Test-Path -LiteralPath $ServiceScript) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ServiceScript stop
  }
}

# Leave any directory that is about to be replaced (for example scripts\).
Set-Location $HOME
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$TempDir = Join-Path ([IO.Path]::GetTempPath()) ("openbbs-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

try {
  # ---------------------------------------------------------------- source
  Write-Say "Downloading OpenBBS source ($Branch branch)..."
  $ZipPath = Join-Path $TempDir 'openbbs.zip'
  try {
    Invoke-Download -Uri "https://codeload.github.com/$Repo/zip/refs/heads/$Branch" -OutFile $ZipPath
  } catch {
    Write-Fail 'Failed to download the source archive. Check your network connection.'
  }
  $ExtractDir = Join-Path $TempDir 'src'
  Expand-Archive -LiteralPath $ZipPath -DestinationPath $ExtractDir -Force
  $SourceDir = Get-ChildItem -LiteralPath $ExtractDir -Directory -Force | Where-Object { $_.Name -like 'OpenBBS-*' } | Select-Object -First 1
  if (-not $SourceDir -or -not (Test-Path -LiteralPath (Join-Path $SourceDir.FullName 'server.js'))) {
    Write-Fail 'The source archive has an unexpected structure.'
  }

  # Replace program files only. Keep .env, data, .runtime and node_modules.
  $Items = @(
    'server.js', 'package.json', 'package-lock.json', 'README.md', 'LICENSE',
    'CONTRIBUTING.md', 'SECURITY.md', '.env.example', '.gitignore', '.gitattributes',
    'Dockerfile', 'docker-compose.yml', '.dockerignore',
    'src', 'views', 'public', 'scripts', 'docs', 'test', '.github'
  )
  foreach ($Item in $Items) {
    $Source = Join-Path $SourceDir.FullName $Item
    if (-not (Test-Path -LiteralPath $Source)) { continue }
    $Target = Join-Path $InstallDir $Item
    if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Recurse -Force }
    Copy-Item -LiteralPath $Source -Destination $Target -Recurse -Force
  }

  # ------------------------------------------------------------------ Node
  $NodeState = Get-NodeState
  if (-not $NodeState.Ok) {
    Write-Say "System Node.js is missing or too old. Downloading Node.js v$NodeVersion (local install, no admin rights)..."
    $Architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
    switch ($Architecture) {
      'X64' { $NodeArch = 'x64' }
      'Arm64' { $NodeArch = 'arm64' }
      default { Write-Fail "Unsupported CPU architecture: $Architecture" }
    }
    $NodeZipName = "node-v$NodeVersion-win-$NodeArch"
    $NodeZip = Join-Path $TempDir 'node.zip'
    $NodeMirrors = @(
      "https://nodejs.org/dist/v$NodeVersion",
      "https://cdn.npmmirror.com/binaries/node/v$NodeVersion"
    )
    $Downloaded = $false
    foreach ($Mirror in $NodeMirrors) {
      $NodeUrl = "$Mirror/$NodeZipName.zip"
      try {
        Write-Say "Downloading $NodeUrl ..."
        Invoke-Download -Uri $NodeUrl -OutFile $NodeZip
        $Downloaded = $true
        break
      } catch {
        Write-Say 'Download failed; trying another mirror...'
      }
    }
    if (-not $Downloaded) {
      Write-Fail "Failed to download Node.js v$NodeVersion."
    }

    $NodeExtract = Join-Path $TempDir 'node'
    Expand-Archive -LiteralPath $NodeZip -DestinationPath $NodeExtract -Force
    $NodeFolder = Join-Path $NodeExtract $NodeZipName
    if (-not (Test-Path -LiteralPath $NodeFolder)) {
      Write-Fail 'The Node.js archive has an unexpected structure.'
    }
    $RuntimeDir = Join-Path $InstallDir '.runtime'
    New-Item -ItemType Directory -Force -Path $RuntimeDir | Out-Null
    $TargetNode = Join-Path $RuntimeDir 'node'
    if (Test-Path -LiteralPath $TargetNode) { Remove-Item -LiteralPath $TargetNode -Recurse -Force }
    Move-Item -LiteralPath $NodeFolder -Destination $TargetNode
    $env:PATH = "$TargetNode;$env:PATH"
    $NodeState = Get-NodeState
  }

  if (-not $NodeState.Ok) {
    Write-Fail 'Node.js / npm was not found or is too old after installation.'
  }
  Write-Say "Using Node.js $($NodeState.Version)."

  # -------------------------------------------------------- configuration
  Set-Location $InstallDir
  $EnvPath = Join-Path $InstallDir '.env'
  if (-not (Test-Path -LiteralPath $EnvPath)) {
    Write-Say 'Creating configuration file .env...'
    $EnvContent = @"
# Generated by OpenBBS installer
HOST=0.0.0.0
PORT=$Port
SITE_URL=$SiteUrl
DATABASE_PATH=data/openbbs.db
TRUST_PROXY=0
COOKIE_SECURE=auto
NODE_ENV=production
ADMIN_USERNAME=$AdminUsername
ADMIN_PASSWORD=
ADMIN_EMAIL=$AdminEmail
"@
    [IO.File]::WriteAllText($EnvPath, $EnvContent, [Text.UTF8Encoding]::new($false))
  }

  New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir 'data') | Out-Null

  Write-Say 'Installing dependencies (no native modules to compile)...'
  $NpmArgs = @('install', '--omit=dev', '--no-audit', '--no-fund')
  if ($env:OPENBBS_NPM_REGISTRY) {
    $NpmArgs += "--registry=$($env:OPENBBS_NPM_REGISTRY)"
  }
  $NpmExit = Invoke-Npm -NpmPath $NodeState.Npm.Source -Arguments $NpmArgs -Name 'npm-install' -WorkingDirectory $InstallDir -LogDirectory $TempDir
  if ($NpmExit -ne 0) { Write-Fail 'npm install failed.' }

  Write-Say 'Initializing the database...'
  $NpmExit = Invoke-Npm -NpmPath $NodeState.Npm.Source -Arguments @('run', 'init') -Name 'npm-init' -WorkingDirectory $InstallDir -LogDirectory $TempDir
  if ($NpmExit -ne 0) { Write-Fail 'Database initialization failed.' }

  Write-Say 'Starting the service...'
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'scripts\service.ps1') start
  if ($LASTEXITCODE -ne 0) { Write-Fail 'The service failed to start.' }

  $MarkerPath = Join-Path $InstallDir 'data\.install-complete'
  [IO.File]::WriteAllText($MarkerPath, (Get-Date).ToString('o'), [Text.UTF8Encoding]::new($false))

  Write-Host ''
  Write-Say 'Installation complete!'
  Write-Host "  URL:          http://localhost:$Port"
  Write-Host "  Install dir:  $InstallDir"
  Write-Host "  Admin user:   $AdminUsername (password: $InstallDir\data\initial-admin.txt)"
  Write-Host ''
  Write-Host '  Useful commands:'
  Write-Host "    powershell -ExecutionPolicy Bypass -File `"$InstallDir\scripts\service.ps1`" status"
  Write-Host "    powershell -ExecutionPolicy Bypass -File `"$InstallDir\scripts\service.ps1`" restart"
  Write-Host "    powershell -ExecutionPolicy Bypass -File `"$InstallDir\scripts\service.ps1`" logs"
  Write-Host "    powershell -ExecutionPolicy Bypass -File `"$InstallDir\scripts\update.ps1`""
  Write-Host ''
  if ($SiteUrl -eq "http://localhost:$Port") {
    Write-Host "  Tip: when deploying to the public internet, edit $InstallDir\.env and set SITE_URL to your domain."
  }
  Write-Host '  Please change the administrator password in Settings after logging in.'
  Write-Host ''
} finally {
  Set-Location $HOME
  Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue
}
