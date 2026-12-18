<#
.SYNOPSIS
    Draws Ringtone Maker's icon: a white phone with a music note and sound waves on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Ringtone-Maker.ico (16, 20, 24, 32, 40, 48, 64 and 256 pixels, each drawn at its own size so
    small ones stay sharp) and assets\Ringtone-Maker.png (256 pixels, for the README and About box). The tile
    fills the whole square, so the taskbar icon is full size and solid. The colour is read from
    $script:AccentColour in src\Ringtone-Maker.ps1 unless -Colour is given.

.EXAMPLE
    .\tools\Make-Icon.ps1

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour,
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $OutDir) { $OutDir = Join-Path $root 'assets' }
if (-not $Colour) {
    $text = [IO.File]::ReadAllText((Join-Path $root 'src\Ringtone-Maker.ps1'))
    if ($text -match "AccentColour\s*=\s*'(#[0-9A-Fa-f]{6})'") { $Colour = $Matches[1] } else { $Colour = '#00838F' }
}
Add-Type -AssemblyName System.Drawing

function New-RoundRect([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    if ($R -le 0.5) { $p.AddRectangle((New-Object Drawing.RectangleF $X, $Y, $W, $H)); return $p }
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $s = [single]$Size
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $top  = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 34), [Math]::Min(255, $base.G + 34), [Math]::Min(255, $base.B + 34))
    $small = $Size -le 24

    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($small) { $s * 0.16 } else { $s * 0.2 }
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $s, $s), $top, $base, 90.0
    $g.FillPath($brush, (New-RoundRect 0 0 $s $s $r))

    $white = [Drawing.Brushes]::White
    $ink = New-Object Drawing.SolidBrush $base

    # The phone: a white rounded upright card, a little left of centre when there's room for waves.
    $pw = if ($small) { $s * 0.50 } else { $s * 0.40 }
    $ph = if ($small) { $s * 0.78 } else { $s * 0.68 }
    $px = if ($small) { ($s - $pw) / 2 } else { $s * 0.20 }
    $py = ($s - $ph) / 2
    $g.FillPath($white, (New-RoundRect ([single]$px) ([single]$py) ([single]$pw) ([single]$ph) ([single]($pw * 0.18))))

    # A music note on the phone's screen, in the tile's colour.
    $cx = $px + $pw * 0.5
    $headW = $pw * 0.30; $headH = $pw * 0.24
    $hx = $cx - $pw * 0.20; $hy = $py + $ph * 0.62
    $g.FillEllipse($ink, [single]$hx, [single]$hy, [single]$headW, [single]$headH)
    $stemW = [Math]::Max(1.2, $pw * 0.075)
    $stemX = $hx + $headW - $stemW
    $stemTop = $py + $ph * 0.26
    $g.FillRectangle($ink, [single]$stemX, [single]$stemTop, [single]$stemW, [single]($hy + $headH * 0.5 - $stemTop))
    # The flag.
    $flag = New-Object Drawing.Drawing2D.GraphicsPath
    $fx = $stemX + $stemW * 0.5
    $flag.AddBezier([single]$fx, [single]$stemTop, [single]($fx + $pw * 0.30), [single]($stemTop + $ph * 0.05), [single]($fx + $pw * 0.28), [single]($stemTop + $ph * 0.16), [single]($fx + $pw * 0.18), [single]($stemTop + $ph * 0.24))
    $flag.AddBezier([single]($fx + $pw * 0.18), [single]($stemTop + $ph * 0.24), [single]($fx + $pw * 0.20), [single]($stemTop + $ph * 0.14), [single]($fx + $pw * 0.10), [single]($stemTop + $ph * 0.12), [single]$fx, [single]($stemTop + $ph * 0.10))
    $flag.CloseFigure()
    $g.FillPath($ink, $flag)

    # Sound waves to the right of the phone (big sizes only).
    if (-not $small) {
        $lw = $s * 0.05
        $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([single]$lw)
        $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
        $wy = $py + $ph * 0.5
        $waves = if ($Size -ge 40) { 2 } else { 1 }
        for ($i = 1; $i -le $waves; $i++) {
            $wr = $s * (0.10 + 0.11 * $i)
            $rect = New-Object Drawing.RectangleF ([single]($px + $pw - $wr + $s * 0.02)), ([single]($wy - $wr)), ([single](2 * $wr)), ([single](2 * $wr))
            $g.DrawArc($pen, $rect, [single]-38, [single]76)
        }
    }
    $g.Dispose()
    return $bmp
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$pngs = foreach ($sz in $sizes) {
    $img = New-IconImage $sz
    $ms = New-Object IO.MemoryStream
    $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    if ($sz -eq 256) { $img.Save((Join-Path $OutDir 'Ringtone-Maker.png'), [Drawing.Imaging.ImageFormat]::Png) }
    $img.Dispose()
    , $ms.ToArray()
}
# An .ico with a PNG for every size (Windows Vista and later read these).
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $len = $pngs[$i].Length
    $bw.Write([byte]($sz % 256)); $bw.Write([byte]($sz % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($pn in $pngs) { $bw.Write($pn) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir 'Ringtone-Maker.ico'), $out.ToArray())
Write-Output "Ringtone-Maker.ico ($($sizes -join ', ') px) and Ringtone-Maker.png in $OutDir, colour $Colour"
