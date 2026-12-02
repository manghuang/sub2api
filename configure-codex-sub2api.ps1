#requires -Version 5.1
<#
.SYNOPSIS
    Configure Codex to use a local Sub2API-compatible provider.

.DESCRIPTION
    This script backs up existing Codex files, then replaces config.toml with
    a complete configuration. By default, Codex refreshes the model catalog
    from the Sub2API /models endpoint. ModelsFile and CatalogUrl opt into a
    static model catalog instead.

    The bearer token is requested interactively and is never stored in this
    script. The base URL is requested interactively when omitted.

.EXAMPLE
    .\configure-codex-sub2api.ps1

.EXAMPLE
    .\configure-codex-sub2api.ps1 -BaseUrl 'http://127.0.0.1:8080'
#>

[CmdletBinding()]
param(
    [string]$BaseUrl = '',
    [string]$DefaultModel = '',
    [string]$ModelsFile = '',
    [string]$CatalogUrl = '',
    [string]$CodexHome = $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }),
    [switch]$PromptForBearerToken
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function ConvertTo-TomlBasicString {
    param([Parameter(Mandatory)][string]$Value)
    return ($Value.Replace('\', '\\').Replace('"', '\"') -replace [char]13, '\r' -replace [char]10, '\n' -replace [char]9, '\t')
}

function ConvertFrom-TomlBasicString {
    param([Parameter(Mandatory)][string]$Value)
    $builder = New-Object Text.StringBuilder
    for ($index = 0; $index -lt $Value.Length; $index++) {
        if ($Value[$index] -ne '\') {
            [void]$builder.Append($Value[$index])
            continue
        }
        $index++
        if ($index -ge $Value.Length) {
            return $null
        }
        switch ([string]$Value[$index]) {
            'b' { [void]$builder.Append([char]8) }
            't' { [void]$builder.Append([char]9) }
            'n' { [void]$builder.Append([char]10) }
            'f' { [void]$builder.Append([char]12) }
            'r' { [void]$builder.Append([char]13) }
            '"' { [void]$builder.Append('"') }
            '\' { [void]$builder.Append('\') }
            default { return $null }
        }
    }
    return $builder.ToString()
}

function Get-ExistingCodexProviderValue {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }
    $inOpenAIProvider = $false
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        if ($line -match '^\s*\[([^\]]+)\]\s*(?:#.*)?$') {
            $inOpenAIProvider = $Matches[1] -ieq 'model_providers.OpenAI'
            continue
        }
        if ($inOpenAIProvider -and $line -match ('^\s*' + [regex]::Escape($Name) + '\s*=\s*"((?:\\.|[^"\\])*)"\s*(?:#.*)?$')) {
            return ConvertFrom-TomlBasicString -Value $Matches[1]
        }
    }
    return $null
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

$codexHomeResolved = [IO.Path]::GetFullPath($CodexHome)
$configPath = Join-Path $codexHomeResolved 'config.toml'
$catalogPath = Join-Path $codexHomeResolved 'codex-models.json'
$existingBaseUrl = Get-ExistingCodexProviderValue -Path $configPath -Name 'base_url'
$existingToken = Get-ExistingCodexProviderValue -Path $configPath -Name 'experimental_bearer_token'

if ([string]::IsNullOrWhiteSpace($BaseUrl)) {
    if (-not [string]::IsNullOrWhiteSpace($existingBaseUrl)) {
        $BaseUrl = $existingBaseUrl
        Write-Host "Using base_url from the existing Codex configuration: $BaseUrl"
    } else {
        $BaseUrl = Read-Host 'Enter base_url (for example http://127.0.0.1:8080)'
    }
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

if (-not $PromptForBearerToken -and -not [string]::IsNullOrWhiteSpace($existingToken)) {
    $token = $existingToken
    Write-Host 'Reusing the API key from the existing Codex configuration.'
} else {
    $token = Read-RequiredBearerToken
}

$useStaticCatalog = -not [string]::IsNullOrWhiteSpace($ModelsFile) -or -not [string]::IsNullOrWhiteSpace($CatalogUrl)
if (-not [string]::IsNullOrWhiteSpace($ModelsFile) -and -not [string]::IsNullOrWhiteSpace($CatalogUrl)) {
    throw 'Specify either ModelsFile or CatalogUrl, not both.'
}

$catalogText = $null
$catalogSource = $null
$catalogUrl = $null
$modelSlugs = @()
if ($useStaticCatalog) {
    if (-not [string]::IsNullOrWhiteSpace($ModelsFile)) {
        if (!(Test-Path -LiteralPath $ModelsFile -PathType Leaf)) {
            throw "Model catalog file not found: $ModelsFile"
        }
        $catalogText = Get-Content -LiteralPath $ModelsFile -Raw -Encoding UTF8
        $catalogSource = [IO.Path]::GetFullPath($ModelsFile)
    } else {
        try {
            $catalogText = (Invoke-WebRequest -Uri $CatalogUrl -UseBasicParsing -TimeoutSec 30).Content
        } catch {
            throw "Unable to download model catalog from $CatalogUrl : $($_.Exception.Message)"
        }
        $catalogSource = $CatalogUrl
    }

    try {
        $catalogDocument = $catalogText | ConvertFrom-Json
    } catch {
        throw "Model catalog is not valid JSON: $catalogSource"
    }
    if ($null -eq $catalogDocument) {
        throw "Model catalog is empty: $catalogSource"
    }
    $catalogModelsProperty = $catalogDocument.PSObject.Properties['models']
    if ($null -ne $catalogModelsProperty) {
        $modelSlugs = @($catalogModelsProperty.Value | ForEach-Object { [string]$_.slug } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }
} else {
    $catalogUrl = $BaseUrl.TrimEnd('/') + '/models'
    try {
        $modelsResponse = Invoke-WebRequest -Uri $catalogUrl -Headers @{ Authorization = "Bearer $token" } -UseBasicParsing -TimeoutSec 30
        $modelsDocument = $modelsResponse.Content | ConvertFrom-Json
    } catch {
        throw "Unable to read available models from $catalogUrl : $($_.Exception.Message). Check the base URL and API key, or specify -ModelsFile or -CatalogUrl to use a static catalog."
    }

    if ($null -eq $modelsDocument) {
        throw "Model list response was empty: $catalogUrl"
    }
    $manifestModelsProperty = $modelsDocument.PSObject.Properties['models']
    $openAIDataProperty = $modelsDocument.PSObject.Properties['data']
    if ($null -ne $manifestModelsProperty) {
        $modelSlugs = @($manifestModelsProperty.Value | ForEach-Object { [string]$_.slug } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    } elseif ($null -ne $openAIDataProperty) {
        $modelSlugs = @($openAIDataProperty.Value | ForEach-Object { [string]$_.id } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }
    $catalogSource = $catalogUrl
}

if ($modelSlugs.Count -eq 0) {
    throw "Model catalog is empty: $catalogSource"
}
if ([string]::IsNullOrWhiteSpace($DefaultModel)) {
    $DefaultModel = $modelSlugs[0]
}
if ($modelSlugs -notcontains $DefaultModel) {
    throw "Default model '$DefaultModel' is not available. Available models: $($modelSlugs -join ', ')"
}

$catalogPathToml = $catalogPath.Replace('\', '/')
$catalogConfigLine = if ($useStaticCatalog) {
    'model_catalog_json = "' + (ConvertTo-TomlBasicString $catalogPathToml) + '"'
} else {
    'model_catalog_url = "' + (ConvertTo-TomlBasicString $catalogUrl) + '"'
}
New-Item -ItemType Directory -Path $codexHomeResolved -Force | Out-Null
$backupPath = New-BackupDirectory -Root $codexHomeResolved -Files @($configPath, $catalogPath)

$configText = @"
# Managed by configure-codex-sub2api.ps1
model_provider = "OpenAI"
model = "$(ConvertTo-TomlBasicString $DefaultModel)"
review_model = "$(ConvertTo-TomlBasicString $DefaultModel)"
disable_response_storage = true
$catalogConfigLine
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
$tempCatalog = $null
try {
    [IO.File]::WriteAllText($tempConfig, $configText, (New-Object Text.UTF8Encoding($false)))
    if ($useStaticCatalog) {
        $tempCatalog = "$catalogPath.tmp-$([guid]::NewGuid().ToString('N'))"
        [IO.File]::WriteAllText($tempCatalog, $catalogText, (New-Object Text.UTF8Encoding($false)))
    }
    Move-Item -LiteralPath $tempConfig -Destination $configPath -Force
    if ($useStaticCatalog) {
        Move-Item -LiteralPath $tempCatalog -Destination $catalogPath -Force
    }
} finally {
    Remove-Item -LiteralPath $tempConfig -Force -ErrorAction SilentlyContinue
    if ($null -ne $tempCatalog) {
        Remove-Item -LiteralPath $tempCatalog -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host 'Codex configuration replaced successfully.' -ForegroundColor Green
Write-Host "base_url: $BaseUrl"
Write-Host "config file: $configPath"
if ($useStaticCatalog) {
    Write-Host "model catalog file: $catalogPath"
    Write-Host "catalog source: $catalogSource"
} else {
    Write-Host "model catalog URL: $catalogUrl"
    Write-Host 'Codex will refresh the model catalog from this URL.'
}
Write-Host "default model: $DefaultModel"
if ($null -ne $backupPath) {
    Write-Host "backup directory: $backupPath"
} else {
    Write-Host 'No existing Codex files needed a backup.'
}
Write-Host 'Exit Codex completely, then start it again.'
