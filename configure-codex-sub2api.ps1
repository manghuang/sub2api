#requires -Version 5.1
<#
.SYNOPSIS
    Configure Codex to use a local Sub2API-compatible provider.

.DESCRIPTION
    This script backs up existing Codex files, then replaces config.toml and
    codex-models.json with a complete configuration. No previous config.toml
    settings are preserved.

    The bearer token and base URL are requested interactively when omitted and
    are never stored in this script.

.EXAMPLE
    .\configure-codex-sub2api.ps1

.EXAMPLE
    .\configure-codex-sub2api.ps1 -BaseUrl 'http://127.0.0.1:8080' -DefaultModel 'gpt-5.5'
#>

[CmdletBinding()]
param(
    [string]$BaseUrl = '',
    [string]$DefaultModel = 'gpt-5.5',
    [string]$ModelsFile = '',
    [string]$CatalogUrl = 'https://raw.githubusercontent.com/manghuang/sub2api/main/codex-models-minimal.json',
    [string]$CodexHome = $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' })
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Use a local catalog next to the script when available. Remote execution falls back to CatalogUrl.
$catalogText = $null
$catalogSource = $null
if ([string]::IsNullOrWhiteSpace($ModelsFile) -and -not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    $localModelsFile = Join-Path $PSScriptRoot 'codex-models-minimal.json'
    if (Test-Path -LiteralPath $localModelsFile -PathType Leaf) {
        $ModelsFile = $localModelsFile
    }
}

function ConvertTo-TomlBasicString {
    param([Parameter(Mandatory)][string]$Value)
    return ($Value.Replace('\', '\\').Replace('"', '\"') -replace [char]13, '\r' -replace [char]10, '\n' -replace [char]9, '\t')
}

function Read-RequiredBearerToken {
    $secure = Read-Host 'Enter experimental_bearer_token' -AsSecureString
    $ptr = [IntPtr]::Zero
    try {
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
    } finally {
        if ($ptr -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
        }
    }
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw 'experimental_bearer_token is required.'
    }
    return $token
}

function New-BackupDirectory {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string[]]$Files
    )
    $existing = @($Files | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    if ($existing.Count -eq 0) {
        return $null
    }
    $backup = Join-Path $Root ('backup-sub2api-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $backup -Force | Out-Null
    foreach ($file in $existing) {
        Copy-Item -LiteralPath $file -Destination (Join-Path $backup ([IO.Path]::GetFileName($file))) -Force
    }
    return $backup
}

if ([string]::IsNullOrWhiteSpace($ModelsFile)) {
    if ([string]::IsNullOrWhiteSpace($CatalogUrl)) {
        throw 'No model catalog source was provided.'
    }
    try {
        $catalogText = (Invoke-WebRequest -Uri $CatalogUrl -UseBasicParsing).Content
    } catch {
        throw "Unable to download model catalog from $CatalogUrl : $($_.Exception.Message)"
    }
    $catalogSource = $CatalogUrl
} else {
    if (!(Test-Path -LiteralPath $ModelsFile -PathType Leaf)) {
        throw "Model catalog file not found: $ModelsFile"
    }
    $catalogText = Get-Content -LiteralPath $ModelsFile -Raw -Encoding UTF8
    $catalogSource = [IO.Path]::GetFullPath($ModelsFile)
}
$models = $catalogText | ConvertFrom-Json
$modelSlugs = @($models.models | ForEach-Object { [string]$_.slug })
if ($modelSlugs.Count -eq 0) {
    throw "Model catalog is empty: $ModelsFile"
}
if ($modelSlugs -notcontains $DefaultModel) {
    throw "Default model '$DefaultModel' is not in the catalog. Available models: $($modelSlugs -join ', ')"
}

$token = Read-RequiredBearerToken
if ([string]::IsNullOrWhiteSpace($BaseUrl)) {
    $BaseUrl = Read-Host 'Enter base_url (for example http://127.0.0.1:8080)'
}
$BaseUrl = $BaseUrl.Trim()
$markdownUrl = [regex]::Match($BaseUrl, '^\s*\[[^]]+\]\(([^)]+)\)\s*$')
if ($markdownUrl.Success) {
    $BaseUrl = $markdownUrl.Groups[1].Value.Trim()
}
$BaseUrl = $BaseUrl.TrimEnd('/')
if ($BaseUrl -notmatch '^https?://[^\s]+$') {
    throw 'base_url must start with http:// or https:// and contain no spaces.'
}

$codexHomeResolved = [IO.Path]::GetFullPath($CodexHome)
$configPath = Join-Path $codexHomeResolved 'config.toml'
$catalogPath = Join-Path $codexHomeResolved 'codex-models.json'
$catalogPathToml = $catalogPath.Replace('\', '/')
New-Item -ItemType Directory -Path $codexHomeResolved -Force | Out-Null
$backupPath = New-BackupDirectory -Root $codexHomeResolved -Files @($configPath, $catalogPath)

$configText = @"
# Managed by configure-codex-sub2api.ps1
model_provider = "OpenAI"
model = "$(ConvertTo-TomlBasicString $DefaultModel)"
review_model = "$(ConvertTo-TomlBasicString $DefaultModel)"
disable_response_storage = true
model_catalog_json = "$(ConvertTo-TomlBasicString $catalogPathToml)"
network_access = "enabled"
windows_wsl_setup_acknowledged = true

[model_providers.OpenAI]
name = "OpenAI"
base_url = "$(ConvertTo-TomlBasicString $BaseUrl)"
wire_api = "responses"
requires_openai_auth = false
experimental_bearer_token = "$(ConvertTo-TomlBasicString $token)"
http_headers = { "x-openai-actor-authorization" = "local-image-extension" }

[features]
goals = true
"@

$tempConfig = "$configPath.tmp-$([guid]::NewGuid().ToString('N'))"
$tempCatalog = "$catalogPath.tmp-$([guid]::NewGuid().ToString('N'))"
try {
    [IO.File]::WriteAllText($tempConfig, $configText, (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText($tempCatalog, $catalogText, (New-Object Text.UTF8Encoding($false)) )
    Move-Item -LiteralPath $tempConfig -Destination $configPath -Force
    Move-Item -LiteralPath $tempCatalog -Destination $catalogPath -Force
} finally {
    Remove-Item -LiteralPath $tempConfig, $tempCatalog -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host 'Codex configuration replaced successfully.' -ForegroundColor Green
Write-Host "base_url: $BaseUrl"
Write-Host "config file: $configPath"
Write-Host "model catalog: $catalogPath"
Write-Host "catalog source: $catalogSource"
Write-Host "default model: $DefaultModel"
if ($null -ne $backupPath) {
    Write-Host "backup directory: $backupPath"
} else {
    Write-Host 'No existing Codex files needed a backup.'
}
Write-Host 'Exit Codex completely, then start it again.'
