<#
飞扬娘通用插件安装器生成脚本

用法：
  powershell -ExecutionPolicy Bypass -File build_plugin_installer.ps1 -PluginDir <含 plugin.json 的插件目录>

示例：
  powershell -ExecutionPolicy Bypass -File build_plugin_installer.ps1 `
    -PluginDir ..\feiyang-chat-plugin\package\feiyang_chat `
    -OutputDir ..\feiyang-chat-plugin\dist

脚本只读取 plugin.json 与可选的 installer.json，把插件安装到：
  %APPDATA%\feiyang\Feiyang Pet\plugins\<plugin id>\
每个插件 id 自动获得稳定 AppId（升级安装识别同一插件，不同插件互不覆盖）。
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$PluginDir,
  [string]$OutputDir = "",
  [string]$Iscc = "",
  [string]$Icon = "",
  [string]$License = "",
  [string]$OutputBaseFilename = "",
  [switch]$KeepGenerated
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$TemplatePath = Join-Path $ScriptDir "templates\feiyang_plugin_installer.iss.template"
$DefaultIcon = Join-Path $ScriptDir "assets\default_plugin.ico"
$IslSource = Join-Path $ScriptDir "assets\ChineseSimplified.isl"
$Utf8Bom = New-Object System.Text.UTF8Encoding($true)
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Resolve-FullPath([string]$Path, [string]$BaseDir) {
  if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
  $expanded = [Environment]::ExpandEnvironmentVariables($Path)
  if (-not [IO.Path]::IsPathRooted($expanded)) { $expanded = Join-Path $BaseDir $expanded }
  if (-not (Test-Path -LiteralPath $expanded)) { throw "路径不存在：$expanded" }
  return (Resolve-Path -LiteralPath $expanded).Path
}

function Assert-SafeRelativePath([string]$Rel, [string]$What) {
  if ([string]::IsNullOrWhiteSpace($Rel)) { throw "$What 不能为空" }
  $norm = $Rel.Replace('\', '/')
  if ([IO.Path]::IsPathRooted($Rel) -or $norm -match '^[A-Za-z]:' -or $norm.StartsWith('/')) {
    throw "$What 必须是相对路径：$Rel"
  }
  $segments = @($norm.Split('/') | Where-Object { $_ -ne '' })
  if ($segments -contains '..' -or $segments -contains '.') { throw "$What 不允许 . 或 .. 段：$Rel" }
  return ($segments -join '/')
}

function Assert-InnoText([string]$Value, [string]$What, [bool]$Required = $true) {
  if ($null -eq $Value) { $Value = "" }
  if ($Required -and [string]::IsNullOrWhiteSpace($Value)) { throw "缺少 $What" }
  if ($Value -match '["\r\n]') { throw "$What 不能包含双引号或换行：$Value" }
  return $Value.Trim()
}

function Get-DeterministicGuid([string]$PluginId) {
  # RFC 4122 v5 风格：URL 命名空间 + "feiyang-pet-plugin:<id>" 的 SHA-1 前 16 字节。
  $sha1 = [Security.Cryptography.SHA1]::Create()
  try {
    $bytes = [Text.Encoding]::UTF8.GetBytes("feiyang-pet-plugin:" + $PluginId)
    $hash = $sha1.ComputeHash($bytes)
    $b = New-Object byte[] 16
    [Array]::Copy($hash, $b, 16)
    $b[6] = [byte](($b[6] -band 0x0F) -bor 0x50)
    $b[8] = [byte](($b[8] -band 0x3F) -bor 0x80)
    return ([Guid]::new($b)).ToString().ToUpperInvariant()
  } finally {
    $sha1.Dispose()
  }
}

function Resolve-IsccPath {
  if (-not [string]::IsNullOrWhiteSpace($Iscc)) {
    if (-not (Test-Path -LiteralPath $Iscc)) { throw "找不到指定的 ISCC：$Iscc" }
    return (Resolve-Path -LiteralPath $Iscc).Path
  }
  if ($env:INNO_SETUP_DIR) {
    $p = Join-Path $env:INNO_SETUP_DIR "ISCC.exe"
    if (Test-Path -LiteralPath $p) { return $p }
  }
  $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  $candidates = @(
    (Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:ProgramFiles "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe")
  )
  foreach ($candidate in $candidates) {
    if (Test-Path -LiteralPath $candidate) { return $candidate }
  }
  throw "找不到 Inno Setup 6 的 ISCC.exe。安装 Inno Setup 6，或用 -Iscc 指定路径。"
}

if (-not (Test-Path -LiteralPath $TemplatePath -PathType Leaf)) { throw "缺少模板：$TemplatePath" }
if (-not (Test-Path -LiteralPath $IslSource -PathType Leaf)) { throw "缺少语言文件：$IslSource" }
$PluginRoot = Resolve-FullPath $PluginDir (Get-Location).Path
$ManifestPath = Join-Path $PluginRoot "plugin.json"
if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) { throw "插件目录缺少 plugin.json：$ManifestPath" }
$manifest = [IO.File]::ReadAllText($ManifestPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
if ([int]$manifest.protocolVersion -ne 1) { throw "只支持插件协议 v1（protocolVersion 必须为 1）：$($manifest.protocolVersion)" }
$pluginId = [string]$manifest.id
if ($pluginId -notmatch '^[a-z][a-z0-9_]{1,63}$') { throw "plugin.json 的 id 不合法（需匹配 ^[a-z][a-z0-9_]{1,63}$）：$pluginId" }
$pluginName = Assert-InnoText ([string]$manifest.name) "plugin.json name"
$pluginVersion = Assert-InnoText ([string]$manifest.version) "plugin.json version"
$pluginAuthor = Assert-InnoText ([string]$manifest.author) "plugin.json author" $false
if ([string]::IsNullOrWhiteSpace($pluginAuthor)) { $pluginAuthor = "Unknown" }
$pluginUrl = Assert-InnoText ([string]$manifest.homepage) "plugin.json homepage" $false
if ([string]::IsNullOrWhiteSpace($pluginUrl)) { $pluginUrl = "https://github.com/gkxqh/Feiyang_pet" }
# 插件协议 v1 能力声明：chat/events 是进程能力，skin 是内容能力；未知能力静默忽略。
$capabilities = @()
if ($manifest.PSObject.Properties.Name -contains "capabilities") {
  if ($null -eq $manifest.capabilities -or -not ($manifest.capabilities -is [Array])) {
    throw "plugin.json 的 capabilities 必须是字符串数组"
  }
  foreach ($cap in @($manifest.capabilities)) {
    if (-not ($cap -is [string])) { throw "plugin.json 的 capabilities 元素必须是字符串：$cap" }
    $capabilities += $cap
  }
}
$actionCount = 0
if ($manifest.PSObject.Properties.Name -contains "actions" -and $null -ne $manifest.actions) {
  if (-not ($manifest.actions -is [Array])) { throw "plugin.json 的 actions 必须是数组" }
  $actionCount = @($manifest.actions).Count
}
$hasProcessCapability = ($capabilities -contains "chat") -or ($capabilities -contains "events")
$needsEntry = $hasProcessCapability -or ($actionCount -gt 0)
$hasContentCapability = ($capabilities -contains "skin") -or ($capabilities -contains "toolbox")
$windowsPlatforms = @()
if ($manifest.PSObject.Properties.Name -contains "platforms" -and $null -ne $manifest.platforms) {
  $platformNames = @($manifest.platforms.PSObject.Properties.Name)
  $windowsPlatforms = @($platformNames | Where-Object { $_ -eq "windows-x64" -or $_ -eq "windows-arm64" })
}
if ($needsEntry) {
  if ($windowsPlatforms.Count -eq 0) { throw "plugin.json 声明了 actions 或进程能力(chat/events)，但未声明 windows-x64 或 windows-arm64 平台" }
  foreach ($pf in $windowsPlatforms) {
    $entryRaw = [string]$manifest.platforms.$pf.entry
    $entryRel = Assert-SafeRelativePath $entryRaw "platforms.$pf.entry"
    $entryPath = Join-Path $PluginRoot ($entryRel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $entryPath -PathType Leaf)) { throw "platforms.$pf.entry 指向的入口不存在：$entryRel" }
  }
  $hasArm = $windowsPlatforms -contains "windows-arm64"
  $hasX64 = $windowsPlatforms -contains "windows-x64"
  if ($hasX64 -and $hasArm) {
    $archAllowed = "x64compatible arm64"
    $archMode = "x64compatible arm64"
  } elseif ($hasArm) {
    $archAllowed = "arm64"
    $archMode = "arm64"
  } else {
    $archAllowed = "x64compatible"
    $archMode = "x64compatible"
  }
} else {
  # 纯内容包（典型：capabilities ["skin"]）无需平台/入口；也可兼容无入口的展示型清单。
  $archAllowed = "x64compatible arm64"
  $archMode = "x64compatible arm64"
}

# 可选 installer.json：只有带独立可启动界面的插件才需要快捷方式；纯文件动作插件不写也可。
$shortcutRel = ""
$shortcutWork = "."
$shortcutName = $pluginName
$hasShortcut = 0
$appGuidOverride = ""
$installerMetaPath = Join-Path $PluginRoot "installer.json"
if (Test-Path -LiteralPath $installerMetaPath -PathType Leaf) {
  $meta = [IO.File]::ReadAllText($installerMetaPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
  if ($meta.shortcut -and -not [string]::IsNullOrWhiteSpace([string]$meta.shortcut)) {
    $shortcutRel = Assert-SafeRelativePath ([string]$meta.shortcut) "installer.json shortcut"
    $shortcutPath = Join-Path $PluginRoot ($shortcutRel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) { throw "installer.json shortcut 指向的文件不存在：$shortcutRel" }
    if ($meta.shortcutName -and -not [string]::IsNullOrWhiteSpace([string]$meta.shortcutName)) {
      $shortcutName = Assert-InnoText ([string]$meta.shortcutName) "installer.json shortcutName"
    }
    $idx = $shortcutRel.LastIndexOf('/')
    if ($idx -ge 0) { $shortcutWork = $shortcutRel.Substring(0, $idx).Replace('/', '\') }
    $hasShortcut = 1
  }
  if ($meta.appGuid -and -not [string]::IsNullOrWhiteSpace([string]$meta.appGuid)) {
    $appGuidOverride = ([string]$meta.appGuid).Trim().Trim('{', '}').ToUpperInvariant()
  }
} elseif ($manifest.PSObject.Properties.Name -contains "installer" -and $manifest.installer -and $manifest.installer.shortcut) {
  # 兼容把安装器信息放在 plugin.json 的 installer 扩展字段（宿主会忽略未知字段）。
  $meta = $manifest.installer
  $shortcutRel = Assert-SafeRelativePath ([string]$meta.shortcut) "plugin.json installer.shortcut"
  $shortcutPath = Join-Path $PluginRoot ($shortcutRel.Replace('/', '\'))
  if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) { throw "installer.shortcut 指向的文件不存在：$shortcutRel" }
  if ($meta.shortcutName) { $shortcutName = Assert-InnoText ([string]$meta.shortcutName) "installer.shortcutName" }
  $idx = $shortcutRel.LastIndexOf('/')
  if ($idx -ge 0) { $shortcutWork = $shortcutRel.Substring(0, $idx).Replace('/', '\') }
  $hasShortcut = 1
}
if (-not [string]::IsNullOrWhiteSpace($appGuidOverride) -and $appGuidOverride -notmatch '^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$') {
  throw "installer.json appGuid 格式不合法（应为标准 GUID，可带花括号）：$appGuidOverride"
}

$iconPath = if (-not [string]::IsNullOrWhiteSpace($Icon)) { Resolve-FullPath $Icon (Get-Location).Path } else { $DefaultIcon }
if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) { throw "找不到图标：$iconPath" }
$licensePath = ""
if (-not [string]::IsNullOrWhiteSpace($License)) {
  $licensePath = Resolve-FullPath $License (Get-Location).Path
} else {
  foreach ($candidate in @("LICENSE", "LICENSE.txt", "LICENSE.md", "app\LICENSE.txt", "app\LICENSE")) {
    $p = Join-Path $PluginRoot $candidate
    if (Test-Path -LiteralPath $p -PathType Leaf) { $licensePath = $p; break }
  }
}
$hasLicense = if ($licensePath) { 1 } else { 0 }

$outDirPath = if ([string]::IsNullOrWhiteSpace($OutputDir)) { Join-Path (Get-Location).Path "dist" } else { $OutputDir }
if (-not [IO.Path]::IsPathRooted($outDirPath)) { $outDirPath = Join-Path (Get-Location).Path $outDirPath }
New-Item -ItemType Directory -Path $outDirPath -Force | Out-Null
$outDirPath = (Resolve-Path -LiteralPath $outDirPath).Path
$invalidFileChars = [IO.Path]::GetInvalidFileNameChars()
$versionSlug = -join ($pluginVersion.ToCharArray() | ForEach-Object { if ($invalidFileChars -contains [char]$_) { '_' } else { [string]$_ } })
if ([string]::IsNullOrWhiteSpace($OutputBaseFilename)) {
  $outputBase = "FeiyangPet-Plugin-${pluginId}-Setup-${versionSlug}"
} else {
  $outputBase = -join ($OutputBaseFilename.ToCharArray() | ForEach-Object { if ($invalidFileChars -contains [char]$_) { '_' } else { [string]$_ } })
}
$pluginGuid = Get-DeterministicGuid $pluginId
if (-not [string]::IsNullOrWhiteSpace($appGuidOverride)) { $pluginGuid = $appGuidOverride }
$m = [regex]::Match($pluginVersion, '^(\d+)\.(\d+)(?:\.(\d+))?(?:\.(\d+))?')
$vParts = @(0, 0, 0, 0)
if ($m.Success) {
  for ($i = 0; $i -lt 4; $i++) {
    $g = $m.Groups[$i + 1]
    if ($g.Success -and $g.Value) {
      $v = 0
      if ([int]::TryParse($g.Value, [ref]$v) -and $v -ge 0 -and $v -le 65535) { $vParts[$i] = $v }
    }
  }
}
$version4 = $vParts -join '.'

# 转义：上面已禁止双引号与换行；路径反斜杠直接用于 Inno 字符串。
$iss = [IO.File]::ReadAllText($TemplatePath, [Text.Encoding]::UTF8)
$replacements = [ordered]@{
  "@@PLUGIN_ID@@" = $pluginId
  "@@PLUGIN_NAME@@" = $pluginName
  "@@PLUGIN_VERSION@@" = $pluginVersion
  "@@PLUGIN_AUTHOR@@" = $pluginAuthor
  "@@PLUGIN_URL@@" = $pluginUrl
  "@@PLUGIN_GUID@@" = $pluginGuid
  "@@PAYLOAD_DIR@@" = $PluginRoot
  "@@OUTPUT_DIR@@" = $outDirPath
  "@@OUTPUT_BASE@@" = $outputBase
  "@@ICON_PATH@@" = $iconPath
  "@@LICENSE_PATH@@" = $licensePath
  "@@ARCH_ALLOWED@@" = $archAllowed
  "@@ARCH_MODE@@" = $archMode
  "@@SHORTCUT_RELATIVE@@" = $shortcutRel
  "@@SHORTCUT_WORKING_DIR@@" = $shortcutWork
  "@@SHORTCUT_NAME@@" = $shortcutName
  "@@HAS_SHORTCUT@@" = "$hasShortcut"
  "@@HAS_LICENSE@@" = "$hasLicense"
  "@@VERSION4@@" = $version4
}
foreach ($key in $replacements.Keys) { $iss = $iss.Replace($key, [string]$replacements[$key]) }
if ($iss -match '@@[A-Z0-9_]+@@') { throw "模板仍有未替换的占位符：$($Matches[0])" }

$tempRoot = Join-Path $env:TEMP ("fy-plugin-installer-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
$issPath = Join-Path $tempRoot "$outputBase.iss"
[IO.File]::WriteAllText($issPath, $iss, $Utf8Bom)
Copy-Item -LiteralPath $IslSource -Destination (Join-Path $tempRoot "ChineseSimplified.isl") -Force
$isccPath = Resolve-IsccPath
Write-Host "生成插件安装器：$pluginId v$pluginVersion" -ForegroundColor Cyan
Write-Host "  名称：$pluginName"
Write-Host "  安装目标：%APPDATA%\feiyang\Feiyang Pet\plugins\$pluginId"
Write-Host "  AppId：{$pluginGuid}"
Write-Host "  平台：$($windowsPlatforms -join ', ') -> ArchitecturesAllowed=$archAllowed"
Write-Host "  快捷方式：$(if ($hasShortcut -eq 1) { $shortcutName + ' -> ' + $shortcutRel } else { '无（纯插件）' })"
Write-Host "  许可文件：$(if ($hasLicense -eq 1) { $licensePath } else { '无' })"
Write-Host "  ISCC：$isccPath"
try {
  & $isccPath /Qp $issPath
  if ($LASTEXITCODE -ne 0) { throw "ISCC 编译失败（退出码 $LASTEXITCODE）。" }
  $exePath = Join-Path $outDirPath "$outputBase.exe"
  if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) { throw "ISCC 未产出预期文件：$exePath" }
  if ($KeepGenerated) {
    Copy-Item -LiteralPath $issPath -Destination (Join-Path $outDirPath "$outputBase.iss") -Force
  }
  $info = Get-Item -LiteralPath $exePath
  $sha = (Get-FileHash -LiteralPath $exePath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Host ""
  Write-Host "插件安装器已生成：" -ForegroundColor Green
  Write-Host "  EXE:    $exePath"
  Write-Host "  Size:   $($info.Length) bytes"
  Write-Host "  SHA256: $sha"
  [pscustomobject]@{ PluginId = $pluginId; Version = $pluginVersion; Exe = $exePath; Size = $info.Length; Sha256 = $sha; AppId = "{$pluginGuid}"; HasShortcut = ($hasShortcut -eq 1); Platforms = ($windowsPlatforms -join ',') }
} finally {
  if (-not $KeepGenerated) {
    try { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  } else {
    try { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  }
}
