<#
飞扬娘本地聊天插件安装器示例：用通用框架从已构建的聊天插件载荷生成安装器。

用法：
  powershell -ExecutionPolicy Bypass -File build_example.ps1 -PayloadDir <已构建的 feiyang_chat 载荷目录>

PayloadDir 里应有 feiyang_chat_bridge.exe、_internal\、app\ 与 README.md 等；本脚本会把示例自带的
plugin.json / installer.json 叠加到临时副本，再调用 ..\..\build_plugin_installer.ps1。
不会修改 PayloadDir 原目录，也不会把任何聊天应用二进制提交进仓库。
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$PayloadDir,
  [string]$OutputDir = "",
  [string]$Iscc = ""
)

$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Builder = Join-Path $Here "..\..\build_plugin_installer.ps1"
if (-not (Test-Path -LiteralPath $Builder -PathType Leaf)) { throw "找不到通用构建脚本：$Builder" }
if (-not [IO.Path]::IsPathRooted($PayloadDir)) { $PayloadDir = Join-Path (Get-Location).Path $PayloadDir }
if (-not (Test-Path -LiteralPath $PayloadDir -PathType Container)) { throw "PayloadDir 不存在：$PayloadDir" }
$PayloadDir = (Resolve-Path -LiteralPath $PayloadDir).Path
foreach ($required in @("feiyang_chat_bridge.exe", "_internal", "app\feiyang_pet.exe")) {
  $p = Join-Path $PayloadDir $required
  if (-not (Test-Path -LiteralPath $p)) {
    throw "PayloadDir 不是已构建的 feiyang_chat v0.6.0 载荷，缺少：$required"
  }
}
if ([string]::IsNullOrWhiteSpace($OutputDir)) { $OutputDir = Join-Path $Here "dist" }
if (-not [IO.Path]::IsPathRooted($OutputDir)) { $OutputDir = Join-Path (Get-Location).Path $OutputDir }

$stage = Join-Path $env:TEMP ("fy-chat-installer-example-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $stage -Force | Out-Null
try {
  Copy-Item -Path (Join-Path $PayloadDir "*") -Destination $stage -Recurse -Force
  # 示例目录里的这两个文件是已发布聊天插件的真实清单；载荷里若已带同名文件则覆盖为同一份。
  Copy-Item -LiteralPath (Join-Path $Here "plugin.json") -Destination (Join-Path $stage "plugin.json") -Force
  Copy-Item -LiteralPath (Join-Path $Here "installer.json") -Destination (Join-Path $stage "installer.json") -Force
  $buildArgs = @{
    PluginDir = $stage
    OutputDir = $OutputDir
    OutputBaseFilename = "FeiyangPet-Plugin-feiyang_chat-Setup-0.6.0"
  }
  if (-not [string]::IsNullOrWhiteSpace($Iscc)) { $buildArgs["Iscc"] = $Iscc }
  & $Builder @buildArgs
  if (-not $?) { throw "build_plugin_installer.ps1 执行失败。" }
} finally {
  if (Test-Path -LiteralPath $stage) {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
  }
}
