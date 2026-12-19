#requires -Version 7.0
<#
.SYNOPSIS
只读汇总 AIXML，并用同一 VI 的 pylv_extract 导出目录定位远距离指示器。
.EXAMPLE
pwsh -NoProfile -File .codex/review_vi.ps1 -AixmlPath $xml -BundleDirectory $bundle -AsJson
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$AixmlPath,
    [string]$BundleDirectory,
    [switch]$DecodeGbkLabels,
    [switch]$AsJson
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ReviewLabel([string]$Label) {
    # 部分中文 VI 的 GBK 字节被读取器当作 Latin-1。仅在显式指定时尝试还原显示名。
    if ($DecodeGbkLabels -and $Label -match '[\x80-\xff]' -and $Label -notmatch '[^\x00-\xff]') {
        $bytes = [Text.Encoding]::GetEncoding(28591).GetBytes($Label)
        $gbk = [Text.Encoding]::GetEncoding(936, [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ExceptionFallback)
        try { $Label = $gbk.GetString($bytes) } catch [Text.DecoderFallbackException] { }
    }
    return $Label.Replace('\2C', ',').Replace('\3A', ':')
}

function Read-ReviewXml([string]$Path) {
    $file = Get-Item -LiteralPath $Path
    $doc = [Xml.XmlDocument]::new()
    $doc.XmlResolver = $null
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = 'Prohibit'
    $reader = [Xml.XmlReader]::Create($file.FullName, $settings)
    try { $doc.Load($reader) } finally { $reader.Dispose() }
    return $doc
}

function Get-ReviewBounds($Element) {
    $box = $Element.SelectSingleNode('./bounds')
    if (!$box -or $box.InnerText -notmatch '^\(\s*(-?\d+),\s*(-?\d+),\s*(-?\d+),\s*(-?\d+)\s*\)$') { return }
    $left = [int]$Matches[2]
    $right = [int]$Matches[4]
    if ($right -gt $left) { return [pscustomobject]@{ Left=$left; Right=$right } }
}

$vi = (Read-ReviewXml $AixmlPath).DocumentElement
if ($vi.LocalName -ne 'VI') { throw '请提供 AIXML 的 VI 文档，不能直接传入二进制 VI 或提取包的主 XML。' }
$counts = [ordered]@{}
foreach ($tag in 'Node','Call','Structure','Constant','Tunnel','Control','Indicator') {
    $counts[$tag] = $vi.SelectNodes(".//$tag").Count
}
$counts['ForLoops'] = $vi.SelectNodes('.//Structure[@_name="For Loop"]').Count
$counts['FormulaNodes'] = $vi.SelectNodes('.//Node[@_name="Formula Node"]').Count
$counts['Core'] = $counts.Node + $counts.Call + $counts.Structure
$points = [Collections.Generic.List[object]]::new()
$unresolved = [Collections.Generic.List[string]]::new()
$threshold = $null
$top = $vi.SelectNodes('./Indicator')
if ($BundleDirectory) {
    $name = $vi.GetAttribute('_name')
    if (!$name -or $name -ne [IO.Path]::GetFileName($name)) { throw '需要带文件名的同版 VI 导出。' }
    $stem = [IO.Path]::GetFileNameWithoutExtension($name)
    $bd = (Read-ReviewXml (Join-Path $BundleDirectory "$($stem)_BDHb.xml")).SelectSingleNode('/*/root')
    $fp = (Read-ReviewXml (Join-Path $BundleDirectory "$($stem)_FPHb.xml")).SelectSingleNode('/*/root/paneHierarchy')
    if (!$bd -or !$fp) { throw '无法识别导出包的顶层框图或前面板。' }

    # 面板对象的 UID 与框图端子不同，经 fPDCO 的 ddo 映射到 AIXML。
    $ids = @{}
    foreach ($panel in $fp.SelectNodes('./zPlaneList/*[@class="fPDCO"][ddo]')) {
        $ids[$panel.GetAttribute('uid')] = $panel.SelectSingleNode('ddo').GetAttribute('uid')
    }
    $boxes = @{}
    foreach ($item in $bd.SelectNodes('./zPlaneList/*[bounds][termList]')) {
        $box = Get-ReviewBounds $item
        if ($box) { $boxes[$item.GetAttribute('uid')] = $box }
    }
    foreach ($term in $bd.SelectNodes('./nodeList/*[@class="sRN"]/termList/*[@class="fPTerm"][dco]')) {
        $id = $ids[$term.SelectSingleNode('dco').GetAttribute('uid')]
        $box = Get-ReviewBounds $term
        if ($id -and $box) { $boxes[$id] = $box }
    }
    if (!$boxes.Count) { throw '没有可定位的对象，请核对导出版本。' }
    $width = ($boxes.Values.Right | Measure-Object -Maximum).Maximum - ($boxes.Values.Left | Measure-Object -Minimum).Minimum
    $threshold = [Math]::Max(240.0, [Math]::Ceiling($width / 3))

    # 线名是网络标识，不推断点号左侧就是源 UID。只匹配同层唯一驱动。
    $drivers = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($out in $vi.SelectNodes('./*[@outputs] | ./Structure/Tunnel[@outputs] | ./Structure/ShiftReg/Right[@outputs]')) {
        $owner = $out
        while ($owner.ParentNode -ne $vi) { $owner = $owner.ParentNode }
        if ($owner.LocalName -eq 'Structure' -and $out.LocalName -eq 'Tunnel' -and $out.GetAttribute('_id') -notmatch '^Out') { continue }
        foreach ($pair in $out.GetAttribute('outputs').Split(',')) {
            $parts = $pair.Split(':', 2)
            if ($parts.Count -ne 2 -or !$parts[1].Trim()) { continue }
            $net = $parts[1].Trim()
            if ($drivers.ContainsKey($net)) { $drivers[$net] = '' }
            else { $drivers[$net] = $owner.GetAttribute('uid') }
        }
    }
    foreach ($indicator in $top) {
        $id = $indicator.GetAttribute('uid')
        $net = ($indicator.GetAttribute('inputs') -replace '^value:', '').Trim()
        if (!$net -or !$drivers.ContainsKey($net) -or !$drivers[$net] -or !$boxes[$drivers[$net]] -or !$boxes[$id]) {
            $unresolved.Add($id)
            continue
        }
        $src = $boxes[$drivers[$net]]
        $dst = $boxes[$id]
        $gap = [Math]::Max(0, [Math]::Max(($dst.Left - $src.Right), ($src.Left - $dst.Right)))
        $points.Add([pscustomobject]@{
            Indicator=Get-ReviewLabel $indicator.GetAttribute('_name'); Uid=$id; SourceUid=$drivers[$net]
            GapPx=$gap; Review=($gap -ge $threshold)
        })
    }
}
$report = [pscustomobject]@{
    VI=$vi.GetAttribute('_name'); Counts=$counts; TopIndicators=$top.Count
    LayoutRequested=[bool]$BundleDirectory; Measured=$points.Count; UnresolvedUids=$unresolved.ToArray()
    NestedIndicators=($counts.Indicator - $top.Count); ReviewGapPx=$threshold
    Points=@($points | Sort-Object -Property @{Expression='GapPx';Descending=$true},Uid)
}
if ($AsJson) { $report | ConvertTo-Json -Depth 5; return }
"$($report.VI)  核心 $($counts.Core)（图元 $($counts.Node)、调用 $($counts.Call)、结构 $($counts.Structure)），For $($counts.ForLoops)，常量 $($counts.Constant)，隧道 $($counts.Tunnel)"
if (!$BundleDirectory) { '仅统计结构。未提供提取目录，未检查布局。'; return }
"已定位 $($points.Count)/$($top.Count) 个顶层指示器。结构内另有 $($report.NestedIndicators) 个。"
if ($unresolved.Count) { "无法定位的指示器 UID：$($unresolved -join ', ')" }
"水平间距达到 $threshold px 时提示复核。间距不代表实际线长，仍需检查渲染图。"
$report.Points | Format-Table Indicator,Uid,SourceUid,GapPx,Review -AutoSize
