#requires -Version 7.0
<#
在 PowerShell 7 中运行。若有多个版本或 LabVIEW 未运行，请显式传入 -InstallRoot。
使用非默认插件位置时，-AddonsRoot 可传入完整的目录列表。
更新工具包后重新生成，并以相同 installRoot 调用 lvai_palette_index(refresh=true)。
#>
using namespace System.IO
using namespace System.Collections.Generic

[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$InstallRoot,
    [ValidateNotNullOrEmpty()][string[]]$AddonsRoot = @("$env:ProgramFiles\NI\LVAddons")
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$index = Join-Path $PSScriptRoot 'labview_vi_index.md'
$order = [StringComparer]::OrdinalIgnoreCase
$seenFiles = [HashSet[string]]::new($order)
$seenDirs = [HashSet[string]]::new($order)
$rows = [List[string]]::new()
$containers = [List[string]]::new()
$warnings = [List[string]]::new()
$header = [List[string]]::new()

function Get-LabViewInfo([string]$exe) {
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
    if ($info.ProductName -notmatch 'LabVIEW' -or !$info.ProductVersion) {
        throw "无法确认 LabVIEW 版本 $exe"
    }
    $reader = [BinaryReader]::new([File]::OpenRead($exe))
    try {
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550) { throw "无效的 PE 文件 $exe" }
        $bits = switch ($reader.ReadUInt16()) {
            0x014c { 32 }
            0x8664 { 64 }
            0xaa64 { 64 }
            default { throw "无法识别安装位数 $exe" }
        }
        return "$($info.ProductVersion) · $bits 位"
    } finally { $reader.Dispose() }
}

function Read-Library([string]$source, [string]$root) {
    $before = $rows.Count
    $llbBefore = $containers.Count
    $warnBefore = $warnings.Count
    $empty = $false
    $pending = [Stack[object]]::new()
    $pending.Push(@($root, $root))
    while ($pending.Count) {
        $path, $physical = $pending.Pop()
        try {
            $dir = [DirectoryInfo]::new($physical)
            # 记录物理目录以阻止链接循环，索引行保留从库根目录出发的路径。
            if ($dir.LinkTarget) { $dir = $dir.ResolveLinkTarget($true) }
            if (!$seenDirs.Add([Path]::TrimEndingDirectorySeparator($dir.FullName))) { continue }
            $entries = $dir.GetFileSystemInfos()
            if ($path -eq $root -and !$entries.Length) { $empty = $true }
        } catch {
            $reason = $_.Exception.GetBaseException()
            $kind = if ($reason -is [DirectoryNotFoundException]) { '目录缺失' } else { '访问失败' }
            $message = "$kind $path — $($reason.Message)"
            if ($source -eq 'vi.lib') { throw $message }
            $warnings.Add($message)
            continue
        }
        $children = [List[string]]::new()
        foreach ($item in $entries) {
            if ($item -is [DirectoryInfo]) {
                $children.Add($item.Name)
                continue
            }
            if ($item.Extension -notin '.vi', '.vim', '.llb') { continue }
            $key = $item.FullName
            if ($item.LinkTarget) {
                try {
                    $target = $item.ResolveLinkTarget($true)
                    if (!$target.Exists) { throw '文件链接目标不可用' }
                    $key = $target.FullName
                } catch {
                    $message = "链接读取失败 $($item.FullName) — $($_.Exception.Message)"
                    if ($source -eq 'vi.lib') { throw $message }
                    $warnings.Add($message)
                    continue
                }
            }
            if (!$seenFiles.Add($key)) { continue }
            $rel = [Path]::GetRelativePath($root, [Path]::Combine($path, $item.Name)).Replace('\','/')
            if ($item.Extension -eq '.llb') {
                $containers.Add("$source`t$rel")
                continue
            }
            $status = '待核实'
            if ($rel -match '(^|/)(Private|_[^/]*)/') { $status += '（Private 或下划线目录）' }
            $rows.Add("$source`t$rel`t$status")
        }
        $children.Sort($order)
        for ($j = $children.Count - 1; $j -ge 0; $j--) {
            $pending.Push(@([Path]::Combine($path, $children[$j]), [Path]::Combine($dir.FullName, $children[$j])))
        }
    }
    $count = $rows.Count - $before
    if ($source -eq 'vi.lib' -and !$count) { throw "核心库没有独立 VI/VIM 文件 $root" }
    $state = if ($warnings.Count -gt $warnBefore) { '有扫描警告' }
             elseif ($empty) { '空目录' }
             elseif (!$count) { '无新增候选' }
             else { '完成' }
    if ($empty) { $warnings.Add("空目录 $root") }
    $header.Add("| $source | $($root.Replace('\','/')) | $count | $($containers.Count - $llbBefore) | $state |")
}

if (!$InstallRoot) {
    $running = @(Get-Process -Name LabVIEW -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Path | Where-Object { $_ } | Sort-Object -Unique)
    if ($running.Count -ne 1) { throw '无法唯一确定运行中的 LabVIEW，请指定 -InstallRoot。' }
    $InstallRoot = Split-Path -Parent $running[0]
}
$InstallRoot = [Path]::GetFullPath($InstallRoot, $PWD.Path)
$version = Get-LabViewInfo (Join-Path $InstallRoot 'LabVIEW.exe')
$header.Add("# LabVIEW 本地组件索引 · $version")
$header.Add('')
$header.Add("安装目录 $($InstallRoot.Replace('\','/'))")
$header.Add('')
$header.Add('| 来源 | 根目录 | 独立 VI/VIM | LLB 容器 | 扫描状态 |')
$header.Add('| --- | --- | ---: | ---: | --- |')
foreach ($lib in 'vi.lib','user.lib','instr.lib') {
    Read-Library $lib (Join-Path $InstallRoot $lib)
}
for ($i = 0; $i -lt $AddonsRoot.Count; $i++) {
    $label = if (!$i) { 'LVAddons' } else { "LVAddons-$($i+1)" }
    Read-Library $label ([Path]::GetFullPath($AddonsRoot[$i], $PWD.Path))
}
$rows.Sort($order)
$containers.Sort($order)
$header.Add('')
$header.Add("共 $($rows.Count) 个候选文件。可见性、平台兼容性、依赖和许可需另行核实。")
$header.Add('')
$header.Add('## 扫描警告')
$header.Add('')
if (!$warnings.Count) { $header.Add('无') }
foreach ($warning in $warnings) { $header.Add("- $($warning.Replace('\','/'))") }
$header.Add('')
$header.Add("## LLB 容器文件（$($containers.Count) 个，未枚举内部成员）")
$header.Add('')
$header.Add('~~~tsv')
$header.Add("来源`t相对路径")
$header.AddRange($containers)
$header.Add('~~~')
$header.Add('')
$header.Add('## 独立 VI/VIM 候选')
$header.Add('')
$header.Add('~~~tsv')
$header.Add("来源`t相对路径`t可见性")

# 同目录暂存，严格解码并校验行数后一次替换。任何扫描或写入错误均不清空旧索引。
$temp = Join-Path $PSScriptRoot ([Path]::GetRandomFileName())
try {
    $writer = [StreamWriter]::new($temp, $false, $utf8)
    try {
        foreach ($line in $header) { $writer.WriteLine($line) }
        foreach ($row in $rows) { $writer.WriteLine($row) }
        $writer.WriteLine('~~~')
    } finally { $writer.Dispose() }
    $decoded = $utf8.GetString([File]::ReadAllBytes($temp))
    if (($decoded.Split("`n").Length - 1) -ne ($header.Count + $rows.Count + 1)) {
        throw '索引行数校验失败'
    }
    [File]::Move($temp, $index, $true)
} finally {
    if ([File]::Exists($temp)) { [File]::Delete($temp) }
}
Write-Output "已生成 $index，共 $($rows.Count) 个候选，$($containers.Count) 个 LLB 容器，$($warnings.Count) 条警告。"
