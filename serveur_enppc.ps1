# ENPPC bibliotheque - serveur de lecture seul (PowerShell, aucune installation)
# Les livres publies sont servis aux lecteurs du reseau local.
# La gestion (ajout, modification) se fait dans le navigateur sur ce PC.
$ErrorActionPreference = 'Stop'
$Port = 8080
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir = Join-Path $Root 'bibliotheque'
$FilesDir = Join-Path $DataDir 'files'
$CoversDir = Join-Path $DataDir 'covers'
$LibFile = Join-Path $DataDir 'library.json'
$LogFile = Join-Path $DataDir 'journal_erreurs.txt'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
foreach($d in @($DataDir, $FilesDir, $CoversDir)){ if(-not (Test-Path $d)){ New-Item -ItemType Directory -Path $d | Out-Null } }
if(-not (Test-Path $LibFile)){ [System.IO.File]::WriteAllText($LibFile, '[]', $Utf8NoBom) }
$script:MimeMap = @{
  '.html'='text/html; charset=utf-8'; '.htm'='text/html; charset=utf-8'; '.js'='application/javascript; charset=utf-8';
  '.css'='text/css; charset=utf-8'; '.svg'='image/svg+xml'; '.png'='image/png'; '.jpg'='image/jpeg'; '.jpeg'='image/jpeg';
  '.gif'='image/gif'; '.webp'='image/webp'; '.json'='application/json; charset=utf-8'; '.epub'='application/epub+zip';
  '.pdf'='application/pdf'; '.txt'='text/plain; charset=utf-8';
  '.docx'='application/vnd.openxmlformats-officedocument.wordprocessingml.document';
  '.mobi'='application/x-mobipocket-ebook'; '.azw3'='application/vnd.amazon.ebook';
  '.fb2'='application/x-fictionbook+xml'; '.djvu'='image/vnd.djvu'
}

function Read-Lib {
  $list = @()
  try {
    if(Test-Path $LibFile){
      $raw = [System.IO.File]::ReadAllText($LibFile)
      if($raw -and $raw.Trim().Length -gt 0){
        $parsed = $raw | ConvertFrom-Json
        foreach($p in @($parsed)){ if($null -ne $p){ $list += $p } }
      }
    }
  } catch { $list = @() }
  return $list
}
function Json-One($o){ return (($o | ConvertTo-Json -Depth 12 -Compress)) }
function Json-List($arr){
  $parts = @()
  foreach($it in @($arr)){ $parts += (($it | ConvertTo-Json -Depth 12 -Compress)) }
  return '[' + ($parts -join ',') + ']'
}
function Send-Response($stream, [int]$code, [string]$mime, [byte[]]$body, [bool]$headOnly){
  $reason = 'OK'
  if($code -eq 400){ $reason = 'Bad Request' }
  elseif($code -eq 403){ $reason = 'Forbidden' }
  elseif($code -eq 404){ $reason = 'Not Found' }
  elseif($code -eq 500){ $reason = 'Internal Server Error' }
  if($null -eq $body){ $body = New-Object byte[] 0 }
  $head = "HTTP/1.1 $code $reason`r`nContent-Type: $mime`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n"
  $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
  $stream.Write($hb, 0, $hb.Length)
  if(-not $headOnly -and $body.Length -gt 0){ $stream.Write($body, 0, $body.Length) }
  $stream.Flush()
}
function Send-Json($stream, $obj, [int]$code, [bool]$headOnly){
  if($obj -is [string]){ $txt = $obj } else { $txt = Json-One $obj }
  Send-Response $stream $code 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($txt)) $headOnly
}
function Send-Err($stream, [int]$code, [string]$msg, [bool]$headOnly){
  Send-Json $stream ([ordered]@{ error = $msg }) $code $headOnly
}
function Send-Bytes($stream, [string]$fp, [bool]$headOnly){
  $ext = [System.IO.Path]::GetExtension($fp).ToLower()
  $mime = 'application/octet-stream'
  if($script:MimeMap.ContainsKey($ext)){ $mime = $script:MimeMap[$ext] }
  $bytes = [System.IO.File]::ReadAllBytes($fp)
  Send-Response $stream 200 $mime $bytes $headOnly
}

function Handle-Client($client){
  $stream = $client.GetStream()
  $stream.ReadTimeout = 20000
  $ms = New-Object System.IO.MemoryStream
  $tmp = New-Object byte[] 8192
  $headerText = $null
  $headEnd = -1
  while($headEnd -lt 0){
    $n = $stream.Read($tmp, 0, $tmp.Length)
    if($n -le 0){ return }
    $ms.Write($tmp, 0, $n)
    if($ms.Length -gt 65536){ return }
    $ascii = [System.Text.Encoding]::ASCII.GetString($ms.ToArray())
    $idx = $ascii.IndexOf("`r`n`r`n")
    if($idx -ge 0){ $headEnd = $idx + 4; $headerText = $ascii.Substring(0, $idx) }
  }
  $lines = $headerText -split "`r`n"
  if($lines.Count -lt 1){ return }
  $rp = $lines[0].Split(' ')
  if($rp.Count -lt 2){ return }
  $method = $rp[0].ToUpper()
  $rawUrl = $rp[1]
  if($method -ne 'GET' -and $method -ne 'HEAD'){ Send-Err $stream 403 'lecture seule' $false; return }
  $headOnly = ($method -eq 'HEAD')
  $qIdx = $rawUrl.IndexOf('?')
  if($qIdx -ge 0){ $rawPath = $rawUrl.Substring(0, $qIdx) } else { $rawPath = $rawUrl }
  $path = [System.Uri]::UnescapeDataString($rawPath)
  $remote = $client.Client.RemoteEndPoint.Address.ToString()
  $isAdmin = ($remote -eq '127.0.0.1' -or $remote -eq '::1' -or $remote -eq '::ffff:127.0.0.1')

  if($path -eq '/api/ping'){
    Send-Json $stream ([ordered]@{ ok = $true; version = '3' }) 200 $headOnly
    return
  }
  if($path -eq '/api/config'){
    $mode = 'reader'; if($isAdmin){ $mode = 'local' }
    Send-Json $stream ([ordered]@{ mode = $mode; name = 'ENPPC bibliotheque' }) 200 $headOnly
    return
  }
  if($path -eq '/api/books'){
    $lib = @(Read-Lib)
    $out = @()
    foreach($b in $lib){
      $o = [ordered]@{}
      foreach($p in $b.PSObject.Properties){ if($p.Name -ne 'coverFile'){ $o[$p.Name] = $p.Value } }
      $cf = [string]$b.coverFile
      $cv = 0; try { $cv = [int]$b.coverVersion } catch { $cv = 0 }
      if($cf -and (Test-Path (Join-Path $CoversDir ([System.IO.Path]::GetFileName($cf))))){
        $o['cover'] = '/api/cover/' + $b.id + '?v=' + $cv
      } else { $o['cover'] = '' }
      $out += $o
    }
    $json = '[]'
    if($out.Count -gt 0){ $json = Json-List $out }
    Send-Json $stream $json 200 $headOnly
    return
  }
  if($path.StartsWith('/api/cover/')){
    $bid = $path.Substring('/api/cover/'.Length)
    $b = @(Read-Lib) | Where-Object { $_.id -eq $bid } | Select-Object -First 1
    if($null -eq $b){ Send-Err $stream 404 'no cover' $headOnly; return }
    $fp = Join-Path $CoversDir ([System.IO.Path]::GetFileName([string]$b.coverFile))
    if(-not (Test-Path $fp)){ Send-Err $stream 404 'no cover' $headOnly; return }
    Send-Bytes $stream $fp $headOnly
    return
  }
  if($path.StartsWith('/api/file/')){
    $bid = $path.Substring('/api/file/'.Length)
    $b = @(Read-Lib) | Where-Object { $_.id -eq $bid } | Select-Object -First 1
    if($null -eq $b){ Send-Err $stream 404 'not found' $headOnly; return }
    $fp = Join-Path $FilesDir ([System.IO.Path]::GetFileName([string]$b.fileStored))
    if(-not (Test-Path $fp)){ Send-Err $stream 404 'file missing' $headOnly; return }
    Send-Bytes $stream $fp $headOnly
    return
  }
  $rel = $path.TrimStart('/')
  if($rel -eq ''){ $rel = 'index.html' }
  if($rel -eq 'index.html' -or $rel.StartsWith('libs/')){
    $rootFull = [System.IO.Path]::GetFullPath($Root)
    if(-not $rootFull.EndsWith('\')){ $rootFull = $rootFull + '\' }
    $fp = [System.IO.Path]::GetFullPath((Join-Path $Root ($rel -replace '/','\')))
    if($fp.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase) -and (Test-Path $fp -PathType Leaf)){
      Send-Bytes $stream $fp $headOnly
      return
    }
  }
  Send-Err $stream 404 'not found' $headOnly
}

# ---------- Demarrage ----------
Write-Host ''
Write-Host '  ENPPC bibliotheque - serveur de lecture (PowerShell, aucune installation)'
Write-Host ('  Dossier : ' + $Root)
Write-Host ''
$listener = $null
try {
  $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $Port)
  $listener.Start()
} catch {
  Write-Host ('  ERREUR : impossible douvrir le port ' + $Port + ' (un autre programme lutilise deja ?).')
  Write-Host ('  Detail : ' + $_.Exception.Message)
  Read-Host 'Appuyez sur Entree pour fermer'
  exit 1
}
$nBooks = 0
try { $nBooks = @(Read-Lib).Count } catch { $nBooks = 0 }
Write-Host ('  Sur ce PC (gestion, stockage du navigateur) :  http://localhost:' + $Port + '/')
Write-Host ''
Write-Host '  Adresses pour les lecteurs du reseau (lecture seule) :'
$ips = @()
try {
  $ips = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
    Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' } |
    ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
    Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } |
    ForEach-Object { $_.Address.IPAddressToString } | Sort-Object -Unique
} catch { $ips = @() }
if($nBooks -eq 0){ Write-Host '  (aucun livre publie pour le moment)' }
foreach($ip in @($ips)){ Write-Host ('    http://' + $ip + ':' + $Port + '/') }
if(@($ips).Count -eq 0){ Write-Host '  (aucune adresse reseau detectee)' }
Write-Host ''
Write-Host ('  Livres dans la bibliotheque publiee : ' + $nBooks)
Write-Host '  Laissez cette fenetre ouverte. Fermez-la pour arreter le serveur.'
Write-Host ''
try { Start-Process ('http://localhost:' + $Port + '/') } catch {}
while($true){
  $client = $listener.AcceptTcpClient()
  try { Handle-Client $client }
  catch {
    $em = $_.Exception.Message
    try { Add-Content -Path $LogFile -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $em) } catch {}
  }
  finally { try { $client.Close() } catch {} }
}
