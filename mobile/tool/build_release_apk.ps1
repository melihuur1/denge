<#
Aşama 8.6: Denge'nin üretim imzalı universal release APK'sını derler ve doğrular.

Kullanım (herhangi bir klasörden):
  powershell -NoProfile -ExecutionPolicy Bypass -File mobile\tool\build_release_apk.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File mobile\tool\build_release_apk.ps1 -VerifyOnly

- İmzalama parolası gizli girişle sorulur (ekranda görünmez). Yalnızca bu
  sürecin ortamına DENGE_SIGNING_PASSWORD olarak konur ve derleme bitince
  silinir; dosyaya, komut argümanına veya günlüğe yazılmaz. Değişken önceden
  tanımlıysa (otomasyon) sorulmaz ve ona dokunulmaz.
- Gizli olmayan ayarlar mobile/android/key.properties dosyasından okunur
  (Git'e girmez; örnek: key.properties.example).
- -VerifyOnly: derlemeden yalnızca mevcut APK'yı doğrular.
- Doğrulama: apksigner (v2/v3 imza, tek imzalayan, debug sertifikası değil,
  sabitlenmiş sertifikayla aynı), aapt2 (paket adı, sürüm, min/target SDK,
  ABI'ler), uygulama içinde üretim sunucusu adresi. Ardından APK
  build/dist/denge-<sürüm>.apk olarak kopyalanır ve SHA-256 özeti yazılır.
Ayrıntı: mobile/docs/android-release-signing.md
#>
[CmdletBinding()]
param([switch]$VerifyOnly)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3

$mobileDir = Split-Path -Parent $PSScriptRoot
$androidDir = Join-Path $mobileDir 'android'
$apk = Join-Path $mobileDir 'build\app\outputs\flutter-apk\app-release.apk'
$distDir = Join-Path $mobileDir 'build\dist'
$productionServer = 'wss://denge.melihugur.com/ws'
$requiredAbis = @('arm64-v8a', 'armeabi-v7a', 'x86_64')
$packageName = 'com.melihuur1.denge'

function Write-Step([string]$text) { Write-Host "`n== $text" -ForegroundColor Cyan }
function Fail([string]$text) { throw "HATA: $text" }

# Yerel çıktılar ve değişken metinler yalnızca bu oturumda kullanılır;
# yerel komutların stderr çıktısı 5.1'de hata kaydına dönmesin diye
# yerel çağrılar 'Continue' altında yapılır.
function Invoke-Native([scriptblock]$block) {
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $block } finally { $ErrorActionPreference = $previous }
}

function Get-AndroidSdkDir {
  $localProps = Join-Path $androidDir 'local.properties'
  if (Test-Path $localProps) {
    foreach ($line in Get-Content $localProps) {
      if ($line -match '^\s*sdk\.dir\s*=\s*(.+)$') {
        $dir = $Matches[1].Trim() -replace '\\\\', '\' -replace '\\:', ':'
        if (Test-Path $dir) { return $dir }
      }
    }
  }
  foreach ($candidate in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk'))) {
    if ($candidate -and (Test-Path $candidate)) { return $candidate }
  }
  Fail 'Android SDK bulunamadı (local.properties sdk.dir, ANDROID_HOME).'
}

function Get-BuildTool([string]$fileName) {
  $root = Join-Path (Get-AndroidSdkDir) 'build-tools'
  $found = Get-ChildItem -Path $root -Directory |
    Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending |
    ForEach-Object { Join-Path $_.FullName $fileName } |
    Where-Object { Test-Path $_ } |
    Select-Object -First 1
  if (-not $found) { Fail "$fileName bulunamadı ($root)." }
  return $found
}

# --- Sürüm (pubspec.yaml) ---------------------------------------------------
$versionLine = Get-Content (Join-Path $mobileDir 'pubspec.yaml') -Encoding UTF8 |
  Where-Object { $_ -match '^version:\s*\S+' } | Select-Object -First 1
if (-not $versionLine) { Fail 'pubspec.yaml içinde version: satırı yok.' }
$pubspecVersion = ($versionLine -replace '^version:\s*', '').Trim()
$versionName, $versionCode = $pubspecVersion.Split('+')
Write-Host "Denge $versionName (versionCode $versionCode)"

# --- Derleme ------------------------------------------------------------------
if (-not $VerifyOnly) {
  Write-Step 'Üretim imzalı release APK derleniyor'
  $passwordSetHere = $false
  if (-not $env:DENGE_SIGNING_PASSWORD) {
    $secure = Read-Host -AsSecureString 'Denge imzalama parolası (yazarken görünmez)'
    if ($secure.Length -eq 0) { Fail 'Parola girilmedi.' }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
      $env:DENGE_SIGNING_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
      [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
      $secure.Dispose()
    }
    $passwordSetHere = $true
  }
  try {
    # Eski bir APK yeni derleme sanılmasın.
    if (Test-Path $apk) { Remove-Item $apk -Force }
    Push-Location $mobileDir
    try {
      Invoke-Native { & flutter build apk --release }
      $buildExit = $LASTEXITCODE
    } finally { Pop-Location }
    if ($buildExit -ne 0) { Fail "flutter build apk --release başarısız (çıkış kodu $buildExit)." }
  } finally {
    if ($passwordSetHere) { Remove-Item Env:\DENGE_SIGNING_PASSWORD -ErrorAction SilentlyContinue }
  }
}

# --- Doğrulama ----------------------------------------------------------------
if (-not (Test-Path $apk)) { Fail "APK bulunamadı: $apk" }

Write-Step 'apksigner ile imza doğrulaması'
$apksigner = Get-BuildTool 'apksigner.bat'
$signerOut = Invoke-Native { & $apksigner verify --verbose --print-certs $apk 2>&1 | ForEach-Object { "$_" } }
$signerExit = $LASTEXITCODE
$signerOut | Where-Object { $_ -match '^(Verifies|Verified using|Number of signers|Signer #1 certificate (DN|SHA-256))' } |
  ForEach-Object { Write-Host "  $_" }
if ($signerExit -ne 0 -or -not ($signerOut -contains 'Verifies')) { $signerOut; Fail 'apksigner doğrulaması başarısız.' }

function Get-SignerValue([string]$label) {
  $line = $signerOut | Where-Object { $_.StartsWith("${label}: ") } | Select-Object -First 1
  if (-not $line) { Fail "apksigner çıktısında '$label' yok." }
  return $line.Substring($label.Length + 2).Trim()
}
$signerCount = Get-SignerValue 'Number of signers'
$certDn = Get-SignerValue 'Signer #1 certificate DN'
$certSha = (Get-SignerValue 'Signer #1 certificate SHA-256 digest').ToUpperInvariant()
$v2 = Get-SignerValue 'Verified using v2 scheme (APK Signature Scheme v2)'
$v3 = Get-SignerValue 'Verified using v3 scheme (APK Signature Scheme v3)'

if ($signerCount -ne '1') { Fail "Tek imzalayan bekleniyordu, bulunan: $signerCount." }
if ($certDn -match 'CN=Android Debug') { Fail "APK debug sertifikasıyla imzalanmış ($certDn)." }
if ($v2 -ne 'true' -and $v3 -ne 'true') { Fail 'APK v2/v3 imza şemasıyla doğrulanmadı (Android 7.0+ için gerekli).' }

$pinFile = Join-Path $androidDir 'release-certificate.sha256'
$pinStatus = 'sabitlenmedi (android/release-certificate.sha256 yok)'
if (Test-Path $pinFile) {
  $pinned = Get-Content $pinFile | ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -First 1
  if (-not $pinned) { Fail 'release-certificate.sha256 boş.' }
  if ($pinned.Replace(':', '').ToUpperInvariant() -ne $certSha) {
    Fail "APK sabitlenmiş üretim sertifikasıyla imzalanmamış.`n  Beklenen: $pinned`n  Bulunan:  $certSha"
  }
  $pinStatus = 'sabitlenmiş sertifikayla AYNI'
}

Write-Step 'aapt2 ile paket bilgileri'
$aapt2 = Get-BuildTool 'aapt2.exe'
$badging = Invoke-Native { & $aapt2 dump badging $apk 2>&1 | ForEach-Object { "$_" } }
if ($LASTEXITCODE -ne 0) { Fail 'aapt2 dump badging başarısız.' }
$packageLine = $badging | Where-Object { $_ -like 'package:*' } | Select-Object -First 1
if ($packageLine -notmatch "name='([^']+)' versionCode='(\d+)' versionName='([^']+)'") { Fail 'package satırı okunamadı.' }
$apkPackage, $apkVersionCode, $apkVersionName = $Matches[1], $Matches[2], $Matches[3]
$minSdk = (($badging | Where-Object { $_ -match '^(min)?[sS]dkVersion:' } | Select-Object -First 1) -replace "[^0-9]", '')
$targetSdk = (($badging | Where-Object { $_ -like 'targetSdkVersion:*' } | Select-Object -First 1) -replace "[^0-9]", '')
$label = (($badging | Where-Object { $_ -like 'application-label:*' } | Select-Object -First 1) -replace "^application-label:'|'$", '')
$abis = @(([regex]::Matches((($badging | Where-Object { $_ -like 'native-code:*' }) -join ' '), "'([^']+)'")) |
  ForEach-Object { $_.Groups[1].Value })

if ($apkPackage -ne $packageName) { Fail "Paket adı $apkPackage (beklenen $packageName)." }
if ($apkVersionName -ne $versionName -or $apkVersionCode -ne $versionCode) {
  Fail "APK sürümü $apkVersionName+$apkVersionCode, pubspec $pubspecVersion."
}
$missingAbis = @($requiredAbis | Where-Object { $abis -notcontains $_ })
if ($missingAbis.Count -gt 0) { Fail "Universal APK değil; eksik ABI: $($missingAbis -join ', ')." }

Write-Step 'Üretim sunucusu adresi'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($apk)
try {
  $entry = $zip.GetEntry('lib/arm64-v8a/libapp.so')
  if (-not $entry) { Fail 'lib/arm64-v8a/libapp.so yok.' }
  $memory = New-Object System.IO.MemoryStream
  $stream = $entry.Open()
  try { $stream.CopyTo($memory) } finally { $stream.Dispose() }
  $latin1 = [System.Text.Encoding]::GetEncoding(28591).GetString($memory.ToArray())
} finally { $zip.Dispose() }
if ($latin1.IndexOf($productionServer, [StringComparison]::Ordinal) -lt 0) {
  Fail "Uygulama kodunda $productionServer bulunamadı."
}
Write-Host "  $productionServer uygulama kodunda mevcut."

# --- Dağıtım kopyası ------------------------------------------------------------
New-Item -ItemType Directory -Force $distDir | Out-Null
$distName = "denge-$versionName.apk"
$distApk = Join-Path $distDir $distName
Copy-Item $apk $distApk -Force
$fileSha = (Get-FileHash -Algorithm SHA256 $distApk).Hash.ToLowerInvariant()
$shaLine = "$fileSha  $distName"
[System.IO.File]::WriteAllText("$distApk.sha256", "$shaLine`n", (New-Object System.Text.UTF8Encoding($false)))
$sizeBytes = (Get-Item $distApk).Length

Write-Step 'Sonuç'
[pscustomobject][ordered]@{
  'APK'                  = $distApk
  'Boyut'                = ('{0:N1} MB ({1} bayt)' -f ($sizeBytes / 1MB), $sizeBytes)
  'APK SHA-256'          = $fileSha
  'Paket'                = $apkPackage
  'Etiket'               = $label
  'Sürüm'                = "$apkVersionName (versionCode $apkVersionCode)"
  'minSdk / targetSdk'   = "$minSdk / $targetSdk"
  'ABI'                  = ($abis -join ', ')
  'İmza şemaları'        = "v2=$v2, v3=$v3"
  'Sertifika'            = $certDn
  'Sertifika SHA-256'    = $certSha
  'Sabitleme'            = $pinStatus
} | Format-List
