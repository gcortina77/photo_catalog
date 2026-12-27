<#
.SYNOPSIS
  Crea il pacchetto portatile di Catalogo foto per Windows.

.DESCRIPTION
  Scarica Node.js ufficiale da nodejs.org (una volta sola: resta in pacchetto\cache),
  ne verifica l'impronta SHA-256 con SHASUMS256.txt, e produce
  pacchetto\dist\CatalogoFoto-<versione>-win-x64.zip con dentro:
    Avvia.bat, LEGGIMI.txt, app\, runtime\node.exe, estensione-facebook\, dati\LEGGIMI.txt
  Database e miniature personali NON vengono mai inclusi.
  La versione viene da app\package.json.

.PARAMETER NodeVersion
  Versione di Node.js da includere, per esempio v24.19.0 (serve almeno la 22.5).

.PARAMETER Prova
  Dopo aver creato lo zip lo estrae in una cartella temporanea, avvia il server su una
  porta libera e controlla che la pagina risponda.

.EXAMPLE
  .\pacchetto\build.ps1
.EXAMPLE
  .\pacchetto\build.ps1 -NodeVersion v24.20.0 -Prova
#>
param(
  [string]$NodeVersion = 'v24.19.0',
  [switch]$Prova
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest e' molto piu' veloce senza barra

$radice  = Split-Path -Parent $PSScriptRoot
$cache   = Join-Path $PSScriptRoot 'cache'
$dist    = Join-Path $PSScriptRoot 'dist'
$lavoro  = Join-Path $PSScriptRoot 'lavoro'

if ($NodeVersion -notmatch '^v\d+\.\d+\.\d+$') {
  throw "NodeVersion deve avere la forma v24.19.0 (ricevuto: $NodeVersion)"
}
$v = [version]$NodeVersion.Substring(1)
if ($v -lt [version]'22.5.0') { throw "Serve Node.js 22.5 o successivo (node:sqlite)" }

$versione = (Get-Content (Join-Path $radice 'app\package.json') -Raw | ConvertFrom-Json).version
$nomePacchetto = "CatalogoFoto-$versione-win-x64"
Write-Host "Catalogo foto $versione con Node.js $NodeVersion" -ForegroundColor Cyan

# --- 1. Node.js: scarica e verifica -------------------------------------------------
New-Item -ItemType Directory -Force $cache | Out-Null
$nomeNode = "node-$NodeVersion-win-x64"
$zipNode  = Join-Path $cache "$nomeNode.zip"
$baseUrl  = "https://nodejs.org/dist/$NodeVersion"

$shasums = Join-Path $cache "SHASUMS256-$NodeVersion.txt"
if (-not (Test-Path $shasums)) {
  Write-Host "Scarico SHASUMS256.txt..."
  Invoke-WebRequest "$baseUrl/SHASUMS256.txt" -OutFile $shasums -UseBasicParsing
}
$riga = Select-String -Path $shasums -Pattern "  $nomeNode\.zip$" | Select-Object -First 1
if (-not $riga) { throw "$nomeNode.zip non compare in SHASUMS256.txt" }
$attesa = ($riga.Line -split '\s+')[0].ToLower()

if (-not (Test-Path $zipNode)) {
  Write-Host "Scarico $nomeNode.zip..."
  Invoke-WebRequest "$baseUrl/$nomeNode.zip" -OutFile "$zipNode.part" -UseBasicParsing
  Move-Item "$zipNode.part" $zipNode -Force
}
$trovata = (Get-FileHash $zipNode -Algorithm SHA256).Hash.ToLower()
if ($trovata -ne $attesa) {
  Remove-Item $zipNode -Force
  throw "Impronta SHA-256 di $nomeNode.zip errata (attesa $attesa, trovata $trovata): file cancellato, rilanciare lo script."
}
Write-Host "Impronta SHA-256 di Node.js verificata." -ForegroundColor Green

# --- 2. Cartella del pacchetto ------------------------------------------------------
if (Test-Path $lavoro) { Remove-Item $lavoro -Recurse -Force }
$pkg = Join-Path $lavoro 'CatalogoFoto'
New-Item -ItemType Directory -Force (Join-Path $pkg 'runtime'), (Join-Path $pkg 'dati') | Out-Null

Copy-Item (Join-Path $radice 'Avvia.bat'), (Join-Path $radice 'LEGGIMI.txt') $pkg
Copy-Item (Join-Path $radice 'estensione-facebook') $pkg -Recurse

# app\ senza i dati personali che si creano avviando dai sorgenti
$escludi = @('catalogo.db', 'catalogo.db-*', 'miniature', 'node_modules')
$appSrc  = Join-Path $radice 'app'
$appDst  = Join-Path $pkg 'app'
Get-ChildItem $appSrc -Recurse -File | ForEach-Object {
  $rel = $_.FullName.Substring($appSrc.Length + 1)
  $primo = ($rel -split '\\')[0]
  foreach ($e in $escludi) { if ($primo -like $e) { return } }
  $dest = Join-Path $appDst $rel
  New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
  Copy-Item $_.FullName $dest
}

# runtime\node.exe e licenza, presi dallo zip ufficiale
Add-Type -AssemblyName System.IO.Compression.FileSystem
$z = [IO.Compression.ZipFile]::OpenRead($zipNode)
try {
  foreach ($voce in @(@("$nomeNode/node.exe", 'node.exe'), @("$nomeNode/LICENSE", 'LICENZA-nodejs.txt'))) {
    $e = $z.GetEntry($voce[0])
    if (-not $e) { throw "Nello zip di Node.js manca $($voce[0])" }
    [IO.Compression.ZipFileExtensions]::ExtractToFile($e, (Join-Path $pkg "runtime\$($voce[1])"), $true)
  }
} finally { $z.Dispose() }

# dati\ vuota, con solo la nota
$nota = "Qui vengono creati al primo avvio il file catalogo.db e la cartella miniature.`r`n" +
        "Per una copia di sicurezza basta copiare catalogo.db a programma chiuso:`r`n" +
        "le miniature si rigenerano da sole.`r`n"
[IO.File]::WriteAllText((Join-Path $pkg 'dati\LEGGIMI.txt'), $nota, (New-Object Text.UTF8Encoding $true))

# Controllo di sicurezza: nessun database finisce nello zip
$intrusi = Get-ChildItem $pkg -Recurse -Force | Where-Object { $_.Name -like 'catalogo.db*' -or $_.Name -eq 'miniature' }
if ($intrusi) { throw "Il pacchetto conterrebbe dati personali: $($intrusi.FullName -join ', ')" }

# --- 3. Zip -------------------------------------------------------------------------
New-Item -ItemType Directory -Force $dist | Out-Null
$zipFinale = Join-Path $dist "$nomePacchetto.zip"
if (Test-Path $zipFinale) { Remove-Item $zipFinale -Force }
# Voci scritte una per una con "/" come separatore: CreateFromDirectory di Windows
# PowerShell 5.1 usa "\", che altri programmi di estrazione non capiscono.
$archivio = [IO.Compression.ZipFile]::Open($zipFinale, [IO.Compression.ZipArchiveMode]::Create)
try {
  Get-ChildItem $lavoro -Recurse -File | ForEach-Object {
    $nomeVoce = $_.FullName.Substring($lavoro.Length + 1).Replace('\', '/')
    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archivio, $_.FullName, $nomeVoce, [IO.Compression.CompressionLevel]::Optimal)
  }
} finally { $archivio.Dispose() }
Remove-Item $lavoro -Recurse -Force

$mb = [math]::Round((Get-Item $zipFinale).Length / 1MB, 1)
Write-Host "Creato $zipFinale ($mb MB)" -ForegroundColor Green

# --- 4. Prova facoltativa -----------------------------------------------------------
if ($Prova) {
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ("catalogofoto-prova-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
  [IO.Compression.ZipFile]::ExtractToDirectory($zipFinale, $tmp)
  $b = Join-Path $tmp 'CatalogoFoto'
  $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $l.Start()
  $porta = $l.LocalEndpoint.Port; $l.Stop()
  $env:PORT = "$porta"
  $env:CATALOGO_DB = Join-Path $b 'dati\catalogo.db'
  $env:CATALOGO_MINIATURE = Join-Path $b 'dati\miniature'
  $p = Start-Process (Join-Path $b 'runtime\node.exe') -ArgumentList "`"$(Join-Path $b 'app\server.js')`"" -PassThru -WindowStyle Hidden
  try {
    $ok = $false
    for ($i = 0; $i -lt 20 -and -not $ok; $i++) {
      Start-Sleep -Milliseconds 500
      try { $ok = (Invoke-WebRequest "http://127.0.0.1:$porta" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch {}
    }
  } finally {
    if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force }
    Start-Sleep -Milliseconds 300
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
  }
  if ($ok) { Write-Host "Prova riuscita: il pacchetto si avvia e risponde." -ForegroundColor Green }
  else { throw "Prova fallita: il server del pacchetto non ha risposto." }
}
