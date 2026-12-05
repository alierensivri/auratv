$ErrorActionPreference = 'Stop'

$flRoot = "D:\DevTools\flutter"
$dartAot = "$flRoot\bin\cache\dart-sdk\bin\dartaotruntime.exe"
$feSnap = "$flRoot\bin\cache\dart-sdk\bin\snapshots\frontend_server_aot.dart.snapshot"
$patchedSdk = "$flRoot\bin\cache\artifacts\engine\common\flutter_patched_sdk_product"
$genSnap = "$flRoot\bin\cache\artifacts\engine\windows-x64-release\gen_snapshot.exe"
$fullIconsFont = "$flRoot\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf"

$projDir = "C:\Users\Ali Eren\.gemini\antigravity\scratch\auratv"
$outDir = "$projDir\build\fast_windows"
$distDir = "$projDir\dist\AuraTV-PC"

New-Item -ItemType Directory -Force -Path $outDir | Out-Null

# İlk kez çalışıyorsa temel C++ motor ve DLL kabuğunu kopyala
if (-not (Test-Path "$distDir\auratv.exe")) {
    $seedSource = "C:\Users\Ali Eren\Downloads\AuraTV-Windows-x64-Portable"
    if (-not (Test-Path "$seedSource\auratv.exe")) {
        throw "Temel auratv.exe kabuğu bulunamadı: $seedSource"
    }
    New-Item -ItemType Directory -Force -Path $distDir | Out-Null
    Copy-Item -Path "$seedSource\*" -Destination $distDir -Recurse -Force
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
Set-Location -LiteralPath $projDir

# Windows Dart-FFI eklentilerinin (path_provider_windows, flutter_secure_storage_windows,
# windows_file_picker, wakelock_plus) kayıt dosyasını doğrula ve derlemeye dahil et!
$registrantFile = "$projDir\.dart_tool\flutter_build\dart_plugin_registrant.dart"
if (-not (Test-Path $registrantFile)) {
    $env:PUB_CACHE = "D:\DevTools\pub-cache"
    & "$flRoot\bin\flutter.bat" pub get
}

$feArgs = @(
  $feSnap,
  "--sdk-root", $patchedSdk,
  "--target=flutter",
  "--no-print-incremental-dependencies",
  "-Ddart.vm.profile=false",
  "-Ddart.vm.product=true",
  "--aot",
  "--tfa",
  "--target-os", "windows",
  "--packages", "$projDir\.dart_tool\package_config.json",
  "--output-dill", "$outDir\app.dill"
)
if (Test-Path $registrantFile) {
    $regUri = ([System.Uri]$registrantFile).AbsoluteUri
    $feArgs += @(
      "--source", $regUri,
      "--source", "package:flutter/src/dart_plugin_registrant.dart",
      "-Dflutter.dart_plugin_registrant=$regUri"
    )
}
$feArgs += "package:auratv/main.dart"

& $dartAot @feArgs
if ($LASTEXITCODE -ne 0) { throw "Dart AOT derlemesi başarısız oldu ($LASTEXITCODE)" }

& $genSnap `
  --deterministic `
  --snapshot_kind=app-aot-elf `
  --elf="$outDir\app.so" `
  "$outDir\app.dill"
if ($LASTEXITCODE -ne 0) { throw "gen_snapshot başarısız oldu ($LASTEXITCODE)" }

# Açık auratv.exe yoksa doğrudan hedef klasörleri yerinde güncelle
$targets = @(
    $distDir,
    "C:\Users\Ali Eren\Downloads\AuraTV-Windows-x64-Portable",
    "C:\Users\Ali Eren\Downloads\AuraTV-Windows-x64-Portable (1)"
)

foreach ($t in $targets) {
    if (Test-Path "$t\data") {
        try {
            Get-ChildItem -LiteralPath "$t\data" -Filter "app.so.old*" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            if (Test-Path "$t\data\app.so") {
                try {
                    Copy-Item -LiteralPath "$outDir\app.so" -Destination "$t\data\app.so" -Force -ErrorAction Stop
                } catch {
                    # Uygulama açıksa benzersiz eski adla kenara alıp yenisini yerine koy!
                    $stamp = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                    Move-Item -LiteralPath "$t\data\app.so" -Destination "$t\data\app.so.old.$stamp" -Force -ErrorAction Stop
                    Copy-Item -LiteralPath "$outDir\app.so" -Destination "$t\data\app.so" -Force -ErrorAction Stop
                }
            } else {
                Copy-Item -LiteralPath "$outDir\app.so" -Destination "$t\data\app.so" -Force -ErrorAction Stop
            }
            if (Test-Path $fullIconsFont) {
                New-Item -ItemType Directory -Force -Path "$t\data\flutter_assets\fonts" | Out-Null
                Copy-Item -LiteralPath $fullIconsFont -Destination "$t\data\flutter_assets\fonts\MaterialIcons-Regular.otf" -Force -ErrorAction SilentlyContinue
            }
            Write-Output "Güncellendi: $t\auratv.exe"
        } catch {
            Write-Output "Atlandı (uygulama şu an açık olabilir): $t"
        }
    }
}

$sw.Stop()
Write-Output ("Yerel PC sürümü {0:N1} saniyede güncellendi!" -f $sw.Elapsed.TotalSeconds)

# --- Windows Güvenlik Duvarı (LAN Uzaktan Kumanda & Relay TCP/UDP 49225) Kontrolü ---
$ruleTcpName = "AuraTV LAN Remote TCP 49225"
$ruleUdpName = "AuraTV LAN Discovery UDP 49226"
$exePath = "$distDir\auratv.exe"

$existingTcp = Get-NetFirewallRule -DisplayName $ruleTcpName -ErrorAction SilentlyContinue
$existingUdp = Get-NetFirewallRule -DisplayName $ruleUdpName -ErrorAction SilentlyContinue
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (($null -ne $existingTcp -and $existingTcp.Enabled -eq 'True') -and ($null -ne $existingUdp -and $existingUdp.Enabled -eq 'True')) {
    Write-Output "[FIREWALL OK] Windows Güvenlik Duvarı kuralları aktif (TCP 49225/49221 & UDP 49226/49222)."
} elseif ($isAdmin) {
    if ($null -eq $existingTcp) {
        New-NetFirewallRule -DisplayName $ruleTcpName -Direction Inbound -Action Allow -Protocol TCP -LocalPort 49225,49221 -Profile Private,Domain | Out-Null
    } else {
        Enable-NetFirewallRule -DisplayName $ruleTcpName | Out-Null
    }
    if ($null -eq $existingUdp) {
        New-NetFirewallRule -DisplayName $ruleUdpName -Direction Inbound -Action Allow -Protocol UDP -LocalPort 49226,49222 -Profile Private,Domain | Out-Null
    } else {
        Enable-NetFirewallRule -DisplayName $ruleUdpName | Out-Null
    }
    if (Test-Path $exePath) {
        $exeRuleName = "AuraTV Executable Inbound"
        if ($null -eq (Get-NetFirewallRule -DisplayName $exeRuleName -ErrorAction SilentlyContinue)) {
            New-NetFirewallRule -DisplayName $exeRuleName -Direction Inbound -Action Allow -Program $exePath -Profile Private,Domain | Out-Null
        }
    }
    Write-Output "[FIREWALL AÇILDI] Yönetici yetkisiyle TCP 49225/49221, UDP 49226/49222 ve auratv.exe gelen bağlantı kuralları eklendi."
} else {
    $oneLiner = "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -Command `"New-NetFirewallRule -DisplayName ''AuraTV LAN Remote TCP 49225'' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 49225,49221 -Profile Private,Domain; New-NetFirewallRule -DisplayName ''AuraTV LAN Discovery UDP 49226'' -Direction Inbound -Action Allow -Protocol UDP -LocalPort 49226,49222 -Profile Private,Domain`"' "
    Write-Output "[FIREWALL UYARISI] TCP/UDP 49225 gelen bağlantı kuralı henüz tanımlı değil (yönetici yetkisi yok)."
    Write-Output "Telefon -> Windows PC bağlantısı engellenirse şu tek satırlık PowerShell komutunu çalıştırın:"
    Write-Output $oneLiner
}
