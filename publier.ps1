# ENPPC bibliotheque - publication de la bibliotheque vers le serveur reseau
# Prend le dernier fichier ENPPC_publication.zip telecharge depuis l'application
# et le place dans le dossier "bibliotheque" servi par le serveur.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir = Join-Path $Root 'bibliotheque'
$FilesDir = Join-Path $DataDir 'files'
$CoversDir = Join-Path $DataDir 'covers'
$LibFile = Join-Path $DataDir 'library.json'
function Pause-End { try { Read-Host 'Appuyez sur Entree pour fermer' | Out-Null } catch {} }
try {
  $zipPath = $null
  if($args.Count -ge 1 -and (Test-Path $args[0])){ $zipPath = $args[0] }
  if(-not $zipPath){
    $cands = @()
    $dl = Join-Path ([Environment]::GetFolderPath('UserProfile')) 'Downloads'
    foreach($dir in @($dl, $Root)){
      if(Test-Path $dir){
        $cands += @(Get-ChildItem -Path $dir -Filter 'ENPPC_publication*.zip' -File -ErrorAction SilentlyContinue)
      }
    }
    $newest = $cands | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if($newest){ $zipPath = $newest.FullName }
  }
  if(-not $zipPath -or -not (Test-Path $zipPath)){
    Write-Host ''
    Write-Host '  Aucun fichier ENPPC_publication.zip trouve dans Telechargements.'
    Write-Host '  Dans l application : cliquez d abord sur le bouton "Publier pour le reseau",'
    Write-Host '  puis relancez ce fichier Publier_le_reseau.bat.'
    Pause-End
    exit 1
  }
  Write-Host ('  Publication depuis : ' + $zipPath)
  $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('enppc_pub_' + [Guid]::NewGuid().ToString('N'))
  Expand-Archive -Path $zipPath -DestinationPath $tmp -Force
  $pub = Join-Path $tmp 'publication.json'
  if(-not (Test-Path $pub)){ throw 'publication.json absent : ce fichier zip n est pas une publication ENPPC.' }
  if(-not (Test-Path $DataDir)){ New-Item -ItemType Directory -Path $DataDir | Out-Null }
  if(-not (Test-Path $FilesDir)){ New-Item -ItemType Directory -Path $FilesDir | Out-Null }
  if(-not (Test-Path $CoversDir)){ New-Item -ItemType Directory -Path $CoversDir | Out-Null }
  Get-ChildItem -Path $FilesDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  Get-ChildItem -Path $CoversDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  $srcFiles = Join-Path $tmp 'files'
  if(Test-Path $srcFiles){ Get-ChildItem -Path $srcFiles -File | ForEach-Object { Copy-Item $_.FullName -Destination (Join-Path $FilesDir $_.Name) -Force } }
  $srcCovers = Join-Path $tmp 'covers'
  if(Test-Path $srcCovers){ Get-ChildItem -Path $srcCovers -File | ForEach-Object { Copy-Item $_.FullName -Destination (Join-Path $CoversDir $_.Name) -Force } }
  Copy-Item -Path $pub -Destination $LibFile -Force
  $n = 0
  try { $n = @(([System.IO.File]::ReadAllText($LibFile)) | ConvertFrom-Json).Count } catch { $n = -1 }
  Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
  Write-Host ''
  Write-Host ('  Bibliotheque publiee : ' + $n + ' livre(s).')
  Write-Host '  Les lecteurs du reseau la voient maintenant : rechargez leur page.'
  Write-Host '  (Le serveur doit etre lance : Demarrer_ENPPC_bibliotheque.bat)'
  Pause-End
} catch {
  Write-Host ''
  Write-Host ('  ERREUR : ' + $_.Exception.Message)
  Pause-End
  exit 1
}
