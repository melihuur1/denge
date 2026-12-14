# Aşama 5.0: Android 7.x (API 24–25, adaptive icon yok) için ic_launcher.png
# dosyalarını ve isteğe bağlı 512 px mağaza simgesini üretir. Ek paket
# kullanılmaz (Windows GDI+). Geometri res/drawable/ic_launcher_foreground.xml
# ile birebir aynıdır (108 birimlik tuval; işaret origin 27, kenar 54); asıl
# kaynak o vektör dosyasıdır, değişirse bu betik de güncellenmelidir.
#
# Kullanım (mobile/ klasöründen):
#   powershell -NoProfile -File tool/generate_launcher_png.ps1 [-StoreIcon <yol.png>]
param(
  [string]$ResDir = (Join-Path $PSScriptRoot '..\android\app\src\main\res'),
  [string]$StoreIcon
)
Add-Type -AssemblyName System.Drawing

function New-Color([string]$hex) { [System.Drawing.ColorTranslator]::FromHtml($hex) }
$navy = New-Color '#0B1224'      # DengeColors.background
$surface = New-Color '#131D36'   # DengeColors.surface
$light = New-Color '#EEF2FC'     # DengeColors.textPrimary
$orange = New-Color '#FFB85C'    # DengeColors.playerY
$cyan = New-Color '#36D9F5'      # DengeColors.playerX
$green = New-Color '#43D9A0'     # DengeColors.goal

function New-RoundRect([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
  $p = New-Object System.Drawing.Drawing2D.GraphicsPath
  $d = 2 * $r
  $p.AddArc($x, $y, $d, $d, 180, 90)
  $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
  $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
  $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
  $p.CloseFigure()
  return $p
}

function New-Pen([System.Drawing.Color]$c, [single]$w, [bool]$round) {
  $pen = New-Object System.Drawing.Pen $c, $w
  if ($round) {
    $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
  }
  return $pen
}

function Fill-Circle($g, [System.Drawing.Color]$c, [single]$cx, [single]$cy, [single]$r) {
  $b = New-Object System.Drawing.SolidBrush $c
  $g.FillEllipse($b, $cx - $r, $cy - $r, 2 * $r, 2 * $r)
  $b.Dispose()
}

# Logo işaretini 108 birimlik tuval koordinatlarında çizer.
function Draw-Mark($g) {
  $frame = New-RoundRect 28.7 28.7 50.6 50.6 12.96
  $fill = New-Object System.Drawing.SolidBrush $surface
  $g.FillPath($fill, $frame)
  $pen = New-Pen $light 3.4 $false
  $g.DrawPath($pen, $frame)
  $pen.Dispose()
  $pen = New-Pen $orange 6.4 $true; $g.DrawLine($pen, [single]54, [single]38.34, [single]54, [single]69.66); $pen.Dispose()
  $pen = New-Pen $cyan 6.4 $true; $g.DrawLine($pen, [single]38.34, [single]54, [single]69.66, [single]54); $pen.Dispose()
  Fill-Circle $g $surface 54 54 8.1
  Fill-Circle $g $light 54 54 5.67
  $pen = New-Pen $green 2.4 $false
  $g.DrawEllipse($pen, [single](68.31 - 3.51), [single](39.69 - 3.51), [single]7.02, [single]7.02)
  $pen.Dispose()
  $fill.Dispose()
  $frame.Dispose()
}

# $tile: true → kenar payı ve yuvarlatılmış kare zemin (eski başlatıcılar);
# false → tam kare lacivert zemin (mağaza simgesi; Play kendi maskesini uygular).
# Görünen pencere tuvalin [w0, w0+span] aralığıdır.
function Save-Icon([int]$size, [string]$path, [bool]$tile, [single]$w0, [single]$span) {
  $bmp = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.Clear([System.Drawing.Color]::Transparent)
  $bg = New-Object System.Drawing.SolidBrush $navy
  if ($tile) {
    $m = [single]($size / 24.0)
    $rect = New-RoundRect $m $m ($size - 2 * $m) ($size - 2 * $m) (($size - 2 * $m) * 0.22)
    $g.FillPath($bg, $rect)
    $rect.Dispose()
    $inner = $size - 2 * $m
    $k = $inner / $span
    $g.TranslateTransform($m, $m)
  } else {
    $g.FillRectangle($bg, 0, 0, $size, $size)
    $k = $size / $span
  }
  $g.ScaleTransform($k, $k)
  $g.TranslateTransform(-$w0, -$w0)
  Draw-Mark $g
  $bg.Dispose()
  $g.Dispose()
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  Write-Output ("{0,4} px  {1}" -f $size, $path)
}

$sizes = [ordered]@{ 'mipmap-mdpi' = 48; 'mipmap-hdpi' = 72; 'mipmap-xhdpi' = 96; 'mipmap-xxhdpi' = 144; 'mipmap-xxxhdpi' = 192 }
foreach ($dir in $sizes.Keys) {
  # Eski başlatıcılarda işaret, karonun ~%64'ü (tuvalin 12–96 aralığı).
  Save-Icon $sizes[$dir] (Join-Path $ResDir "$dir\ic_launcher.png") $true 12 84
}
if ($StoreIcon) {
  # Mağaza simgesi: başlatıcıda görünen 72 birimlik alan (18–90), 512 px.
  Save-Icon 512 $StoreIcon $false 18 72
}
