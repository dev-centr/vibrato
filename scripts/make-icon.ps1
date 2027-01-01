<#
.SYNOPSIS
  Render Vibrato Start Menu / title-bar ICOs from the backgroundless #11 glyph.

.DESCRIPTION
  The DevHome grid keeps the tiled mark (`vibrato-mark.svg`). Windows Start
  Menu, taskbar, and the Vibrato title bar use `vibrato.ico`, built from the
  tile-less glyph at every size.
#>
param(
    [string]$IconsDir = ""
)

$ErrorActionPreference = "Stop"

if (-not $IconsDir) {
    $IconsDir = Join-Path $PSScriptRoot "..\app\assets\icons"
}
$IconsDir = (Resolve-Path -LiteralPath $IconsDir).Path

function Resolve-Magick {
    $cmd = Get-Command magick -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw "ImageMagick magick.exe is required to build vibrato.ico"
}

function Resolve-Inkscape {
    $candidates = @(
        "C:\Program Files\Inkscape\bin\inkscape.com",
        "C:\Program Files\Inkscape\bin\inkscape.exe"
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    $cmd = Get-Command inkscape -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Export-GlyphPng([string]$svg, [int]$size, [string]$png, [string]$inkscape, [string]$magick) {
    if ($inkscape) {
        & $inkscape $svg --export-type=png --export-filename=$png --export-width=$size --export-height=$size --export-background-opacity=0
        if ($LASTEXITCODE -ne 0) { throw "Inkscape failed for $svg at ${size}px" }
        return
    }
    & $magick -background none $svg -resize "${size}x${size}" $png
    if ($LASTEXITCODE -ne 0) { throw "ImageMagick failed for $svg at ${size}px" }
}

function Build-Ico([string]$svgName, [string]$icoName, [string]$work, [string]$inkscape, [string]$magick) {
    $svg = Join-Path $IconsDir $svgName
    if (-not (Test-Path -LiteralPath $svg)) { throw "Missing $svg" }
    $sizes = @(16, 24, 32, 48, 64, 128, 256)
    $pngs = @()
    foreach ($size in $sizes) {
        $png = Join-Path $work "$icoName-$size.png"
        Export-GlyphPng $svg $size $png $inkscape $magick
        $pngs += $png
    }
    $ico = Join-Path $IconsDir $icoName
    & $magick @pngs $ico
    if ($LASTEXITCODE -ne 0) { throw "Failed to write $ico" }
    Write-Host "Wrote $ico from $svgName"
}

$magick = Resolve-Magick
$inkscape = Resolve-Inkscape
$work = Join-Path $env:TEMP "vibrato-make-icon"
New-Item -ItemType Directory -Force -Path $work | Out-Null

Build-Ico "vibrato-glyph.svg" "vibrato.ico" $work $inkscape $magick
Build-Ico "vibrato-glyph.light.svg" "vibrato.light.ico" $work $inkscape $magick
