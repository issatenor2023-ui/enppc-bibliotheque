# ENPPC bibliotheque - serveur de bibliotheque partagee (PowerShell, sans installation)
# Sur ce PC (localhost) : mode gestion. Depuis les autres appareils : lecture seule.
$ErrorActionPreference = 'Stop'
$Port = 8080
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir = Join-Path $Root 'bibliotheque'
$FilesDir = Join-Path $DataDir 'files'
$CoversDir = Join-Path $DataDir 'covers'
$LibFile = Join-Path $DataDir 'library.json'
foreach($d in @($DataDir, $FilesDir, $CoversDir)){ if(-not (Test-Path $d)){ New-Item -ItemType Directory -Path $d | Out-Null } }
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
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
  if(Test-Path $LibFile){
    try {
      $raw = [System.IO.File]::ReadAllText($LibFile, [System.Text.Encoding]::UTF8)
      if($raw -and $raw.Trim().Length -gt 0){
        $parsed = $raw | ConvertFrom-Json
        if($parsed -is [System.Array]){ foreach($x in $parsed){ $list += $x } }
        elseif($null -ne $parsed){ $list += $parsed }
      }
    } catch { $list = @() }
  }
  return $list
}

function Json-One($o){
  return (($o | ConvertTo-Json -Depth 12 -Compress))
}

function Json-List($arr){
  $parts = @()
  foreach($it in @($arr)){ $parts += (($it | ConvertTo-Json -Depth 12 -Compress)) }
  return '[' + ($parts -join ',') + ']'
}

function Write-Lib($items){
  $json = Json-List $items
  [System.IO.File]::WriteAllText($LibFile, $json, $Utf8NoBom)
}

function Public-Book($b){
  $o = [ordered]@{}
  foreach($p in $b.PSObject.Properties){ if($p.Name -ne 'coverFile'){ $o[$p.Name] = $p.Value } }
  if($b.coverFile){ $o['cover'] = '/api/cover/' + $b.id + '?v=' + $b.coverVersion } else { $o['cover'] = '' }
  return $o
}

function Send-Response($stream, [int]$code, [string]$mime, [byte[]]$body, [bool]$headOnly){
  $reason = 'OK'
  if($code -eq 201){ $reason = 'Created' }
  elseif($code -eq 400){ $reason = 'Bad Request' }
  elseif($code -eq 403){ $reason = 'Forbidden' }
  elseif($code -eq 404){ $reason = 'Not Found' }
  elseif($code -eq 413){ $reason = 'Payload Too Large' }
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

function Read-BodyBytes($stream, [int]$length, [byte[]]$prefix){
  $res = New-Object byte[] $length
  $pos = 0
  if($prefix -and $prefix.Length -gt 0){
    $take = [Math]::Min($prefix.Length, $length)
    [Array]::Copy($prefix, 0, $res, 0, $take); $pos = $take
  }
  while($pos -lt $length){
    $n = $stream.Read($res, $pos, $length - $pos)
    if($n -le 0){ break }
    $pos += $n
  }
  return $res
}

function Handle-Client($client){
  $stream = $client.GetStream()
  $stream.ReadTimeout = 20000
  $ms = New-Object System.IO.MemoryStream
  $tmp = New-Object byte[] 8192
  $headerText = $null
  $headEnd = -1
  $allBytes = $null
  while($headEnd -lt 0){
    $n = $stream.Read($tmp, 0, $tmp.Length)
    if($n -le 0){ return }
    $ms.Write($tmp, 0, $n)
    if($ms.Length -gt 131072){ return }
    $all = $ms.ToArray()
    $ascii = [System.Text.Encoding]::ASCII.GetString($all)
    $idx = $ascii.IndexOf("`r`n`r`n")
    if($idx -ge 0){ $headEnd = $idx + 4; $headerText = $ascii.Substring(0, $idx); $allBytes = $all }
  }
  $lines = $headerText -split "`r`n"
  if($lines.Count -lt 1){ return }
  $rp = $lines[0].Split(' ')
  if($rp.Count -lt 2){ return }
  $method = $rp[0].ToUpper()
  $rawUrl = $rp[1]
  $headers = @{}
  for($i=1; $i -lt $lines.Count; $i++){
    $ln = $lines[$i]; $c = $ln.IndexOf(':')
    if($c -gt 0){ $headers[$ln.Substring(0,$c).Trim().ToLower()] = $ln.Substring($c+1).Trim() }
  }
  $contentLength = 0
  if($headers.ContainsKey('content-length')){ try { $contentLength = [int]$headers['content-length'] } catch { $contentLength = 0 } }
  $prefixLen = $allBytes.Length - $headEnd
  $prefix = $null
  if($prefixLen -gt 0){ $prefix = New-Object byte[] $prefixLen; [Array]::Copy($allBytes, $headEnd, $prefix, 0, $prefixLen) }
  $headOnly = ($method -eq 'HEAD')

  $qIdx = $rawUrl.IndexOf('?')
  if($qIdx -ge 0){ $rawPath = $rawUrl.Substring(0, $qIdx); $rawQuery = $rawUrl.Substring($qIdx + 1) } else { $rawPath = $rawUrl; $rawQuery = '' }
  $path = [System.Uri]::UnescapeDataString($rawPath)
  $query = @{}
  if($rawQuery.Length -gt 0){
    foreach($pair in $rawQuery.Split('&')){
      $eq = $pair.IndexOf('=')
      if($eq -gt 0){
        $k = [System.Uri]::UnescapeDataString($pair.Substring(0,$eq))
        $v = [System.Uri]::UnescapeDataString(($pair.Substring($eq+1)) -replace '\+',' ')
        $query[$k] = $v
      }
    }
  }
  $remote = $client.Client.RemoteEndPoint.Address.ToString()
  $isAdmin = ($remote -eq '127.0.0.1' -or $remote -eq '::1' -or $remote -eq '::ffff:127.0.0.1')

  if($path -eq '/api/config'){
    $mode = 'reader'; if($isAdmin){ $mode = 'admin' }
    Send-Json $stream ([ordered]@{ mode = $mode; name = 'ENPPC bibliotheque' }) 200 $headOnly
    return
  }

  if($path -eq '/api/books' -and ($method -eq 'GET' -or $method -eq 'HEAD')){
    $lib = @(Read-Lib)
    $out = @()
    foreach($b in $lib){ $out += (Public-Book $b) }
    Send-Json $stream (Json-List $out) 200 $headOnly
    return
  }

  if($path.StartsWith('/api/cover/') -and ($method -eq 'GET' -or $method -eq 'HEAD')){
    $bid = $path.Substring('/api/cover/'.Length)
    $lib = @(Read-Lib)
    $b = $lib | Where-Object { $_.id -eq $bid } | Select-Object -First 1
    if($null -eq $b -or -not $b.coverFile){ Send-Err $stream 404 'no cover' $headOnly; return }
    $fp = Join-Path $CoversDir ([System.IO.Path]::GetFileName($b.coverFile))
    if(-not (Test-Path $fp)){ Send-Err $stream 404 'no cover' $headOnly; return }
    $bytes = [System.IO.File]::ReadAllBytes($fp)
    $ext = [System.IO.Path]::GetExtension($fp).ToLower()
    $mime = 'application/octet-stream'; if($script:MimeMap.ContainsKey($ext)){ $mime = $script:MimeMap[$ext] }
    Send-Response $stream 200 $mime $bytes $headOnly
    return
  }

  if($path.StartsWith('/api/file/') -and ($method -eq 'GET' -or $method -eq 'HEAD')){
    $bid = $path.Substring('/api/file/'.Length)
    $lib = @(Read-Lib)
    $b = $lib | Where-Object { $_.id -eq $bid } | Select-Object -First 1
    if($null -eq $b){ Send-Err $stream 404 'not found' $headOnly; return }
    $fp = Join-Path $FilesDir ([System.IO.Path]::GetFileName($b.fileStored))
    if(-not (Test-Path $fp)){ Send-Err $stream 404 'missing' $headOnly; return }
    $bytes = [System.IO.File]::ReadAllBytes($fp)
    $ext = [System.IO.Path]::GetExtension($fp).ToLower()
    $mime = 'application/octet-stream'; if($script:MimeMap.ContainsKey($ext)){ $mime = $script:MimeMap[$ext] }
    Send-Response $stream 200 $mime $bytes $headOnly
    return
  }

  if($method -eq 'POST'){
    if($path -ne '/api/books'){ Send-Err $stream 404 'not found' $headOnly; return }
    if(-not $isAdmin){ Send-Err $stream 403 'lecture seule' $headOnly; return }
    if($contentLength -le 0){ Send-Err $stream 400 'fichier vide' $headOnly; return }
    $meta = @{}
    if($query.ContainsKey('meta')){
      try {
        $mj = $query['meta'] | ConvertFrom-Json
        foreach($p in $mj.PSObject.Properties){ $meta[$p.Name] = $p.Value }
      } catch { $meta = @{} }
    }
    $name = 'livre.bin'
    if($query.ContainsKey('name')){
      $nm = [System.IO.Path]::GetFileName($query['name'])
      if($nm){ $name = $nm }
    }
    $ext = [System.IO.Path]::GetExtension($name).ToLower().TrimStart('.')
    if(-not $ext -or $ext.Length -gt 8){ $ext = 'bin' }
    $bid = [Guid]::NewGuid().ToString('N').Substring(0,12)
    $stored = $bid + '.' + $ext
    $dest = Join-Path $FilesDir $stored
    $remaining = $contentLength
    $fs = [System.IO.File]::Create($dest)
    try {
      if($prefix -and $prefix.Length -gt 0){
        $take = [Math]::Min($prefix.Length, $remaining)
        $fs.Write($prefix, 0, $take); $remaining -= $take
      }
      $buf2 = New-Object byte[] 65536
      while($remaining -gt 0){
        $n = $stream.Read($buf2, 0, [Math]::Min($buf2.Length, $remaining))
        if($n -le 0){ break }
        $fs.Write($buf2, 0, $n); $remaining -= $n
      }
    } finally { $fs.Close() }

    $title = [string]$meta['title']
    if(-not $title){ $title = [System.IO.Path]::GetFileNameWithoutExtension($name) }
    if(-not $title){ $title = 'Sans titre' }
    $authors = @(); if($meta.ContainsKey('authors') -and $meta['authors']){ $authors = @($meta['authors']) }
    $tags = @(); if($meta.ContainsKey('tags') -and $meta['tags']){ $tags = @($meta['tags']) }
    $langs = @(); if($meta.ContainsKey('languages') -and $meta['languages']){ $langs = @($meta['languages']) }
    $ids = @{}
    if($meta.ContainsKey('identifiers') -and $meta['identifiers']){ foreach($p in $meta['identifiers'].PSObject.Properties){ $ids[$p.Name] = $p.Value } }
    $fmt = ''; if($meta.ContainsKey('format')){ $fmt = [string]$meta['format'] }
    if(-not $fmt){ $fmt = $ext.ToUpper() }
    $added = ''; if($meta.ContainsKey('addedDate')){ $added = [string]$meta['addedDate'] }
    if(-not $added){ $added = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss') }
    $rating = 0; if($meta.ContainsKey('rating')){ try { $rating = [int]$meta['rating'] } catch { $rating = 0 } }
    $book = [pscustomobject][ordered]@{
      id = $bid; title = $title; authors = @($authors); format = $fmt; fileName = $name; fileStored = $stored;
      size = $contentLength; addedDate = $added; pubdate = [string]$meta['pubdate']; rating = $rating; tags = @($tags);
      series = [string]$meta['series']; publisher = [string]$meta['publisher']; languages = @($langs);
      identifiers = $ids; comments = [string]$meta['comments']; coverFile = ''; coverVersion = 0
    }
    $lib = @(Read-Lib)
    $lib += $book
    Write-Lib $lib
    Write-Host ("Livre ajoute : " + $title + " (" + $fmt + ", " + $contentLength + " octets)")
    Send-Json $stream (Public-Book $book) 201 $headOnly
    return
  }

  if($method -eq 'PUT'){
    if(-not $isAdmin){ Send-Err $stream 403 'lecture seule' $headOnly; return }
    $body = Read-BodyBytes $stream $contentLength $prefix
    $parts = @($path.Split('/') | Where-Object { $_ -ne '' })
    if($parts.Count -eq 3 -and $parts[0] -eq 'api' -and $parts[1] -eq 'books'){
      $bid = $parts[2]
      $data = $null
      try { $data = ([System.Text.Encoding]::UTF8.GetString($body)) | ConvertFrom-Json } catch { Send-Err $stream 400 'json invalide' $headOnly; return }
      $lib = @(Read-Lib)
      $b = $lib | Where-Object { $_.id -eq $bid } | Select-Object -First 1
      if($null -eq $b){ Send-Err $stream 404 'livre introuvable' $headOnly; return }
      $allowed = @('title','authors','series','publisher','pubdate','languages','tags','rating','identifiers','comments','fileName')
      foreach($k in $allowed){ if($data.PSObject.Properties.Name -contains $k){ $b.$k = $data.$k } }
      Write-Lib $lib
      Send-Json $stream (Public-Book $b) 200 $headOnly
      return
    }
    if($parts.Count -eq 4 -and $parts[0] -eq 'api' -and $parts[1] -eq 'books' -and $parts[3] -eq 'cover'){
      $bid = $parts[2]
      $data = $null
      try { $data = ([System.Text.Encoding]::UTF8.GetString($body)) | ConvertFrom-Json } catch { Send-Err $stream 400 'json invalide' $headOnly; return }
      $du = [string]$data.dataUrl
      if($du -notlike 'data:*;base64,*'){ Send-Err $stream 400 'image invalide' $headOnly; return }
      $ci = $du.IndexOf(';base64,')
      $head = $du.Substring(0, $ci); $b64 = $du.Substring($ci + 8)
      $mime = 'image/png'; if($head.StartsWith('data:')){ $mime = $head.Substring(5) }
      $mime = @($mime -split ';')[0]
      $extMap = @{ 'image/jpeg'='jpg'; 'image/png'='png'; 'image/webp'='webp'; 'image/gif'='gif'; 'image/svg+xml'='svg' }
      $cext = 'png'; if($extMap.ContainsKey($mime)){ $cext = $extMap[$mime] }
      $raw = $null
      try { $raw = [Convert]::FromBase64String($b64) } catch { Send-Err $stream 400 'image invalide' $headOnly; return }
      if($raw.Length -gt 8388608){ Send-Err $stream 413 'image trop grande' $headOnly; return }
      $lib = @(Read-Lib)
      $b = $lib | Where-Object { $_.id -eq $bid } | Select-Object -First 1
      if($null -eq $b){ Send-Err $stream 404 'livre introuvable' $headOnly; return }
      $old = $b.coverFile
      $fn = $bid + '.' + $cext
      [System.IO.File]::WriteAllBytes((Join-Path $CoversDir $fn), $raw)
      $b.coverFile = $fn
      $b.coverVersion = ([int]$b.coverVersion) + 1
      Write-Lib $lib
      if($old -and $old -ne $fn){ Remove-Item (Join-Path $CoversDir ([System.IO.Path]::GetFileName($old))) -Force -ErrorAction SilentlyContinue }
      Send-Json $stream (Public-Book $b) 200 $headOnly
      return
    }
    Send-Err $stream 404 'not found' $headOnly
    return
  }

  if($method -eq 'DELETE'){
    if(-not $isAdmin){ Send-Err $stream 403 'lecture seule' $headOnly; return }
    $parts = @($path.Split('/') | Where-Object { $_ -ne '' })
    if(-not ($parts.Count -eq 3 -and $parts[0] -eq 'api' -and $parts[1] -eq 'books')){ Send-Err $stream 404 'not found' $headOnly; return }
    $bid = $parts[2]
    $lib = @(Read-Lib)
    $b = $lib | Where-Object { $_.id -eq $bid } | Select-Object -First 1
    if($null -eq $b){ Send-Err $stream 404 'livre introuvable' $headOnly; return }
    $lib2 = @($lib | Where-Object { $_.id -ne $bid })
    Write-Lib $lib2
    if($b.fileStored){ Remove-Item (Join-Path $FilesDir ([System.IO.Path]::GetFileName($b.fileStored))) -Force -ErrorAction SilentlyContinue }
    if($b.coverFile){ Remove-Item (Join-Path $CoversDir ([System.IO.Path]::GetFileName($b.coverFile))) -Force -ErrorAction SilentlyContinue }
    Write-Host ("Livre supprime : " + $b.title)
    Send-Json $stream ([ordered]@{ deleted = $bid }) 200 $headOnly
    return
  }

  if($method -eq 'GET' -or $method -eq 'HEAD'){
    $rel = $path.TrimStart('/')
    if($rel -eq ''){ $rel = 'index.html' }
    if($rel -eq 'index.html' -or $rel.StartsWith('libs/')){
      $rootFull = [System.IO.Path]::GetFullPath($Root)
      if(-not $rootFull.EndsWith('\')){ $rootFull = $rootFull + '\' }
      $fp = [System.IO.Path]::GetFullPath((Join-Path $Root ($rel -replace '/','\')))
      if($fp.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase) -and (Test-Path $fp -PathType Leaf)){
        $bytes = [System.IO.File]::ReadAllBytes($fp)
        $ext = [System.IO.Path]::GetExtension($fp).ToLower()
        $mime = 'application/octet-stream'; if($script:MimeMap.ContainsKey($ext)){ $mime = $script:MimeMap[$ext] }
        Send-Response $stream 200 $mime $bytes $headOnly
        return
      }
    }
  }
  Send-Err $stream 404 'not found' $headOnly
}

# ---------- Demarrage ----------
$listener = $null
try {
  $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $Port)
  $listener.Start()
} catch {
  Write-Host ("Impossible de demarrer sur le port " + $Port + " : " + $_.Exception.Message)
  Write-Host "Un autre programme utilise peut-etre deja ce port. Fermez-le ou changez le port dans le .bat."
  Read-Host "Appuyez sur Entree pour fermer"
  exit 1
}
Write-Host "================================================================"
Write-Host " ENPPC bibliotheque - serveur de bibliotheque partagee"
Write-Host " (PowerShell - aucune installation requise)"
Write-Host "================================================================"
Write-Host (" GESTION (sur cette machine) :  http://localhost:" + $Port + "/")
$ips = @()
try {
  $ips = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.OperationalStatus -eq 'Up' } | ForEach-Object { $_.GetIPProperties().UnicastAddresses } | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.IPAddressToString -notlike '127.*' -and $_.Address.IPAddressToString -notlike '169.254.*' } | ForEach-Object { $_.Address.IPAddressToString } | Sort-Object -Unique
} catch { $ips = @() }
foreach($ip in @($ips)){ Write-Host (" LECTEURS (lecture seule)   :  http://" + $ip + ":" + $Port + "/") }
Write-Host ""
Write-Host (" Livres stockes sur ce disque : " + $DataDir)
Write-Host " Gardez cette fenetre ouverte. Fermez-la pour arreter le serveur."
Write-Host ""
try { Start-Process ("http://localhost:" + $Port + "/") } catch {}
while($true){
  $client = $null
  try { $client = $listener.AcceptTcpClient() } catch { break }
  try { Handle-Client $client } catch { } finally { if($client){ try { $client.Close() } catch {} } }
}
