# =====================================================================
#  SPT Coop - tableau de bord de la sauvegarde partagee (depot GitHub)
#
#  Menu  : etat de la save, qui heberge, jouer / rejoindre / restaurer
#  Host  : heberger (solo ou coop), sauvegarde auto toutes les 3 min
#  Join  : rejoindre la partie de l'hote
#  Setup : preparation (utilise par l'installateur)
#  Sync  : synchronise une fois et quitte
#
#  Synchro "a 3 versions" pour chaque fichier (profil, reglage de mod) :
#    ce PC  /  GitHub  /  base = derniere version synchronisee sur ce PC
#    - un seul cote a change  -> applique automatiquement
#    - les deux ont change    -> CONFLIT : on demande quelle version garder
#  Rien n'est perdu : backups locaux + historique GitHub.
# =====================================================================
param(
  [ValidateSet('Menu','Host','Join','Setup','Sync')][string]$Mode = 'Menu',
  [ValidateSet('Ask','Auto','LocalWins','RemoteWins')][string]$Policy = 'Ask'
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
try { $Host.UI.RawUI.WindowTitle = 'SPT Coop' } catch {}

$Repo            = Split-Path $PSScriptRoot -Parent
$LocalDir        = Join-Path $env:LOCALAPPDATA 'SPT-Coop'
$LocalCfg        = Join-Path $LocalDir 'config.json'
$AutosaveMinutes = 3
$StaleMinutes    = 15     # sans signe de vie de l'hote depuis 15 min -> on peut reprendre la main
$ServerSaveSec   = 65     # SPT ecrit les profils sur le disque toutes les 60 s

# ---------------------------------------------------------------------
#  Affichage
# ---------------------------------------------------------------------
function W([string]$t = '', [string]$c = 'Gray', [switch]$NoNewline) { Write-Host $t -ForegroundColor $c -NoNewline:$NoNewline }
function Rule { W ('  ' + ('=' * 66)) DarkCyan }
function Thin { W ('  ' + ('-' * 66)) DarkGray }
function Label([string]$l) { W ('  ' + $l.PadRight(13)) DarkGray -NoNewline }
function Header([string]$sub) {
  Clear-Host
  W ''
  Rule
  W '    S P T   C O O P    ' Cyan -NoNewline; W $sub White
  W "    joueur : $Me" DarkGray
  Rule
  W ''
}
function Pause-Enter([string]$t = 'Appuie sur Entree pour continuer') { W ''; Read-Host "  $t" | Out-Null }
function Stop-WithMessage([string]$t) { W ''; W "  [X] $t" Red; Pause-Enter 'Appuie sur Entree pour fermer'; exit 1 }
function Ago($dt) {
  if (-not $dt) { return 'jamais' }
  $m = [int][Math]::Floor(((Get-Date) - $dt).TotalMinutes)
  if ($m -lt 1) { return 'a l''instant' }
  if ($m -lt 60) { return "il y a $m min" }
  if ($m -lt 1440) { return "il y a $([int][Math]::Floor($m / 60)) h" }
  return "il y a $([int][Math]::Floor($m / 1440)) j"
}
function Read-KeyTimeout([int]$seconds) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $end) {
    try { if ([Console]::KeyAvailable) { return ([Console]::ReadKey($true).KeyChar.ToString().ToUpper()) } } catch { return (Read-Host '  Ton choix').Trim().ToUpper() }
    Start-Sleep -Milliseconds 150
  }
  return $null
}
function Fmt-Xp($x) { ([string]([int64]$x)) -replace '(?<=\d)(?=(\d{3})+$)', ' ' }
function Write-Utf8([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false)) }

# ---------------------------------------------------------------------
#  Configuration locale
# ---------------------------------------------------------------------
if (-not (Test-Path $LocalCfg)) { $Me = '?'; Stop-WithMessage "Configuration locale absente ($LocalCfg). Relance le script d'installation." }
$Cfg     = Get-Content $LocalCfg -Raw | ConvertFrom-Json
$Me      = [string]$Cfg.Name
$Spt     = [string]$Cfg.SptRoot
$Rt      = Join-Path $Spt 'SPT_Runtime'
$User    = Join-Path $Rt 'user'
$Save    = Join-Path $Repo 'save'
$Work    = Join-Path $Spt '_coop-local'       # sur le meme disque que SPT (pas sur C:)
$Base    = Join-Path $Work 'base'
$Backups = Join-Path $Work 'backups'
foreach ($d in @($Work, $Base, $Backups)) { [IO.Directory]::CreateDirectory($d) | Out-Null }
$Port = 6969
try { $Port = [int](Get-Content (Join-Path $Repo 'coop.json') -Raw | ConvertFrom-Json).port } catch {}

# ---------------------------------------------------------------------
#  Git
# ---------------------------------------------------------------------
# Chemin exact de git.exe : les fonctions ci-dessous ne doivent JAMAIS s'appeler elles-memes.
$GitExe = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
if (-not $GitExe) {
  foreach ($d in @("$env:ProgramFiles\Git\cmd", "${env:ProgramFiles(x86)}\Git\cmd", "$env:LOCALAPPDATA\Programs\Git\cmd")) {
    if (Test-Path (Join-Path $d 'git.exe')) { $GitExe = Join-Path $d 'git.exe'; break }
  }
}
if (-not $GitExe) { Stop-WithMessage 'Git est introuvable. Relance le script d''installation.' }

function Git { $out = & $GitExe -C $Repo @args 2>&1 | Out-String; $script:GitOut = $out; return ($LASTEXITCODE -eq 0) }
function GitOut { $o = & $GitExe -C $Repo @args 2>$null; if ($LASTEXITCODE -eq 0) { $o } }
function Repo-Refresh {
  # Le depot local n'est qu'un miroir de GitHub : les vraies donnees locales sont dans SPT.
  if (-not (Git fetch -q origin)) { $script:Online = $false; return $false }
  $script:Online = $true
  Git reset -q --hard origin/main | Out-Null
  Git clean -q -fd | Out-Null
  return $true
}
function Commit-Push([string]$msg) {
  Git add -A | Out-Null
  if (Git diff --cached --quiet) { return 'nochange' }
  Git commit -q -m $msg | Out-Null
  if (Git push -q origin HEAD:main) { return 'ok' }
  if ($GitOut -match 'rejected|non-fast-forward|fetch first') { return 'rejected' }
  return 'offline'
}
function Literal([string]$key) { ':(literal)save/' + ($key -replace '\\', '/') }

# ---------------------------------------------------------------------
#  Fichiers synchronises (jamais : credentials, certificats, cle API Fika)
# ---------------------------------------------------------------------
$SyncFiles = @(
  'mods\QuestingBots\config.json',
  'mods\Skwizzy.LootingBots\Config\config.json',
  'mods\Solarint-SAIN-ServerMod\CoreOverrides.json',
  'mods\[SVM] Server Value Modifier\Loader\loader.json'
)
$SyncDirs = @('mods\[SVM] Server Value Modifier\Presets')

function Get-Keys([string]$root) {
  $k = New-Object System.Collections.Generic.List[string]
  $pd = Join-Path $root 'profiles'
  if (Test-Path -LiteralPath $pd) { Get-ChildItem -LiteralPath $pd -File -Filter *.json | ForEach-Object { $k.Add('profiles\' + $_.Name) } }
  foreach ($f in $SyncFiles) { if (Test-Path -LiteralPath (Join-Path $root $f)) { $k.Add($f) } }
  foreach ($d in $SyncDirs) {
    $p = Join-Path $root $d
    if (Test-Path -LiteralPath $p) { Get-ChildItem -LiteralPath $p -File | ForEach-Object { $k.Add("$d\" + $_.Name) } }
  }
  return , $k
}
function Get-Hash([string]$root, [string]$key) {
  $p = Join-Path $root $key
  if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA1).Hash } else { $null }
}
function Copy-Key([string]$fromRoot, [string]$toRoot, [string]$key) {
  $src = Join-Path $fromRoot $key; $dst = Join-Path $toRoot $key
  if (Test-Path -LiteralPath $src) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst)) | Out-Null
    Copy-Item -LiteralPath $src -Destination $dst -Force
  } elseif (Test-Path -LiteralPath $dst) {
    Remove-Item -LiteralPath $dst -Force
  }
}
function Backup-Local($keys) {
  $todo = @($keys | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $User $_)) })
  if ($todo.Count -eq 0) { return }
  $d = Join-Path $Backups (Get-Date -Format 'yyyyMMdd-HHmmss')
  foreach ($k in $todo) { Copy-Key $User $d $k }
  Get-ChildItem -LiteralPath $Backups -Directory | Sort-Object Name -Descending | Select-Object -Skip 40 | Remove-Item -Recurse -Force
}
function Update-Base($skip) {
  $all = @{}
  foreach ($r in @($User, $Base)) { foreach ($k in (Get-Keys $r)) { $all[$k] = $true } }
  foreach ($k in @($all.Keys)) { if (@($skip) -notcontains $k) { Copy-Key $User $Base $k } }
}
function Get-SyncPlan {
  $all = @{}
  foreach ($r in @($User, $Save, $Base)) { foreach ($k in (Get-Keys $r)) { $all[$k] = $true } }
  $plan = [pscustomobject]@{ Pull = @(); Push = @(); Conflicts = @() }
  foreach ($k in @($all.Keys)) {
    $l = Get-Hash $User $k; $r = Get-Hash $Save $k; $b = Get-Hash $Base $k
    if ($l -eq $r) { continue }
    if ($l -eq $b) { $plan.Pull += $k; continue }        # seul GitHub a change
    if ($r -eq $b) { $plan.Push += $k; continue }        # seul ce PC a change
    $plan.Conflicts += $k                                 # les deux ont change
  }
  return $plan
}
function Get-ProfileInfo([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  $t = [IO.File]::ReadAllText($path)
  $o = [pscustomobject]@{ Nick = ''; Level = 0; Xp = [int64]0 }
  if ($t -match '"Nickname"\s*:\s*"([^"]*)"') { $o.Nick = $Matches[1] }
  elseif ($t -match '"username"\s*:\s*"([^"]*)"') { $o.Nick = $Matches[1] }
  if ($t -match '"Level"\s*:\s*(\d+)') { $o.Level = [int]$Matches[1] }
  if ($t -match '"Experience"\s*:\s*(\d+)') { $o.Xp = [int64]$Matches[1] }
  return $o
}

# ---------------------------------------------------------------------
#  Verrou d'hebergement + adresses Tailscale
# ---------------------------------------------------------------------
$LockFile  = Join-Path $Repo 'host.lock'
$HostsFile = Join-Path $Repo 'hosts.json'
$Ts        = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'

function Get-Lock { if (Test-Path $LockFile) { try { Get-Content $LockFile -Raw | ConvertFrom-Json } catch { $null } } }
function Lock-Seen($l) {
  if (-not $l -or -not $l.seen) { return $null }
  if ($l.seen -is [datetime]) { return $l.seen.ToLocalTime() }
  try { return [datetime]::Parse([string]$l.seen, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() } catch { return $null }
}
function Lock-IsFresh($l) { $s = Lock-Seen $l; return [bool]($s -and ((Get-Date) - $s).TotalMinutes -lt $StaleMinutes) }
function Write-Lock {
  if (-not $script:LockSince) { $script:LockSince = (Get-Date).ToUniversalTime().ToString('o') }
  $o = [ordered]@{ host = $Me; since = $script:LockSince; seen = (Get-Date).ToUniversalTime().ToString('o'); ip = (Get-MyIp) }
  Write-Utf8 $LockFile (ConvertTo-Json $o)
}
function Get-MyIp {
  if (-not (Test-Path $Ts)) { return $null }
  $ip = & $Ts ip -4 2>$null | Select-Object -First 1
  if ($ip -match '^\d+\.\d+\.\d+\.\d+$') { return $ip } else { return $null }
}
function Get-Hosts { if (Test-Path $HostsFile) { try { return (Get-Content $HostsFile -Raw | ConvertFrom-Json) } catch {} }; return [pscustomobject]@{} }
function Update-HostsFile {
  $ip = Get-MyIp; if (-not $ip) { return }
  $h = Get-Hosts
  if ($h.PSObject.Properties[$Me]) { if ($h.$Me -eq $ip) { return }; $h.$Me = $ip } else { $h | Add-Member -NotePropertyName $Me -NotePropertyValue $ip }
  Write-Utf8 $HostsFile (ConvertTo-Json $h)
}
function Test-Tcp([string]$ip, [int]$port, [int]$ms = 1500) {
  if (-not $ip) { return $false }
  $c = New-Object Net.Sockets.TcpClient
  try { return ($c.ConnectAsync($ip, $port).Wait($ms) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

function Update-LauncherServers {
  $dir  = Join-Path $User 'Launcher'
  $file = Join-Path $dir 'LauncherSettings.json'
  [IO.Directory]::CreateDirectory($dir) | Out-Null
  $s = $null
  if (Test-Path $file) { try { $s = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
  if (-not $s) { $s = [pscustomobject]@{} }
  $keep = @()
  if ($s.PSObject.Properties['Servers'] -and $s.Servers) { $keep = @($s.Servers | Where-Object { $_.Name -notlike 'Serveur de *' -and $_.Name -ne 'Coop (serveur du pote)' }) }
  $id = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  foreach ($p in (Get-Hosts).PSObject.Properties) {
    if ($p.Name -eq $Me) { continue }
    $id++
    $keep += [pscustomobject]@{ Name = "Serveur de $($p.Name)"; IpAddress = "$($p.Value):$Port"; ServerId = [string]$id }
  }
  if ($s.PSObject.Properties['Servers']) { $s.Servers = $keep } else { $s | Add-Member -NotePropertyName Servers -NotePropertyValue $keep }
  Write-Utf8 $file (ConvertTo-Json $s -Depth 10)
}

# Fika annonce cette adresse quand on cree un raid (adresse Tailscale = joignable par les potes)
function Set-FikaForceIp($ip) {
  if (-not $ip) { return }
  $dir = Join-Path $Spt 'BepInEx\config'
  $cfg = Join-Path $dir 'com.fika.core.cfg'
  [IO.Directory]::CreateDirectory($dir) | Out-Null
  if (Test-Path $cfg) {
    $txt = [IO.File]::ReadAllText($cfg)
    if ($txt -match '(?m)^Force IP = .*$') { $new = [regex]::Replace($txt, '(?m)^Force IP = .*$', "Force IP = $ip") }
    else { $new = $txt.TrimEnd() + "`r`n`r`n[Network]`r`n`r`nForce IP = $ip`r`n" }
    if ($new -ne $txt) { Write-Utf8 $cfg $new }
  } else {
    Write-Utf8 $cfg "[Network]`r`n`r`nForce IP = $ip`r`n"
  }
}

# ---------------------------------------------------------------------
#  Mods : installe ce que coop.json demande
# ---------------------------------------------------------------------
function Ensure-Mods {
  $coop = Get-Content (Join-Path $Repo 'coop.json') -Raw | ConvertFrom-Json
  $state = Join-Path $LocalDir 'mods-installes.json'
  $done = @()
  if (Test-Path $state) {
    # PowerShell 5.1 renvoie un tableau JSON comme UN objet : on l'aplatit (et on ne garde que les adresses)
    try { $done = @((Get-Content $state -Raw | ConvertFrom-Json) | ForEach-Object { $_ } | ForEach-Object { if ($_ -is [string]) { $_ } elseif ($_.value) { $_.value } } | ForEach-Object { [string]$_ } | Select-Object -Unique) } catch { $done = @() }
  }
  $todo = @($coop.mods | Where-Object { $done -notcontains $_.url })
  if ($todo.Count -eq 0) { return }
  W '  Mise a jour des mods...' Cyan
  $7z = @("$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $7z) {
    W '  Installation de 7-Zip...'
    winget install --id 7zip.7zip -e --source winget --accept-package-agreements --accept-source-agreements --silent --disable-interactivity | Out-Null
    $7z = "$env:ProgramFiles\7-Zip\7z.exe"
    if (-not (Test-Path $7z)) { Stop-WithMessage '7-Zip est necessaire. Installe-le depuis https://www.7-zip.org puis relance.' }
  }
  $dl = Join-Path $Work 'telechargements'; [IO.Directory]::CreateDirectory($dl) | Out-Null
  foreach ($m in $todo) {
    $f = Join-Path $dl ([IO.Path]::GetFileName($m.url))
    W "    $($m.name) $($m.version)..." -NoNewline
    try { Invoke-WebRequest -UseBasicParsing $m.url -OutFile $f } catch { Stop-WithMessage "Telechargement impossible : $($m.url)" }
    & $7z x $f "-o$Spt" -y -bso0 -bsp0 | Out-Null
    if ($LASTEXITCODE -gt 1) { Stop-WithMessage "Extraction impossible : $($m.name)" }
    W ' OK' Green
    $done = @($done) + [string]$m.url
    Write-Utf8 $state (ConvertTo-Json -InputObject ([string[]]$done))
  }
  # l'archive d'un mod contient ses reglages par defaut : on remet nos reglages partages
  foreach ($k in (Get-Keys $Base)) { if ($k -notlike 'profiles\*') { Copy-Key $Base $User $k } }
}

# ---------------------------------------------------------------------
#  Synchronisation
#   Policy : Ask (demande si conflit) | Auto (laisse les conflits de cote)
#            LocalWins (l'hote fait foi) | RemoteWins (1re installation)
#   Lock   : '' | take | keep | release
# ---------------------------------------------------------------------
$script:SyncState = 'jamais'; $script:SyncTime = $null; $script:SyncLeft = @(); $script:LastOk = $null; $script:ForceFrom = $null

function Set-SyncResult([string]$state, $left = @()) {
  $script:SyncState = $state; $script:SyncLeft = @($left); $script:SyncTime = Get-Date
  if ($state -eq 'ok') { $script:LastOk = Get-Date }
  return $state
}

function Resolve-Conflicts($keys) {
  $res = [pscustomobject]@{ Pull = @(); Push = @() }
  $i = 0
  foreach ($k in $keys) {
    $i++
    $isProfile = $k -like 'profiles\*'
    $lp = Join-Path $User $k; $rp = Join-Path $Save $k
    $li = if ($isProfile) { Get-ProfileInfo $lp } else { $null }
    $ri = if ($isProfile) { Get-ProfileInfo $rp } else { $null }
    $gl = @(GitOut log -1 '--format=%an|%cd' '--date=format:%d/%m %H:%M' -- (Literal $k))
    $rWho = ''; $rWhen = ''
    if ($gl.Count -gt 0 -and $gl[0]) { $rWho, $rWhen = ([string]$gl[0]) -split '\|', 2 }
    $lWhen = if (Test-Path -LiteralPath $lp) { (Get-Item -LiteralPath $lp).LastWriteTime.ToString('dd/MM HH:mm') } else { '' }

    Header "CONFLIT DE SAUVEGARDE   ($i/$(@($keys).Count))"
    if ($isProfile) {
      $nick = if ($ri -and $ri.Nick) { $ri.Nick } elseif ($li) { $li.Nick } else { $k }
      W "  Le profil " -NoNewline; W $nick White -NoNewline; W " a ete modifie a DEUX endroits en meme temps."
    } else {
      W "  Le reglage " -NoNewline; W $k White -NoNewline; W " a ete modifie a DEUX endroits."
    }
    W ''
    foreach ($side in @(@{ N = '1'; T = 'Version GitHub  '; I = $ri; P = $rp; When = $rWhen; Who = $rWho },
                        @{ N = '2'; T = 'Version de ce PC'; I = $li; P = $lp; When = $lWhen; Who = $Me })) {
      W "   [$($side.N)] $($side.T)   " White -NoNewline
      if (-not (Test-Path -LiteralPath $side.P)) { W 'fichier supprime' DarkYellow; continue }
      if ($side.I) { W ("niv. {0,-3} {1,10} xp" -f $side.I.Level, (Fmt-Xp $side.I.Xp)) Cyan -NoNewline; W '   ' -NoNewline }
      W "$($side.When)" Gray -NoNewline
      if ($side.Who) { W "  ($($side.Who))" DarkGray } else { W '' }
    }
    $def = '1'
    if ($isProfile -and $li -and $ri -and $li.Xp -gt $ri.Xp) { $def = '2' }
    W ''
    if ($isProfile -and $li -and $ri -and $li.Xp -ne $ri.Xp) { W "  Conseil : [$def], c'est la plus avancee." Green }
    W '  L''autre version reste dans les backups et l''historique : rien n''est perdu.' DarkGray
    W ''
    do {
      $a = Read-Host "  Garder quelle version ? 1 ou 2  (Entree = $def, A = annuler)"
      if ([string]::IsNullOrWhiteSpace($a)) { $a = $def }
      $a = $a.Trim().ToUpper()
    } until (@('1', '2', 'A') -contains $a)
    if ($a -eq 'A') { return $null }
    if ($a -eq '1') { $res.Pull += $k } else { $res.Push += $k }
  }
  return $res
}

function Invoke-Sync([string]$Policy = 'Auto', [string]$Lock = '', [string]$Msg = 'synchro') {
  $serverUp = [bool](Get-Process SPT.Server -ErrorAction SilentlyContinue)
  for ($try = 0; $try -lt 4; $try++) {
    if (-not (Repo-Refresh)) { return (Set-SyncResult 'offline') }
    $cur = Get-Lock
    if ($Lock -eq 'take' -and $cur -and $cur.host -ne $Me -and $cur.host -ne $script:ForceFrom) { return (Set-SyncResult 'locked') }
    $plan = Get-SyncPlan
    $pull = @($plan.Pull); $push = @($plan.Push); $conf = @($plan.Conflicts); $left = @()
    switch ($Policy) {
      'LocalWins'  { $push = @($push + $pull + $conf); $pull = @() }
      'RemoteWins' { $pull = @($pull + $push + $conf); $push = @() }
      'Ask'        {
        if ($conf.Count -gt 0) {
          if ($serverUp) { $left = $conf }
          else {
            $res = Resolve-Conflicts $conf
            if ($null -eq $res) { return (Set-SyncResult 'cancelled') }
            $pull = @($pull + $res.Pull); $push = @($push + $res.Push)
          }
        }
      }
      default      { $left = $conf }
    }
    # jamais ecrire dans les profils pendant qu'un serveur SPT tourne (il les ecraserait)
    if ($pull.Count -gt 0 -and $serverUp -and $Policy -ne 'LocalWins') { $left = @($left + $pull); $pull = @() }

    Backup-Local $pull
    foreach ($k in $pull) { Copy-Key $Save $User $k }
    foreach ($k in $push) { Copy-Key $User $Save $k }
    switch ($Lock) {
      'take'    { Write-Lock; Update-HostsFile }
      'keep'    { if (-not $cur -or $cur.host -eq $Me) { Write-Lock } }
      'release' { if ($cur -and $cur.host -eq $Me) { Remove-Item $LockFile -Force } }
    }
    $r = Commit-Push "[$Me] $Msg"
    if ($r -eq 'ok' -or $r -eq 'nochange') {
      Update-Base $left
      if ($left.Count -gt 0) { return (Set-SyncResult 'conflict' $left) }
      return (Set-SyncResult 'ok')
    }
    if ($r -eq 'offline') { return (Set-SyncResult 'offline') }
    # 'rejected' : quelqu'un a envoye entre-temps -> on recommence
  }
  return (Set-SyncResult 'offline')
}

# ---------------------------------------------------------------------
#  Ecrans
# ---------------------------------------------------------------------
function Show-SaveLine {
  Label 'SAUVEGARDE'
  switch ($script:SyncState) {
    'ok'        { W '[OK] A JOUR' Green -NoNewline; W '   ce PC = GitHub' DarkGray }
    'conflict'  { W "[!!] CONFLIT sur $($script:SyncLeft.Count) fichier(s)" Red -NoNewline; W '   -> touche 3 pour choisir' Yellow }
    'offline'   { W '[??] GitHub injoignable (Internet ?)' Yellow -NoNewline; W '   nouvel essai automatique' DarkGray }
    'server'    { W '[..] un serveur SPT tourne sur ce PC' Yellow -NoNewline; W '   synchro a sa fermeture' DarkGray }
    'cancelled' { W '[!!] conflit non regle' Red -NoNewline; W '   -> touche 3' Yellow }
    default     { W "[..] $($script:SyncState)" Yellow }
  }
  $last = @(GitOut log -1 '--format=%an, le %cd' '--date=format:%d/%m a %H:%M' -- save)
  Label ''; W ("verifie " + (Ago $script:SyncTime) + $(if ($last.Count -gt 0 -and $last[0]) { "   |   dernier envoi : $($last[0])" } else { '' })) DarkGray
}

function Show-Dashboard {
  Header 'tableau de bord'
  Show-SaveLine
  W ''
  Label 'HOTE'
  $l = Get-Lock
  $script:OtherHost = $null
  if (-not $l) { W 'personne n''heberge en ce moment' Gray }
  elseif ($l.host -eq $Me) { W 'TOI' Green }
  else {
    $seen = Lock-Seen $l
    if (Lock-IsFresh $l) {
      $script:OtherHost = $l.host
      W "$($l.host) heberge" Green -NoNewline; W "   (signe de vie $(Ago $seen))" DarkGray
      $ip = (Get-Hosts).($l.host)
      Label ''
      if (Test-Tcp $ip $Port) { W "serveur de $($l.host) joignable" Green } else { W "serveur de $($l.host) pas encore joignable (il demarre ?)" Yellow }
    } else {
      W "$($l.host) ne donne plus signe de vie depuis $(Ago $seen)" Yellow
      Label ''; W '(PC eteint ou plante ?) -> tu peux reprendre la main avec 1' DarkGray
    }
  }
  W ''
  Label 'JOUEURS'
  $profiles = @(Get-ChildItem -LiteralPath (Join-Path $Save 'profiles') -File -Filter *.json -ErrorAction SilentlyContinue)
  if ($profiles.Count -eq 0) { W 'aucun profil pour l''instant' Gray }
  $first = $true
  foreach ($p in $profiles) {
    $i = Get-ProfileInfo $p.FullName
    if (-not $first) { Label '' }; $first = $false
    W ("{0,-18}" -f $i.Nick) White -NoNewline; W ("niv. {0,-3}  {1,10} xp" -f $i.Level, (Fmt-Xp $i.Xp)) Cyan
  }
  W ''
  Label 'RESEAU'
  $ip = Get-MyIp
  if ($ip) { W "Tailscale connecte ($ip)" Green } else { W 'Tailscale deconnecte : ouvre Tailscale (icone pres de l''horloge)' Yellow }
  W ''
  Thin
  W '   [1] ' Cyan -NoNewline; W 'JOUER ' White -NoNewline; W '- heberger la partie (solo, ou les potes te rejoignent)'
  if ($script:OtherHost) { W '   [2] ' Cyan -NoNewline; W 'REJOINDRE ' White -NoNewline; W "la partie de $($script:OtherHost)" }
  else { W '   [2] REJOINDRE (personne n''heberge)' DarkGray }
  W '   [3] ' Cyan -NoNewline; W 'SYNCHRONISER ' White -NoNewline; W 'maintenant / regler un conflit'
  W '   [4] ' Cyan -NoNewline; W 'HISTORIQUE ' White -NoNewline; W '- revenir a une ancienne sauvegarde'
  W '   [Q] ' Cyan -NoNewline; W 'Quitter'
  Thin
  W '   (mise a jour automatique toutes les minutes)' DarkGray
}

function Start-Launcher {
  if (-not (Get-Process SPT.Launcher -ErrorAction SilentlyContinue)) { Start-Process (Join-Path $Rt 'SPT.Launcher.exe') -WorkingDirectory $Rt }
}

function Run-Join {
  Header 'REJOINDRE'
  Repo-Refresh | Out-Null
  $l = Get-Lock
  if (-not $l -or $l.host -eq $Me -or -not (Lock-IsFresh $l)) { W '  Personne n''heberge en ce moment. Choisis 1 pour heberger (meme pour jouer seul).' Yellow; Pause-Enter; return }
  Ensure-Mods
  Update-LauncherServers
  Set-FikaForceIp (Get-MyIp)
  $ip = (Get-Hosts).($l.host)
  if (Test-Tcp $ip $Port 3000) { W "  [OK] Le serveur de $($l.host) repond." Green }
  else { W "  [..] Le serveur de $($l.host) ne repond pas encore (il demarre peut-etre)." Yellow }
  Start-Launcher
  W ''
  W "  Dans le launcher : choisis " -NoNewline; W "Serveur de $($l.host)" White -NoNewline; W ', connecte-toi, puis Start Game.'
  W '  En jeu : rejoins son raid, ou cree le tien pour jouer seul.' Gray
  W '  Ta progression est enregistree chez lui et envoyee sur GitHub par sa fenetre SPT Coop.' DarkGray
  Pause-Enter 'Entree pour revenir au tableau de bord'
}

function Show-HostPanel($next, $gameUp, [string]$note) {
  Header 'TU HEBERGES'
  Label 'SERVEUR'; W "EN MARCHE   (port $Port)" Green
  $ip = Get-MyIp
  Label 'LES POTES'; W "choisissent 'Serveur de $Me' dans le launcher" White
  if ($ip) { Label ''; W "adresse Tailscale : $ip`:$Port" DarkGray }
  W ''
  Label 'SAUVEGARDE'
  switch ($script:SyncState) {
    'ok'      { W "[OK] envoyee sur GitHub a $('{0:HH:mm}' -f $script:LastOk)" Green -NoNewline; W "   ($(Ago $script:LastOk))" DarkGray }
    'offline' { W '[!!] envoi impossible (Internet ?) - nouvel essai automatique' Yellow }
    default   { W "[..] $($script:SyncState)" Yellow }
  }
  Label ''; W "prochaine sauvegarde auto a $('{0:HH:mm}' -f $next)" DarkGray
  W ''
  Label 'JEU'; if ($gameUp) { W 'en cours' Green } else { W 'ferme' Gray }
  $l = Get-Lock
  if ($l -and $l.host -ne $Me) { W ''; W "  [!!] $($l.host) a pris la main sur l'hebergement ! Finis ta session (F)." Red }
  W ''
  Thin
  W '   [S] ' Cyan -NoNewline; W 'Sauvegarder maintenant'
  W '   [F] ' Cyan -NoNewline; W 'FINIR ' White -NoNewline; W ': arrete le serveur et envoie la sauvegarde (quitte le jeu avant)'
  Thin
  W '   Ne ferme pas cette fenetre avec la croix : utilise F.' Yellow
  if ($note) { W ''; W "   $note" Yellow }
}

function Host-Loop($srv) {
  if (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) {
    W '  Demarrage du serveur' -NoNewline
    $i = 0
    while (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) -and $i -lt 240 -and -not $srv.HasExited) { Start-Sleep 1; $i++; if ($i % 3 -eq 0) { W '.' -NoNewline } }
    W ''
  }
  if ($srv.HasExited) { W '  [X] Le serveur s''est arrete au demarrage (regarde sa fenetre).' Red }
  else {
    Start-Launcher
    $next = (Get-Date).AddMinutes($AutosaveMinutes)
    $gameSeen = $null; $note = ''
    if (-not $script:LastOk) { $script:LastOk = Get-Date }
    while (-not $srv.HasExited) {
      $gameUp = [bool](Get-Process EscapeFromTarkov -ErrorAction SilentlyContinue)
      if ($gameUp) { $gameSeen = Get-Date }
      if ((Get-Date) -ge $next) {
        Invoke-Sync -Policy LocalWins -Lock keep -Msg 'sauvegarde auto' | Out-Null
        $next = (Get-Date).AddMinutes($AutosaveMinutes)
      }
      Show-HostPanel $next $gameUp $note
      $note = ''
      $k = Read-KeyTimeout 10
      if ($k -eq 'S') {
        W '   Envoi...' Cyan
        Invoke-Sync -Policy LocalWins -Lock keep -Msg 'sauvegarde manuelle' | Out-Null
        $next = (Get-Date).AddMinutes($AutosaveMinutes)
      }
      elseif ($k -eq 'F') {
        if (Get-Process EscapeFromTarkov -ErrorAction SilentlyContinue) { $note = 'Quitte d''abord le jeu (menu principal -> Quitter), puis appuie sur F.'; continue }
        if ($gameSeen) {
          $wait = $ServerSaveSec - [int]((Get-Date) - $gameSeen).TotalSeconds
          while ($wait -gt 0) {
            W ("`r   Le serveur enregistre la partie... {0,3} s " -f $wait) Cyan -NoNewline
            Start-Sleep 1; $wait--
          }
          W ''
        }
        Get-Process SPT.Launcher -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue
        try { $srv.WaitForExit(10000) | Out-Null } catch {}
        break
      }
    }
  }
  Header 'FIN DE SESSION'
  W '  Envoi de la sauvegarde sur GitHub...' Cyan
  Start-Sleep 2
  $r = Invoke-Sync -Policy LocalWins -Lock release -Msg 'fin de session'
  W ''
  if ($r -eq 'ok') {
    W '  ##############################################################' Green
    W '  #   [OK] SAUVEGARDE ENVOYEE - hebergement libere              #' Green
    W '  #   N''importe qui peut maintenant heberger a son tour.        #' Green
    W '  ##############################################################' Green
  } else {
    W '  [!!] Envoi impossible pour l''instant (Internet ?).' Red
    W '       La sauvegarde est gardee sur ce PC : relance SPT Coop des que possible,' Yellow
    W '       elle partira toute seule. En attendant, les autres ne voient pas ta partie.' Yellow
  }
  Pause-Enter 'Entree pour revenir au tableau de bord'
}

function Run-Host {
  Header 'HEBERGER'
  $srv = Get-Process SPT.Server -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($srv) {
    W '  Un serveur SPT est deja ouvert sur ce PC sans SPT Coop.' Yellow
    W '  Ferme sa fenetre (la synchro doit charger la derniere sauvegarde avant).' Yellow
    Pause-Enter 'Ferme-le, puis appuie sur Entree'
    if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { W '  Il tourne toujours : retour au menu.' Red; Pause-Enter; return }
  }
  W '  Verification de qui heberge...' DarkGray
  Repo-Refresh | Out-Null
  $script:ForceFrom = $null
  $l = Get-Lock
  if ($l -and $l.host -ne $Me) {
    if (Lock-IsFresh $l) {
      W "  $($l.host) heberge deja en ce moment." Yellow
      W '  Rejoins-le plutot (touche 2) : tu peux quand meme faire tes raids seul sur son serveur.' White
      W '  Si tu es SUR que son serveur est ferme, tape FORCER.' DarkYellow
      if ((Read-Host '  Ta reponse (Entree = retour)') -ne 'FORCER') { return }
    } else {
      W "  $($l.host) ne donne plus signe de vie depuis $(Ago (Lock-Seen $l)) (PC eteint ou plante ?)." Yellow
      W '  Ce qu''il n''a pas pu envoyer sera propose en cas de conflit quand il reviendra.' DarkGray
      if ((Read-Host '  Prendre la main ? (o/n)') -notmatch '^[oOyY]') { return }
    }
    $script:ForceFrom = $l.host
  }
  Ensure-Mods
  W '  Recuperation de la derniere sauvegarde...' Cyan
  $script:LockSince = $null
  $r = Invoke-Sync -Policy Ask -Lock take -Msg 'commence a heberger'
  if ($r -eq 'locked')    { W '  Quelqu''un vient de commencer a heberger juste avant toi : rejoins-le (touche 2) !' Yellow; Pause-Enter; return }
  if ($r -eq 'cancelled') { return }
  if ($r -eq 'offline') {
    W '  GitHub injoignable : tu peux jouer, la sauvegarde partira des que possible.' Yellow
    W '  Attention : tant que ce n''est pas envoye, les autres ne voient pas ta partie.' Yellow
    if ((Read-Host '  Jouer quand meme ? (o/n)') -notmatch '^[oOyY]') { return }
  }
  W '  [OK] Sauvegarde chargee, hebergement reserve a ton nom.' Green
  Update-LauncherServers
  Set-FikaForceIp (Get-MyIp)
  $srv = Start-Process (Join-Path $Rt 'SPT.Server.exe') -WorkingDirectory $Rt -PassThru -WindowStyle Minimized
  Host-Loop $srv
}

function Run-History {
  Header 'HISTORIQUE DES SAUVEGARDES'
  if (-not (Repo-Refresh)) { W '  GitHub injoignable.' Yellow; Pause-Enter; return }
  $log = @(GitOut log -25 '--format=%h|%cd|%s' '--date=format:%d/%m %H:%M' -- save)
  if ($log.Count -eq 0 -or -not $log[0]) { W '  Aucun historique.'; Pause-Enter; return }
  $i = 0
  foreach ($e in $log) { $i++; $p = ([string]$e) -split '\|', 3; W ("   [{0,2}] " -f $i) Cyan -NoNewline; W ("{0}   {1}" -f $p[1], $p[2]) }
  W ''
  $a = Read-Host '  Numero de la version a restaurer (Entree = retour)'
  if (-not ($a -match '^\d+$') -or [int]$a -lt 1 -or [int]$a -gt $log.Count) { return }
  $p = ([string]$log[[int]$a - 1]) -split '\|', 3
  $l = Get-Lock
  if ($l -and $l.host -ne $Me -and (Lock-IsFresh $l)) { W "  $($l.host) heberge en ce moment : restaure quand il aura fini." Red; Pause-Enter; return }
  if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { W '  Ferme d''abord le serveur SPT.' Red; Pause-Enter; return }

  Remove-Item -LiteralPath $Save -Recurse -Force -ErrorAction SilentlyContinue
  Git checkout $p[0] -- save | Out-Null
  Header "RESTAURER LA VERSION DU $($p[1]) ?"
  foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $Save 'profiles') -File -Filter *.json -ErrorAction SilentlyContinue)) {
    $pi = Get-ProfileInfo $f.FullName
    W ("   {0,-18}" -f $pi.Nick) White -NoNewline; W ("niv. {0,-3}  {1,10} xp" -f $pi.Level, (Fmt-Xp $pi.Xp)) Cyan
  }
  W ''
  W '  La version actuelle reste dans l''historique (on peut y revenir).' DarkGray
  if ((Read-Host '  Confirmer la restauration pour tout le monde ? (o/n)') -notmatch '^[oOyY]') { Repo-Refresh | Out-Null; return }
  $all = @{}
  foreach ($r in @($User, $Save)) { foreach ($k in (Get-Keys $r)) { $all[$k] = $true } }
  Backup-Local @($all.Keys)
  foreach ($k in @($all.Keys)) { Copy-Key $Save $User $k }
  $r = Commit-Push "[$Me] restauration de la sauvegarde du $($p[1])"
  if ($r -eq 'ok' -or $r -eq 'nochange') { Update-Base @(); Set-SyncResult 'ok' | Out-Null; W '  [OK] Sauvegarde restauree et envoyee.' Green }
  else { W '  Restauree sur ce PC ; elle sera envoyee a la prochaine synchro.' Yellow }
  Pause-Enter
}

# Session precedente mal fermee (croix, plantage, coupure) ?
function Recover-IfNeeded {
  Repo-Refresh | Out-Null
  $l = Get-Lock
  if (-not $l -or $l.host -ne $Me) { return }
  $srv = Get-Process SPT.Server -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($srv) {
    Header 'REPRISE'
    W '  Ton serveur tourne toujours : reprise de la sauvegarde automatique.' Cyan
    $script:LockSince = $l.since
    Start-Sleep 2
    Host-Loop $srv
  } else {
    Header 'REPRISE'
    W '  Ta derniere session d''hebergement n''a pas ete fermee proprement.' Yellow
    W '  Envoi de ta sauvegarde et liberation de l''hebergement...' Cyan
    $r = Invoke-Sync -Policy LocalWins -Lock release -Msg 'fin de session (reprise)'
    if ($r -eq 'ok') { W '  [OK] C''est fait.' Green } else { W '  [!!] Envoi impossible pour l''instant, nouvel essai plus tard.' Yellow }
    Start-Sleep 2
  }
}

function Run-Menu {
  Recover-IfNeeded
  Ensure-Mods
  Set-FikaForceIp (Get-MyIp)
  Update-LauncherServers
  while ($true) {
    if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { Repo-Refresh | Out-Null; Set-SyncResult 'server' | Out-Null }
    else { Invoke-Sync -Policy Auto -Msg 'synchro' | Out-Null }
    Show-Dashboard
    switch (Read-KeyTimeout 60) {
      '1' { Run-Host }
      '2' { if ($script:OtherHost) { Run-Join } }
      '3' {
        Header 'SYNCHRONISATION'
        if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { W '  Un serveur SPT tourne : ferme-le d''abord.' Yellow; Pause-Enter }
        else { $r = Invoke-Sync -Policy Ask -Msg 'synchro'; if ($r -eq 'ok') { W '  [OK] A jour.' Green; Start-Sleep 1 } }
      }
      '4' { Run-History }
      'Q' { return }
    }
  }
}

# =====================================================================
if (-not (Test-Path (Join-Path $Rt 'SPT.Server.exe'))) { Stop-WithMessage "SPT introuvable dans $Spt" }

switch ($Mode) {
  'Setup' {
    Ensure-Mods
    Set-FikaForceIp (Get-MyIp)
    $first = @(Get-ChildItem -LiteralPath $Base -Recurse -File -ErrorAction SilentlyContinue).Count -eq 0
    $r = Invoke-Sync -Policy $(if ($first) { 'RemoteWins' } else { 'Auto' }) -Msg 'synchro'
    Update-LauncherServers
    W "  Sauvegarde : $r" $(if ($r -eq 'ok') { 'Green' } else { 'Yellow' })
    exit 0
  }
  'Sync' {
    $r = Invoke-Sync -Policy $Policy -Msg 'synchro'
    W "  Sauvegarde : $r" $(if ($r -eq 'ok') { 'Green' } else { 'Yellow' })
    exit 0
  }
  'Host'  { Recover-IfNeeded; Run-Host; Run-Menu }
  'Join'  { Recover-IfNeeded; Invoke-Sync -Policy Auto | Out-Null; Run-Join; Run-Menu }
  default { Run-Menu }
}
