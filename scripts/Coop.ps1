# =====================================================================
#  SPT Coop v3 - tableau de bord de la sauvegarde partagée (dépôt GitHub)
#
#  Menu  : état de la save, qui héberge, jouer / rejoindre / mods / réglages
#  Host  : héberger (solo ou coop), sauvegarde auto toutes les 3 min,
#          réglages de partie (R) avec redémarrage du serveur pour les appliquer
#  Join  : rejoindre la partie de l'hôte
#  Setup : préparation (utilisé par l'installateur)
#  Sync  : synchronise une fois et quitte
#
#  Synchro "à 3 versions" pour chaque fichier (profil, réglage de mod) :
#    ce PC  /  GitHub  /  base = dernière version synchronisée sur ce PC
#    - un seul côté a changé  -> appliqué automatiquement
#    - les deux ont changé    -> réglage (JSON) : fusion champ par champ, on ne demande
#                                que si la MÊME valeur a changé des deux côtés ;
#                                profil : CONFLIT, on demande quelle version garder
#  Rien n'est perdu : backups locaux + historique GitHub.
# =====================================================================
param(
  [ValidateSet('Menu','Host','Join','Setup','Sync')][string]$Mode = 'Menu',
  [ValidateSet('Ask','Auto','LocalWins','RemoteWins')][string]$Policy = 'Ask',
  [switch]$Updated     # relancé tout seul après une mise à jour (voir Restart-IfUpdated)
)
$script:Self = $PSCommandPath

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo            = Split-Path $PSScriptRoot -Parent
$LocalDir        = Join-Path $env:LOCALAPPDATA 'SPT-Coop'
$LocalCfg        = Join-Path $LocalDir 'config.json'
$AutosaveMinutes = 3
$StaleMinutes    = 15     # sans signe de vie de l'hôte depuis 15 min -> on peut reprendre la main
$ServerSaveSec   = 3      # quitter le jeu par le menu (Quitter) fait enregistrer le profil tout de suite
                          # par le serveur (client/game/logout) : 3 s suffisent pour qu'il soit écrit
$Interactive     = ($Mode -eq 'Menu' -or $Mode -eq 'Host' -or $Mode -eq 'Join')

. (Join-Path $PSScriptRoot 'lib\Ui.ps1')
. (Join-Path $PSScriptRoot 'lib\Json.ps1')

function Write-Utf8([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false)) }
function Stop-WithMessage([string]$t) {
  Write-Host ''; Write-Host "  [X] $t" -ForegroundColor Red
  if ($Interactive) { Write-Host ''; Read-Host '  Entree / Enter' | Out-Null }
  exit 1
}

# ---------------------------------------------------------------------
#  Configuration locale (propre à chaque joueur)
# ---------------------------------------------------------------------
if (-not (Test-Path $LocalCfg)) { Stop-WithMessage "Configuration locale absente ($LocalCfg). Relance le script d'installation." }
$Cfg = Get-Content $LocalCfg -Raw | ConvertFrom-Json
$Me  = [string]$Cfg.Name; $script:Me = $Me
$Spt = [string]$Cfg.SptRoot
if ($Cfg.PSObject.Properties['Lang'] -and $Cfg.Lang) { $script:Lang = [string]$Cfg.Lang }
else { $script:Lang = $(if ((Get-Culture).TwoLetterISOLanguageName -eq 'fr') { 'fr' } else { 'en' }) }
function Save-Cfg {
  if ($Cfg.PSObject.Properties['Lang']) { $Cfg.Lang = $script:Lang } else { $Cfg | Add-Member -NotePropertyName Lang -NotePropertyValue $script:Lang }
  Write-Utf8 $LocalCfg (ConvertTo-Json $Cfg)
}

$Rt      = Join-Path $Spt 'SPT_Runtime'
$User    = Join-Path $Rt 'user'
$Save    = Join-Path $Repo 'save'
$Work    = Join-Path $Spt '_coop-local'       # sur le même disque que SPT
$Base    = Join-Path $Work 'base'
$Backups = Join-Path $Work 'backups'
foreach ($d in @($Work, $Base, $Backups)) { [IO.Directory]::CreateDirectory($d) | Out-Null }
$Port = 6969; $SptVersion = '4.1.6'
try { $c0 = Get-Content (Join-Path $Repo 'coop.json') -Raw | ConvertFrom-Json; $Port = [int]$c0.port; $SptVersion = [string]$c0.sptVersion } catch {}

# ---------------------------------------------------------------------
#  Git (chemin exact de git.exe : aucune fonction ne doit s'appeler elle-même)
# ---------------------------------------------------------------------
$GitExe = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
if (-not $GitExe) {
  foreach ($d in @("$env:ProgramFiles\Git\cmd", "${env:ProgramFiles(x86)}\Git\cmd", "$env:LOCALAPPDATA\Programs\Git\cmd")) {
    if (Test-Path (Join-Path $d 'git.exe')) { $GitExe = Join-Path $d 'git.exe'; break }
  }
}
if (-not $GitExe) { Stop-WithMessage 'Git introuvable / Git not found. Relance l''installateur.' }

function Git { $out = & $GitExe -C $Repo @args 2>&1 | Out-String; $script:GitOut = $out; return ($LASTEXITCODE -eq 0) }
function GitOut { $o = & $GitExe -C $Repo @args 2>$null; if ($LASTEXITCODE -eq 0) { $o } }
function Repo-Refresh {
  # Le dépôt local n'est qu'un miroir de GitHub : les vraies données locales sont dans SPT.
  if (-not (Git fetch -q origin)) { $script:Online = $false; return $false }
  $script:Online = $true
  Git reset -q --hard origin/main | Out-Null
  Git clean -q -fd | Out-Null
  return $true
}
# ---------------------------------------------------------------------
#  Mise à jour automatique (OTA)
#  Les scripts vivent dans le dépôt : chaque synchro les met à jour sur le disque.
#  Si le dossier scripts\ a changé depuis le lancement, la fenêtre se relance
#  toute seule sur la nouvelle version (sans rien perdre : un hébergement en cours
#  est repris tel quel, le serveur SPT continue de tourner).
# ---------------------------------------------------------------------
function Get-CodeVersion { $v = @(GitOut rev-parse 'HEAD:scripts'); if ($v.Count -and $v[0]) { return [string]$v[0] }; return '' }
function Restart-IfUpdated {
  if (-not $script:CodeVersion -or -not $Interactive) { return }
  $now = Get-CodeVersion
  if (-not $now -or $now -eq $script:CodeVersion) { return }
  Page (T 'Mise à jour' 'Update') 'update'
  Ln ("~Cyan~$(Spin) ~Gray~" + (T 'Nouvelle version de SPT Coop : redémarrage de la fenêtre...' 'New SPT Coop version: restarting the window...'))
  Screen-End
  Start-Sleep 1
  Cursor-On
  $exe = (Get-Process -Id $PID).Path
  & $exe -NoProfile -ExecutionPolicy Bypass -File $script:Self -Mode Menu -Updated
  exit $LASTEXITCODE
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
$script:CodeVersion = Get-CodeVersion   # version des scripts chargée dans cette fenêtre
$script:StartedAt   = Get-Date

# ---------------------------------------------------------------------
#  Fichiers synchronisés (jamais : credentials, certificats, clé API Fika)
# ---------------------------------------------------------------------
$SyncFiles = @(
  'mods\QuestingBots\config.json',
  'mods\Skwizzy.LootingBots\Config\config.json',
  'mods\Solarint-SAIN-ServerMod\CoreOverrides.json',
  'mods\[SVM] Server Value Modifier\Loader\loader.json'
)
$SyncDirs = @('mods\[SVM] Server Value Modifier\Presets', 'config-presets')   # config-presets : presets de la page /configs (SIC)

# ---------------------------------------------------------------------
#  Réglages du serveur SPT (SPT_Data\configs : ce que change la page web
#  http://127.0.0.1:6969/configs avec "Enregistrer sur le disque").
#  Clé "spt-configs\hideout.json" : dans SPT_Data\configs sur ce PC, dans
#  save\spt-configs sur GitHub. Seuls les fichiers que quelqu'un a modifiés
#  sont partagés ; les autres restent ceux d'origine de SPT.
#  "Modifié" = écrit après l'installation de SPT (les fichiers d'origine ont
#  tous la date d'installation). Une mise à jour de SPT qui remet les fichiers
#  d'origine ne fait donc pas perdre les réglages du groupe : ils sont remis.
# ---------------------------------------------------------------------
$SptCfgDir  = Join-Path $Rt 'SPT_Data\configs'
$SptCfgKey  = 'spt-configs\'
$SptCfgSkip = @('http.json')      # réseau : propre à chaque PC
function Is-SptCfgKey([string]$k) { return $k.StartsWith($SptCfgKey) }
# chemin d'un fichier synchronisé : sous user\ (ou save\, base\...), sauf les réglages serveur de ce PC
function Key-Path([string]$root, [string]$key) {
  if ($root -eq $User -and (Is-SptCfgKey $key)) { return (Join-Path $SptCfgDir $key.Substring($SptCfgKey.Length)) }
  return (Join-Path $root $key)
}
$script:SptInstallTime = $null
function SptCfg-InstallTime {
  # date la plus fréquente (à la minute) des fichiers de config = date d'installation de SPT
  if ($script:SptInstallTime) { return $script:SptInstallTime }
  $files = @(Get-ChildItem -LiteralPath $SptCfgDir -File -Filter *.json -ErrorAction SilentlyContinue)
  if (-not $files.Count) { return $null }
  $g = $files | Group-Object { $_.LastWriteTime.ToString('yyyyMMddHHmm') } | Sort-Object Count -Descending | Select-Object -First 1
  $script:SptInstallTime = [datetime]::ParseExact($g.Name, 'yyyyMMddHHmm', $null).AddMinutes(1)
  return $script:SptInstallTime
}
function SptCfg-IsEdited($file) { $t = SptCfg-InstallTime; return [bool]($t -and [Math]::Abs(($file.LastWriteTime - $t).TotalMinutes) -gt 3) }
function SptCfg-IsPristine([string]$key) {
  $p = Key-Path $User $key
  if (-not (Test-Path -LiteralPath $p)) { return $false }
  return (-not (SptCfg-IsEdited (Get-Item -LiteralPath $p)))
}

function Get-Keys([string]$root) {
  $k = New-Object System.Collections.Generic.List[string]
  $pd = Join-Path $root 'profiles'
  if (Test-Path -LiteralPath $pd) { Get-ChildItem -LiteralPath $pd -File -Filter *.json | ForEach-Object { $k.Add('profiles\' + $_.Name) } }
  foreach ($f in $SyncFiles) { if (Test-Path -LiteralPath (Join-Path $root $f)) { $k.Add($f) } }
  foreach ($d in $SyncDirs) {
    $p = Join-Path $root $d
    if (Test-Path -LiteralPath $p) { Get-ChildItem -LiteralPath $p -File | ForEach-Object { $k.Add("$d\" + $_.Name) } }
  }
  if ($root -eq $User) {
    # réglages serveur de ce PC : déjà partagés, ou modifiés ici
    foreach ($f in @(Get-ChildItem -LiteralPath $SptCfgDir -File -Filter *.json -ErrorAction SilentlyContinue)) {
      if ($SptCfgSkip -contains $f.Name) { continue }
      $kk = $SptCfgKey + $f.Name
      if ((Test-Path -LiteralPath (Join-Path $Save $kk)) -or (Test-Path -LiteralPath (Join-Path $Base $kk)) -or (SptCfg-IsEdited $f)) { $k.Add($kk) }
    }
  } else {
    $p = Join-Path $root 'spt-configs'
    if (Test-Path -LiteralPath $p) { Get-ChildItem -LiteralPath $p -File -Filter *.json | Where-Object { $SptCfgSkip -notcontains $_.Name } | ForEach-Object { $k.Add($SptCfgKey + $_.Name) } }
  }
  return , $k
}
function Get-Hash([string]$root, [string]$key) {
  $p = Key-Path $root $key
  if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA1).Hash } else { $null }
}
function Copy-Key([string]$fromRoot, [string]$toRoot, [string]$key) {
  $src = Key-Path $fromRoot $key; $dst = Key-Path $toRoot $key
  if (Test-Path -LiteralPath $src) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst)) | Out-Null
    Copy-Item -LiteralPath $src -Destination $dst -Force
  } elseif (Test-Path -LiteralPath $dst) {
    if ($toRoot -eq $User -and (Is-SptCfgKey $key)) { return }   # jamais supprimer un fichier de config de SPT
    Remove-Item -LiteralPath $dst -Force
  }
}
function Backup-Local($keys) {
  $todo = @($keys | Where-Object { $_ -and (Test-Path -LiteralPath (Key-Path $User $_)) })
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
    # fichier de config SPT d'origine ici (installation ou mise à jour de SPT) alors que le groupe
    # en a une version réglée : on remet celle du groupe
    if ((Is-SptCfgKey $k) -and $r -and (SptCfg-IsPristine $k)) { $plan.Pull += $k; continue }
    if ($l -eq $b) { $plan.Pull += $k; continue }        # seul GitHub a changé
    if ($r -eq $b) { $plan.Push += $k; continue }        # seul ce PC a changé
    $plan.Conflicts += $k                                 # les deux ont changé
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
#  Verrou d'hébergement + adresses Tailscale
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
# Fika annonce cette adresse quand on crée un raid (adresse Tailscale = joignable par les potes)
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

. (Join-Path $PSScriptRoot 'lib\Mods.ps1')
. (Join-Path $PSScriptRoot 'lib\Svm.ps1')

# ---------------------------------------------------------------------
#  Synchronisation
#   Policy : Ask (demande si conflit) | Auto (laisse les conflits de côté)
#            LocalWins (l'hôte fait foi) | RemoteWins (1re installation)
#   Lock   : '' | take | keep | release
# ---------------------------------------------------------------------
$script:SyncState = 'never'; $script:SyncTime = $null; $script:SyncLeft = @(); $script:LastOk = $null; $script:ForceFrom = $null

function Set-SyncResult([string]$state, $left = @()) {
  $script:SyncState = $state; $script:SyncLeft = @($left); $script:SyncTime = Get-Date
  if ($state -eq 'ok') { $script:LastOk = Get-Date }
  return $state
}

# ---------------------------------------------------------------------
#  Réglages (JSON) modifiés des deux côtés : fusion champ par champ
# ---------------------------------------------------------------------
function Get-JsonMerge([string]$k) {
  if ($k -like 'profiles\*' -or -not $k.EndsWith('.json')) { return $null }
  $b = Json-Read (Join-Path $Base $k); $l = Json-Read (Key-Path $User $k); $r = Json-Read (Join-Path $Save $k)
  if ($null -eq $b -and (Is-SptCfgKey $k)) { $b = $r }    # 1re fois : les changements faits ici passent devant
  if ($null -eq $b -or $null -eq $l -or $null -eq $r) { return $null }
  return (Json-Merge3 $b $l $r)
}
function Write-JsonMerge([string]$k, $m) {
  Add-ChangeDesc $k (Json-Read (Join-Path $Save $k)) $m.Result
  Backup-Local @($k)
  $txt = Json-Text $m.Result
  foreach ($root in @($User, $Save)) {
    $p = Key-Path $root $k
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($p)) | Out-Null
    Write-Utf8 $p $txt
  }
}
# ce qui change dans un réglage (SVM ou config serveur), pour l'historique
function Add-ChangeDesc([string]$k, $old, $new) {
  if (Is-SvmKey $k) { foreach ($x in (Describe-SvmChange $k $old $new '' (Svm-PresetName $User))) { [void]$script:SyncDesc.Add($x) }; return }
  if (Is-SptCfgKey $k) {
    $name = ($k -split '\\')[-1] -replace '\.json$', ''
    if ($null -eq $old) { [void]$script:SyncDesc.Add("serveur $name partage"); return }
    $all = Json-Diff $old $new
    $d = @($all | Where-Object { $_.OldHas -and $_.NewHas })
    foreach ($x in ($d | Select-Object -First 3)) { [void]$script:SyncDesc.Add("$name.$($x.Path) $(Json-Show $x.Old) -> $(Json-Show $x.New)") }
    if ($d.Count -gt 3) { [void]$script:SyncDesc.Add("$name +$($d.Count - 3)") }
    if (-not $d.Count) { [void]$script:SyncDesc.Add("serveur $name") }
  }
}
$script:SyncDesc = New-Object System.Collections.ArrayList
$script:SettingsPushed = ''

function Invoke-Sync([string]$Policy = 'Auto', [string]$Lock = '', [string]$Msg = 'synchro') {
  $serverUp = [bool](Get-Process SPT.Server -ErrorAction SilentlyContinue)
  for ($try = 0; $try -lt 4; $try++) {
    if (-not (Repo-Refresh)) { return (Set-SyncResult 'offline') }
    $cur = Get-Lock
    if ($Lock -eq 'take' -and $cur -and $cur.host -ne $Me -and $cur.host -ne $script:ForceFrom) { return (Set-SyncResult 'locked') }
    $plan = Get-SyncPlan
    $pull = @($plan.Pull); $push = @($plan.Push); $conf = @($plan.Conflicts); $left = @()
    $script:SyncDesc.Clear(); $script:SettingsPushed = ''
    # un réglage changé ici ET sur GitHub : on garde les deux changements s'ils ne touchent pas
    # les mêmes valeurs ; même valeur changée des deux côtés -> l'hôte (LocalWins) ou la question (Ask)
    $prefer = switch ($Policy) { 'LocalWins' { 'local' } 'RemoteWins' { 'remote' } default { $null } }
    $keepConf = @()
    foreach ($k in $conf) {
      $m = Get-JsonMerge $k
      if (-not $m -or ($m.Conflicts.Count -gt 0 -and -not $prefer)) { $keepConf += $k; continue }
      Json-ApplyPrefer $m $prefer
      Write-JsonMerge $k $m
    }
    $conf = $keepConf
    switch ($Policy) {
      'LocalWins'  {
        # l'hôte fait foi pour ce qu'il a modifié ; ce que les autres ont changé (et pas lui) est récupéré,
        # sauf les profils pendant que son serveur tourne (le serveur les écraserait) : laissés pour plus tard
        $push = @($push + $conf)
        if ($serverUp) { $left = @($pull | Where-Object { $_ -like 'profiles\*' }); $pull = @($pull | Where-Object { $_ -notlike 'profiles\*' }) }
      }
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
    # jamais écrire dans les profils pendant qu'un serveur SPT tourne (il les écraserait)
    if ($serverUp -and $Policy -ne 'LocalWins') {
      $left = @($left + @($pull | Where-Object { $_ -like 'profiles\*' })); $pull = @($pull | Where-Object { $_ -notlike 'profiles\*' })
    }

    Backup-Local $pull
    foreach ($k in $pull) { Copy-Key $Save $User $k }
    if ($serverUp -and @($pull | Where-Object { (Is-SvmKey $_) -or (Is-SptCfgKey $_) }).Count) { $script:PendingRestart = $true }
    foreach ($k in $push) {
      # réglages SVM changés sur ce PC (SPT Coop, Greed, à la main...) : on dit quoi dans l'historique
      if ((Is-SvmKey $k) -or (Is-SptCfgKey $k)) { Add-ChangeDesc $k (Json-Read (Join-Path $Save $k)) (Json-Read (Key-Path $User $k)) }
      Copy-Key $User $Save $k
    }
    switch ($Lock) {
      'take'    { Write-Lock; Update-HostsFile }
      'keep'    { if (-not $cur -or $cur.host -eq $Me) { Write-Lock } }
      'release' { if ($cur -and $cur.host -eq $Me) { Remove-Item $LockFile -Force } }
    }
    $script:SettingsPushed = Join-Changes $script:SyncDesc
    $m = $Msg
    if ($script:SettingsPushed) { $m = $(if ($Msg -eq 'reglages') { "reglages : $($script:SettingsPushed)" } else { "$Msg - reglages : $($script:SettingsPushed)" }) }
    elseif ($Msg -eq 'reglages') { $m = 'synchro' }
    $r = Commit-Push "[$Me] $m"
    if ($r -eq 'ok' -or $r -eq 'nochange') {
      Update-Base $left
      if ($left.Count -gt 0) { return (Set-SyncResult 'conflict' $left) }
      return (Set-SyncResult 'ok')
    }
    if ($r -eq 'offline') { return (Set-SyncResult 'offline') }
    # 'rejected' : quelqu'un a envoyé entre-temps -> on recommence
  }
  return (Set-SyncResult 'offline')
}

# ---------------------------------------------------------------------
#  Conflit : choisir la version à garder
# ---------------------------------------------------------------------
function Resolve-Conflicts($keys) {
  $res = [pscustomobject]@{ Pull = @(); Push = @() }
  $i = 0; $n = @($keys).Count
  foreach ($k in $keys) {
    $i++
    $isProfile = $k -like 'profiles\*'
    $jm = if (-not $isProfile) { Get-JsonMerge $k } else { $null }
    if ($jm -and $jm.Conflicts.Count) {
      # réglage : tout ce qui ne se chevauche pas est déjà fusionné, on ne demande que pour ces valeurs-là
      $gl = @(GitOut log -1 '--format=%an' -- (Literal $k)); $rWho = if ($gl.Count -and $gl[0]) { [string]$gl[0] } else { 'GitHub' }
      Page ((T 'Réglage changé des deux côtés  ({0}/{1})' 'Setting changed on both sides  ({0}/{1})') -f $i, $n) 'conflict'
      Ln ((T '~White~{0}~Gray~ : ces valeurs ont été changées ici ET par ~White~{1}~Gray~.' '~White~{0}~Gray~: these values were changed here AND by ~White~{1}~Gray~.') -f ($k -replace '^mods\\', ''), $rWho)
      Ln ('~DarkGray~' + (T 'Les autres changements des deux côtés sont gardés automatiquement.' 'All other changes from both sides are kept automatically.'))
      Ln
      Box-Top (T 'Valeurs en conflit' 'Conflicting values')
      Box-Ln ("~DarkGray~$(Pad (T 'réglage' 'setting') 40) $(Pad '1 GitHub' 13) 2 $(T 'ce PC' 'this PC')")
      foreach ($c in @($jm.Conflicts | Select-Object -First 10)) {
        $lbl = $c.Path; foreach ($gsx in $script:GroupSettings) { if ($gsx.Path -eq $c.Path) { $lbl = T $gsx.Fr $gsx.En } }
        Box-Ln ("~Gray~$(Pad $lbl 40) ~Cyan~$(Pad $(if ($c.RemoteHas) { Json-Show $c.Remote } else { '-' }) 13) ~Yellow~$(if ($c.LocalHas) { Json-Show $c.Local } else { '-' })")
      }
      if ($jm.Conflicts.Count -gt 10) { Box-Ln ("~DarkGray~+ $($jm.Conflicts.Count - 10)") }
      Box-Bot
      Ln ("$(KeyCap '1') $(T 'garder GitHub' 'keep GitHub')    $(KeyCap '2') $(T 'garder ce PC' 'keep this PC')    $(KeyCap (T 'Échap' 'Esc')) $(T 'annuler' 'cancel')")
      Screen-End
      $a = $null
      while (-not $a) { switch (Read-Key) { '1' { $a = 'remote' } '2' { $a = 'local' } 'ESC' { $a = 'A' } } }
      Screen-Reset
      if ($a -eq 'A') { return $null }
      Json-ApplyPrefer $jm $a
      Write-JsonMerge $k $jm
      continue
    }
    $lp = Key-Path $User $k; $rp = Join-Path $Save $k
    $li = if ($isProfile) { Get-ProfileInfo $lp } else { $null }
    $ri = if ($isProfile) { Get-ProfileInfo $rp } else { $null }
    $gl = @(GitOut log -1 '--format=%an|%cd' '--date=format:%d/%m %H:%M' -- (Literal $k))
    $rWho = ''; $rWhen = ''
    if ($gl.Count -gt 0 -and $gl[0]) { $rWho, $rWhen = ([string]$gl[0]) -split '\|', 2; $rWho = $rWho -replace '^\[|\].*$', '' }
    $lWhen = if (Test-Path -LiteralPath $lp) { (Get-Item -LiteralPath $lp).LastWriteTime.ToString('dd/MM HH:mm') } else { '' }
    $def = '1'
    if ($isProfile -and $li -and $ri -and $li.Xp -gt $ri.Xp) { $def = '2' }

    Page ((T 'Conflit de sauvegarde  ({0}/{1})' 'Save conflict  ({0}/{1})') -f $i, $n) 'conflict'
    $what = if ($isProfile) { if ($ri -and $ri.Nick) { $ri.Nick } elseif ($li) { $li.Nick } else { $k } } else { $k }
    Ln ((T '~White~{0}~Gray~ a été modifié à DEUX endroits en même temps.' '~White~{0}~Gray~ was changed in TWO places at the same time.') -f $what)
    Ln
    foreach ($side in @(@{ N = '1'; T = (T 'Version GitHub' 'GitHub version'); I = $ri; P = $rp; When = $rWhen; Who = $rWho },
                        @{ N = '2'; T = (T 'Version de ce PC' 'This PC version'); I = $li; P = $lp; When = $lWhen; Who = $Me })) {
      $rec = ($side.N -eq $def -and $isProfile -and $li -and $ri -and $li.Xp -ne $ri.Xp)
      Box-Top "$($side.N)  $($side.T)" $(if ($rec) { 'Green' } else { 'DarkCyan' }) $(if ($rec) { Badge (T 'LA PLUS AVANCÉE' 'MOST PROGRESS') 'Black' 'Green' } else { '' })
      if (-not (Test-Path -LiteralPath $side.P)) { Box-Ln ('~DarkYellow~' + (T 'fichier supprimé' 'file deleted')) }
      else {
        if ($side.I) { Box-Ln ("~DarkGray~$(T 'niveau' 'level') ~White~$(Pad ([string]$side.I.Level) 4)" + (Bar $side.I.Level 79 20) + "  ~Cyan~$(Fmt-Num $side.I.Xp) xp") }
        Box-Ln ("~DarkGray~$(T 'modifié le' 'changed on') ~Gray~$($side.When)" + $(if ($side.Who) { "  ~DarkGray~($(T 'par' 'by') $($side.Who))" } else { '' }))
      }
      Box-Bot $(if ($rec) { 'Green' } else { 'DarkCyan' })
    }
    Ln ('~DarkGray~' + (T "L'autre version reste dans les backups et l'historique : rien n'est perdu." 'The other version stays in backups and history: nothing is lost.'))
    Ln
    Ln ("$(KeyCap '1') $(T 'garder GitHub' 'keep GitHub')    $(KeyCap '2') $(T 'garder ce PC' 'keep this PC')    $(KeyCap (T 'Entrée' 'Enter')) = $def    $(KeyCap (T 'Échap' 'Esc')) $(T 'annuler' 'cancel')")
    Screen-End
    $a = $null
    while (-not $a) {
      switch (Read-Key) { '1' { $a = '1' } '2' { $a = '2' } 'ENTER' { $a = $def } 'ESC' { $a = 'A' } }
    }
    Screen-Reset
    if ($a -eq 'A') { return $null }
    if ($a -eq '1') { $res.Pull += $k } else { $res.Push += $k }
  }
  return $res
}

# ---------------------------------------------------------------------
#  Tableau de bord
# ---------------------------------------------------------------------
function MenuItem([string]$k, [string]$label, [switch]$Off, [int]$w = 30) {
  if ($Off) { return "$(KeyCap $k -Off) ~DarkGray~$(Pad $label $w)" }
  return "$(KeyCap $k) ~White~$(Pad $label $w)"
}
function Show-Dashboard {
  $script:OtherHost = $null
  $l = Get-Lock
  $ip = Get-MyIp
  $gs = Get-GroupSettings
  $mods = @(); try { $mods = Get-Mods (Read-Coop) } catch {}
  $pending = @((Get-ModWork).Ops).Count

  Screen-Begin 'dash'
  Logo ((T 'sauvegarde partagée  SPT {0}' 'shared save  SPT {0}') -f $SptVersion) "~DarkGray~$(T 'joueur' 'player') ~White~$Me"
  if ($Updated -and ((Get-Date) - $script:StartedAt).TotalMinutes -lt 10) {
    $what = @(GitOut log -1 '--format=%s' -- scripts)
    Ln ("~Green~$($script:Ok) " + (T 'SPT Coop mis à jour' 'SPT Coop updated') + $(if ($what.Count -and $what[0]) { " ~DarkGray~: $(([string]$what[0]) -replace '^\[[^\]]*\]\s*', '')" } else { '' }))
  }
  Ln

  # --- sauvegarde ---
  $badge = switch ($script:SyncState) {
    'ok'        { Badge (T 'À JOUR' 'UP TO DATE') 'White' 'DarkGreen' }
    'conflict'  { Badge (T 'CONFLIT' 'CONFLICT') 'White' 'DarkRed' }
    'cancelled' { Badge (T 'CONFLIT' 'CONFLICT') 'White' 'DarkRed' }
    'offline'   { Badge (T 'HORS LIGNE' 'OFFLINE') 'Black' 'DarkYellow' }
    'server'    { Badge (T 'SERVEUR OUVERT' 'SERVER OPEN') 'Black' 'DarkYellow' }
    default     { Badge '...' 'Black' 'DarkGray' }
  }
  Box-Top (T 'SAUVEGARDE' 'SAVE') 'DarkCyan' $badge
  switch ($script:SyncState) {
    'ok'        { Box-Ln ("~Green~$($script:Ok) ~Gray~$(T 'ce PC = GitHub' 'this PC = GitHub')   ~DarkGray~$(T 'vérifié' 'checked') $(Ago $script:SyncTime)") }
    'offline'   { Box-Ln ("~Yellow~! ~Gray~$(T 'GitHub injoignable (Internet ?)' 'GitHub unreachable (Internet?)')   ~DarkGray~$(T 'nouvel essai auto' 'auto retry')") }
    'server'    { Box-Ln ("~Yellow~! ~Gray~$(T 'un serveur SPT tourne sur ce PC' 'an SPT server is running on this PC')   ~DarkGray~$(T 'synchro à sa fermeture' 'sync when it closes')") }
    'never'     { Box-Ln ('~DarkGray~...') }
    default     { Box-Ln ("~Red~! ~White~" + ((T '{0} fichier(s) modifié(s) des deux côtés' '{0} file(s) changed on both sides') -f [Math]::Max(1, $script:SyncLeft.Count)) + "   ~Yellow~$(T 'touche 3 pour choisir' 'press 3 to choose')") }
  }
  $last = @(GitOut log -1 '--format=%an|%cd' '--date=format:%d/%m %H:%M' -- save)
  if ($last.Count -and $last[0]) { $p = ([string]$last[0]) -split '\|', 2; Box-Ln ("~DarkGray~$(T 'dernier envoi' 'last upload') ~Gray~$($p[0])  ~DarkGray~$($p[1])") }
  Box-Bot
  # --- partie ---
  if (-not $l) { $hb = Badge (T 'LIBRE' 'FREE') 'Black' 'DarkGray' }
  elseif ($l.host -eq $Me) { $hb = Badge (T 'TOI' 'YOU') 'White' 'DarkGreen' }
  elseif (Lock-IsFresh $l) { $hb = Badge (T 'EN COURS' 'LIVE') 'White' 'DarkGreen' } else { $hb = Badge (T 'SILENCE' 'SILENT') 'Black' 'DarkYellow' }
  Box-Top (T 'PARTIE' 'GAME') 'DarkCyan' $hb
  if (-not $l) { Box-Ln ("~Gray~$(T "Personne n'héberge : lance la partie avec" 'Nobody is hosting: start the game with') ~White~1") }
  elseif ($l.host -eq $Me) { Box-Ln ("~Green~$(T 'Tu héberges' 'You are hosting')") }
  else {
    $seen = Lock-Seen $l
    if (Lock-IsFresh $l) {
      $script:OtherHost = $l.host
      $up = Test-Tcp ((Get-Hosts).($l.host)) $Port
      Box-Ln ("~White~$($l.host) ~Gray~$(T 'héberge' 'is hosting')   " + $(if ($up) { "~Green~$($script:Dot) $(T 'serveur joignable' 'server reachable')" } else { "~Yellow~$($script:Dot) $(T 'serveur pas encore joignable' 'server not reachable yet')" }) + "   ~DarkGray~$(T 'signe de vie' 'heartbeat') $(Ago $seen)")
    } else {
      Box-Ln ("~Yellow~$($l.host) ~Gray~" + ((T 'ne donne plus signe de vie depuis {0}' 'silent since {0}') -f (Ago $seen)))
      Box-Ln ("~DarkGray~$(T '(PC éteint ou planté ?) tu peux reprendre la main avec' '(PC off or crashed?) you can take over with') ~White~1")
    }
  }
  Box-Bot
  # --- joueurs ---
  $profiles = @(Get-ChildItem -LiteralPath (Join-Path $Save 'profiles') -File -Filter *.json -ErrorAction SilentlyContinue)
  Box-Top (T 'JOUEURS' 'PLAYERS') 'DarkCyan' "~DarkGray~$($profiles.Count)"
  if (-not $profiles.Count) { Box-Ln ("~DarkGray~$(T "aucun profil pour l'instant" 'no profile yet')") }
  foreach ($pi in @($profiles | ForEach-Object { Get-ProfileInfo $_.FullName } | Sort-Object Xp -Descending)) {
    if (-not $pi.Nick) { continue }
    Box-Ln ("~White~$(Pad $pi.Nick 16) ~DarkGray~$(T 'niv.' 'lvl') ~White~$(Pad ([string]$pi.Level) 3) " + (Bar $pi.Level 79 22) + "  ~Cyan~$((Fmt-Num $pi.Xp).PadLeft(10)) xp")
  }
  Box-Bot
  # --- groupe ---
  Box-Top (T 'GROUPE' 'GROUP') 'DarkCyan' $(if ($gs.Ok -and $gs.Preset -ne 'SPT-Coop') { "~DarkGray~preset ~White~$($gs.Preset)" } else { '' })
  $v = $gs.Values
  $val = { param($id) $s = Find-GroupSetting $id; $c = if ([Math]::Abs($v[$id] - $s.Vanilla) -gt 1e-6) { 'Yellow' } else { 'White' }; "~$c~$(Fmt-Setting $s $v[$id] -Short)" }
  if ($gs.Ok) {
    Box-Ln ("~DarkGray~XP $(& $val 'xp')    ~DarkGray~$(T 'compétences' 'skills') $(& $val 'skill')    ~DarkGray~$(T 'marché dès le niveau' 'flea from level') $(& $val 'flea')")
    Box-Ln ("~DarkGray~$(T 'planque :' 'hideout:') $(T 'construction' 'build') $(& $val 'build')  ~DarkGray~$(T 'fabric.' 'craft') $(& $val 'craft')  ~DarkGray~scav $(& $val 'scavcase')  ~DarkGray~$(T 'carbu.' 'fuel') $(& $val 'fuel')")
    $lc = Get-LastSettingsChange
    if ($lc) {
      $fresh = ((Get-Date) - $lc.When).TotalMinutes -lt 30
      Box-Ln ($(if ($fresh) { "~Yellow~$([char]0x2605) " } else { '~DarkGray~' }) + ((T '{0} a changé {1} : ' '{0} changed {1}: ') -f "~White~$($lc.Who)~$(if ($fresh) { 'Yellow' } else { 'DarkGray' })~", (Ago $lc.When)) + "~Gray~$($lc.What)")
    }
  } else { Box-Ln ("~DarkGray~XP ~White~x1   ~DarkGray~$(T '(SVM absent : réglages vanilla)' '(SVM missing: vanilla settings)')") }
  $mTxt = "~DarkGray~mods ~White~$(@($mods | Where-Object { $_.enabled }).Count) " + $(if ($pending) { "~Yellow~(+$pending)" } else { "~Green~$($script:Ok)" })
  $nCfg = @(Get-ChildItem -LiteralPath (Join-Path $Save 'spt-configs') -File -Filter *.json -ErrorAction SilentlyContinue).Count
  if ($nCfg) { $mTxt += "    ~DarkGray~$(T 'config serveur' 'server config') ~White~$nCfg $(T 'fichier(s)' 'file(s)')" }
  $tTxt = if ($ip) { "~DarkGray~Tailscale ~Green~$($script:Dot) $ip" } else { "~DarkGray~Tailscale ~Red~$($script:Dot) $(T 'déconnecté' 'disconnected')" }
  Box-Ln "$mTxt    $tTxt"
  Box-Bot
  Ln
  # --- menu ---
  $joinLbl = if ($script:OtherHost) { (T 'Rejoindre {0}' 'Join {0}') -f $script:OtherHost } else { T 'Rejoindre' 'Join' }
  Ln ((MenuItem '1' (T 'Jouer / héberger' 'Play / host')) + '  ' + (MenuItem '2' $joinLbl -Off:(-not $script:OtherHost)))
  Ln ((MenuItem '3' (T 'Synchroniser' 'Sync now')) + '  ' + (MenuItem '4' (T 'Mods' 'Mods')))
  Ln ((MenuItem '5' (T 'Réglages (XP, planque...)' 'Settings (XP, hideout...)')) + '  ' + (MenuItem '6' (T 'Historique' 'History')))
  Ln ((MenuItem 'Q' (T 'Quitter' 'Quit')) + '  ' + "~DarkGray~$(T 'actualisation auto chaque minute' 'auto refresh every minute')")
  Screen-End
}

# dernier changement de réglages envoyé par quelqu'un (message de l'historique GitHub)
function Get-LastSettingsChange {
  $l = @(GitOut log -1 '--grep=reglages' '--format=%an|%ct|%s' -- ':(literal)save/mods/[SVM] Server Value Modifier' ':(literal)save/spt-configs')
  if (-not $l.Count -or -not $l[0]) { return $null }
  $p = ([string]$l[0]) -split '\|', 3
  if ($p.Count -lt 3) { return $null }
  $who = $p[0]; $s = $p[2]
  if ($s -match '^\[([^\]]+)\]\s*(.*)$') { $who = $Matches[1]; $s = $Matches[2] }
  $what = if ($s -match 'reglages\s*:\s*(.*)$') { $Matches[1] } else { $s }
  $when = [DateTimeOffset]::FromUnixTimeSeconds([int64]$p[1]).LocalDateTime
  return [pscustomobject]@{ Who = $who; When = $when; What = $what }
}

function Start-Launcher {
  if (-not (Get-Process SPT.Launcher -ErrorAction SilentlyContinue)) { Start-Process (Join-Path $Rt 'SPT.Launcher.exe') -WorkingDirectory $Rt }
}
function Apply-Mods {
  $r = Sync-Mods
  if ($r -eq 'busy') { return $true }   # jeu/serveur ouvert : on reessaiera plus tard
  return ($r -eq 'ok')
}

# ---------------------------------------------------------------------
#  Rejoindre
# ---------------------------------------------------------------------
function Run-Join {
  Page (T 'Rejoindre' 'Join') 'join'
  Ln ('~DarkGray~' + (T 'Vérification...' 'Checking...')); Screen-End
  Repo-Refresh | Out-Null
  $l = Get-Lock
  if (-not $l -or $l.host -eq $Me -or -not (Lock-IsFresh $l)) {
    Page (T 'Rejoindre' 'Join') 'join'
    Ln ('~Yellow~' + (T "Personne n'héberge en ce moment. Choisis 1 pour héberger (même pour jouer seul)." 'Nobody is hosting right now. Press 1 to host (even to play solo).'))
    Done-Key; return
  }
  Apply-Mods | Out-Null
  Update-LauncherServers
  Set-FikaForceIp (Get-MyIp)
  $ip = (Get-Hosts).($l.host)
  $up = Test-Tcp $ip $Port 3000
  Start-Launcher
  Page (T 'Rejoindre' 'Join') 'join'
  Box-Top ((T 'Partie de {0}' "{0}'s game") -f $l.host) $(if ($up) { 'Green' } else { 'DarkYellow' })
  if ($up) { Box-Ln ("~Green~$($script:Ok) ~Gray~" + ((T 'Le serveur de {0} répond.' "{0}'s server is answering.") -f $l.host)) }
  else { Box-Ln ('~Yellow~! ~Gray~' + ((T 'Le serveur de {0} ne répond pas encore (il démarre ?).' "{0}'s server is not answering yet (starting?).") -f $l.host)) }
  Box-Ln
  Box-Ln ("~Cyan~1 ~Gray~$(T 'Dans le launcher, choisis' 'In the launcher, pick') ~White~Serveur de $($l.host)")
  Box-Ln ("~Cyan~2 ~Gray~$(T 'Connecte-toi puis' 'Log in then') ~White~Start Game")
  Box-Ln ("~Cyan~3 ~Gray~$(T 'En jeu : rejoins son raid, ou crée le tien pour jouer seul.' 'In game: join their raid, or create your own to play solo.')")
  Box-Bot $(if ($up) { 'Green' } else { 'DarkYellow' })
  Ln ('~DarkGray~' + (T 'Ta progression est enregistrée chez lui et envoyée sur GitHub par sa fenêtre SPT Coop.' 'Your progress is saved on their PC and uploaded by their SPT Coop window.'))
  Done-Key (T 'une touche pour revenir au tableau de bord' 'press any key to go back')
}

# ---------------------------------------------------------------------
#  Héberger
# ---------------------------------------------------------------------
function Show-HostPanel($next, $gameUp, [string]$note) {
  Page (T 'Tu héberges' 'You are hosting') 'host'
  $ip = Get-MyIp
  Box-Top (T 'SERVEUR' 'SERVER') 'Green' (Badge (T 'EN MARCHE' 'RUNNING') 'White' 'DarkGreen')
  Box-Ln ("~Gray~$(T 'Les potes choisissent' 'Friends pick') ~White~Serveur de $Me ~Gray~$(T 'dans le launcher' 'in the launcher')")
  if ($ip) { Box-Ln ("~DarkGray~Tailscale  ~Gray~$ip`:$Port") }
  Box-Ln ("~DarkGray~$(T 'jeu' 'game')       " + $(if ($gameUp) { "~Green~$($script:Dot) $(T 'en cours' 'running')" } else { "~DarkGray~$($script:Off) $(T 'fermé' 'closed')" }))
  Box-Bot 'Green'
  $sb = switch ($script:SyncState) { 'ok' { Badge (T 'ENVOYÉE' 'UPLOADED') 'White' 'DarkGreen' } 'offline' { Badge (T 'HORS LIGNE' 'OFFLINE') 'Black' 'DarkYellow' } default { Badge '...' 'Black' 'DarkGray' } }
  Box-Top (T 'SAUVEGARDE' 'SAVE') 'DarkCyan' $sb
  if ($script:SyncState -eq 'offline') { Box-Ln ('~Yellow~' + (T 'envoi impossible (Internet ?) : nouvel essai automatique' 'upload failed (Internet?): auto retry')) }
  else { Box-Ln ("~Gray~$(T 'envoyée sur GitHub à' 'uploaded to GitHub at') ~White~$('{0:HH:mm}' -f $script:LastOk) ~DarkGray~($(Ago $script:LastOk))") }
  $total = $AutosaveMinutes * 60; $left = [Math]::Max(0, [int]($next - (Get-Date)).TotalSeconds)
  Box-Ln ("~DarkGray~$(T 'prochaine' 'next') " + (Bar ($total - $left) $total 30 'DarkCyan') + " ~Gray~$('{0:HH:mm}' -f $next)")
  Box-Bot
  $l = Get-Lock
  if ($l -and $l.host -ne $Me) { Ln; Ln ('~Red~! ' + ((T "{0} a pris la main sur l'hébergement ! Finis ta session (F)." '{0} took over hosting! End your session (F).') -f $l.host)) }
  Ln
  Ln ("$(KeyCap 'S') $(T 'sauvegarder maintenant' 'save now')   $(KeyCap 'R') $(T 'réglages de partie' 'game settings')   $(KeyCap 'F') ~White~$(T 'FINIR' 'FINISH')~Gray~ : $(T 'arrête et envoie' 'stop and upload')")
  if ($script:PendingRestart) { Ln ("~Yellow~$([char]0x2605) " + (T 'Réglages changés : ils seront actifs au prochain démarrage du serveur. ' 'Settings changed: active on next server start. ') + "~White~R~Yellow~ " + (T 'pour redémarrer.' 'to restart.')) }
  Ln ('~Yellow~' + (T 'Ne ferme pas cette fenêtre avec la croix : utilise F.' "Don't close this window with the X: use F."))
  if ($note) { Ln; Ln "~Yellow~$note" }
  Screen-End
}

function Start-SptServer { Start-Process (Join-Path $Rt 'SPT.Server.exe') -WorkingDirectory $Rt -PassThru -WindowStyle Minimized }
function Wait-ServerUp($srv) {
  $i = 0
  while (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) -and $i -lt 240 -and -not $srv.HasExited) {
    Page (T 'Démarrage du serveur' 'Starting the server') 'boot'
    Ln ("~Cyan~$(Spin) ~Gray~$(T 'le serveur SPT démarre' 'the SPT server is starting')  ~DarkGray~$i s")
    Screen-End
    Start-Sleep 1; $i++
  }
}
# Le serveur enregistre le profil quand le jeu se ferme (Quitter) : on lui laisse 3 s pour l'écrire
function Wait-ServerSaved($gameSeen) {
  if (-not $gameSeen) { return }
  $wait = $ServerSaveSec - [int]((Get-Date) - $gameSeen).TotalSeconds
  while ($wait -gt 0) {
    Page (T 'Enregistrement de la partie' 'Saving the game') 'ending'
    Ln ("~Cyan~$(Spin) ~Gray~$(T 'le serveur enregistre la partie' 'the server is saving the game')  " + (Bar ($ServerSaveSec - $wait) $ServerSaveSec 24) + "  ~White~$wait s")
    Screen-End
    Start-Sleep 1; $wait--
  }
}
function Stop-SptServer($srv) {
  Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue
  try { $srv.WaitForExit(10000) | Out-Null } catch {}
}
$script:PendingRestart = $false

function Host-Loop($srv) {
  if (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) { Wait-ServerUp $srv }
  if ($srv.HasExited) { Page (T 'Erreur' 'Error') 'err'; Ln ('~Red~' + (T "Le serveur s'est arrêté au démarrage (regarde sa fenêtre)." 'The server stopped while starting (check its window).')); Done-Key }
  else {
    Start-Launcher
    $next = (Get-Date).AddMinutes($AutosaveMinutes)
    $gameSeen = $null; $note = ''
    $script:PendingRestart = $false
    if (-not $script:LastOk) { $script:LastOk = Get-Date }
    while (-not $srv.HasExited) {
      $gameUp = [bool](Get-Process EscapeFromTarkov -ErrorAction SilentlyContinue)
      if ($gameUp) { $gameSeen = Get-Date }
      if ((Get-Date) -ge $next) {
        Invoke-Sync -Policy LocalWins -Lock keep -Msg 'sauvegarde auto' | Out-Null
        Restart-IfUpdated     # la nouvelle fenêtre reprend l'hébergement (Recover-IfNeeded)
        $next = (Get-Date).AddMinutes($AutosaveMinutes)
      }
      Show-HostPanel $next $gameUp $note
      $note = ''
      $k = Read-Key 10
      if ($k -eq 'S') {
        $note = T 'Envoi...' 'Uploading...'; Show-HostPanel $next $gameUp $note; $note = ''
        Invoke-Sync -Policy LocalWins -Lock keep -Msg 'sauvegarde manuelle' | Out-Null
        $next = (Get-Date).AddMinutes($AutosaveMinutes)
      }
      elseif ($k -eq 'R') {
        # l'hôte peut régler la partie pendant qu'il héberge (avant : impossible, serveur ouvert)
        if (Run-Settings -Hosting) { $script:PendingRestart = $true }
        if ($script:PendingRestart) {
          Page (T 'Appliquer les nouveaux réglages' 'Apply the new settings') 'restart'
          Ln ('~Gray~' + (T 'SVM lit les réglages au démarrage du serveur : pour les appliquer maintenant, il faut le redémarrer (environ 30 s).' 'SVM reads settings when the server starts: to apply them now, the server must restart (about 30 s).'))
          Ln ('~Yellow~' + (T 'Les potes connectés seront déconnectés : préviens-les, ils pourront revenir juste après.' 'Connected friends will be disconnected: tell them, they can come back right after.'))
          if (Get-Process EscapeFromTarkov -ErrorAction SilentlyContinue) {
            Ln; Ln ('~Yellow~' + (T "Ton jeu est ouvert : quitte-le d'abord (menu principal -> Quitter), puis R pour redémarrer." 'Your game is open: quit it first (main menu -> Exit), then R to restart.'))
            Done-Key
          } elseif (Ask-YesNo (T 'Redémarrer le serveur maintenant ?' 'Restart the server now?')) {
            Wait-ServerSaved $gameSeen
            Stop-SptServer $srv
            Invoke-Sync -Policy LocalWins -Lock keep -Msg 'sauvegarde (redemarrage)' | Out-Null
            $srv = Start-SptServer
            Wait-ServerUp $srv
            $gameSeen = $null; $script:PendingRestart = $false
            $next = (Get-Date).AddMinutes($AutosaveMinutes)
            if ($srv.HasExited) { Page (T 'Erreur' 'Error') 'err'; Ln ('~Red~' + (T "Le serveur s'est arrêté au démarrage (regarde sa fenêtre)." 'The server stopped while starting (check its window).')); Done-Key; break }
            $note = "$($script:Ok) " + (T 'Serveur redémarré : les nouveaux réglages sont actifs.' 'Server restarted: the new settings are active.')
          }
        }
        Screen-Reset
      }
      elseif ($k -eq 'F') {
        if (Get-Process EscapeFromTarkov -ErrorAction SilentlyContinue) { $note = T "Quitte d'abord le jeu (menu principal -> Quitter), puis appuie sur F." 'Quit the game first (main menu -> Exit), then press F.'; continue }
        Wait-ServerSaved $gameSeen
        Get-Process SPT.Launcher -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Stop-SptServer $srv
        break
      }
    }
  }
  Page (T 'Fin de session' 'Session ended') 'ending'
  Ln ('~Cyan~' + (T 'Envoi de la sauvegarde sur GitHub...' 'Uploading the save to GitHub...')); Screen-End
  $r = Invoke-Sync -Policy LocalWins -Lock release -Msg 'fin de session'
  Page (T 'Fin de session' 'Session ended') 'ending'
  if ($r -eq 'ok') {
    Box-Top '' 'Green' (Badge 'OK' 'White' 'DarkGreen')
    Box-Ln ("~Green~$($script:Ok) ~White~$(T 'SAUVEGARDE ENVOYÉE' 'SAVE UPLOADED')~Gray~ - $(T 'hébergement libéré' 'hosting released')")
    Box-Ln ("~Gray~$(T "N'importe qui peut maintenant héberger à son tour." 'Anyone can host now.')")
    Box-Bot 'Green'
  } else {
    Box-Top '' 'Red' (Badge (T 'PAS ENVOYÉE' 'NOT UPLOADED') 'White' 'DarkRed')
    Box-Ln ('~Yellow~' + (T "Envoi impossible pour l'instant (Internet ?)." 'Upload failed for now (Internet?).'))
    Box-Ln ('~Gray~' + (T 'La sauvegarde est gardée sur ce PC : relance SPT Coop dès que possible,' 'The save is kept on this PC: start SPT Coop again as soon as possible,'))
    Box-Ln ('~Gray~' + (T 'elle partira toute seule.' 'it will upload by itself.'))
    Box-Bot 'Red'
  }
  Done-Key (T 'une touche pour revenir au tableau de bord' 'press any key to go back')
}

function Run-Host {
  Page (T 'Héberger' 'Host') 'hoststart'
  if (Get-Process SPT.Server -ErrorAction SilentlyContinue) {
    Ln ('~Yellow~' + (T 'Un serveur SPT est déjà ouvert sur ce PC sans SPT Coop.' 'An SPT server is already open on this PC without SPT Coop.'))
    Ln ('~Gray~' + (T 'Ferme sa fenêtre (la synchro doit charger la dernière sauvegarde avant).' 'Close its window (the sync must load the latest save first).'))
    Done-Key (T 'ferme-le, puis une touche' 'close it, then press a key')
    if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { Page (T 'Héberger' 'Host') 'hoststart'; Ln ('~Red~' + (T 'Il tourne toujours : retour au menu.' 'Still running: back to menu.')); Done-Key; return }
  }
  Page (T 'Héberger' 'Host') 'hoststart'
  Ln ('~DarkGray~' + (T 'Vérification de qui héberge...' 'Checking who is hosting...')); Screen-End
  Repo-Refresh | Out-Null
  $script:ForceFrom = $null
  $l = Get-Lock
  if ($l -and $l.host -ne $Me) {
    Page (T 'Héberger' 'Host') 'hoststart'
    if (Lock-IsFresh $l) {
      Ln ('~Yellow~' + ((T '{0} héberge déjà en ce moment.' '{0} is already hosting.') -f $l.host))
      Ln ('~White~' + (T 'Rejoins-le plutôt (touche 2) : tu peux quand même faire tes raids seul sur son serveur.' 'Join them instead (key 2): you can still raid solo on their server.'))
      Ln ('~DarkYellow~' + (T 'Si tu es SÛR que son serveur est fermé, tape FORCER.' 'If you are SURE their server is closed, type FORCE.'))
      $a = Read-Line (T 'Ta réponse (Entrée = retour)' 'Your answer (Enter = back)')
      if ($a -ne 'FORCER' -and $a -ne 'FORCE') { return }
    } else {
      Ln ('~Yellow~' + ((T '{0} ne donne plus signe de vie depuis {1} (PC éteint ou planté ?).' '{0} has been silent since {1} (PC off or crashed?).') -f $l.host, (Ago (Lock-Seen $l))))
      Ln ('~DarkGray~' + (T "Ce qu'il n'a pas pu envoyer sera proposé en cas de conflit quand il reviendra." 'What they could not upload will show up as a conflict when they come back.'))
      if (-not (Ask-YesNo (T 'Prendre la main ?' 'Take over?'))) { return }
    }
    $script:ForceFrom = $l.host
  }
  if (-not (Apply-Mods)) { return }
  Page (T 'Héberger' 'Host') 'hoststart'
  Ln ('~Cyan~' + (T 'Récupération de la dernière sauvegarde...' 'Fetching the latest save...')); Screen-End
  $script:LockSince = $null
  $r = Invoke-Sync -Policy Ask -Lock take -Msg 'commence a heberger'
  if ($r -eq 'locked')    { Page (T 'Héberger' 'Host') 'hoststart'; Ln ('~Yellow~' + (T "Quelqu'un vient de commencer à héberger juste avant toi : rejoins-le (touche 2) !" 'Someone started hosting just before you: join them (key 2)!')); Done-Key; return }
  if ($r -eq 'cancelled') { return }
  if ($r -eq 'offline') {
    Page (T 'Héberger' 'Host') 'hoststart'
    Ln ('~Yellow~' + (T 'GitHub injoignable : tu peux jouer, la sauvegarde partira dès que possible.' 'GitHub unreachable: you can play, the save will upload as soon as possible.'))
    Ln ('~Yellow~' + (T "Attention : tant que ce n'est pas envoyé, les autres ne voient pas ta partie." "Careful: until it's uploaded, the others don't see your progress."))
    if (-not (Ask-YesNo (T 'Jouer quand même ?' 'Play anyway?'))) { return }
  }
  Update-LauncherServers
  Set-FikaForceIp (Get-MyIp)
  $srv = Start-SptServer
  Host-Loop $srv
}

# ---------------------------------------------------------------------
#  Historique
# ---------------------------------------------------------------------
function Run-History {
  Page (T 'Historique des sauvegardes' 'Save history') 'hist'
  Ln ('~DarkGray~' + (T 'Chargement...' 'Loading...')); Screen-End
  if (-not (Repo-Refresh)) { Page (T 'Historique' 'History') 'hist'; Ln ('~Yellow~' + (T 'GitHub injoignable.' 'GitHub unreachable.')); Done-Key; return }
  $log = @(GitOut log -40 '--format=%h|%cd|%s' '--date=format:%d/%m %H:%M' -- save | Where-Object { $_ })
  if (-not $log.Count) { Page (T 'Historique' 'History') 'hist'; Ln (T 'Aucun historique.' 'No history.'); Done-Key; return }
  $items = @($log | ForEach-Object { $p = ([string]$_) -split '\|', 3; [pscustomobject]@{ Hash = $p[0]; When = $p[1]; Msg = $p[2] } })
  $head = { Logo (T 'sauvegarde partagée' 'shared save') "~DarkGray~$(T 'joueur' 'player') ~White~$Me"; Ln; Ln "~Cyan~$([char]0x25A0) ~White~$(T 'Historique : choisis une version à restaurer' 'History: pick a version to restore')"; Ln }
  $r = Show-List -Name 'histlist' -Head $head -Title (T 'Versions envoyées' 'Uploaded versions') -Items $items -Visible 14 `
        -Render { param($it, $i, $sel) $who = ''; $what = $it.Msg; if ($it.Msg -match '^\[([^\]]+)\]\s*(.*)$') { $who = $Matches[1]; $what = $Matches[2] }; "~Gray~$($it.When)  ~White~$(Pad $who 12) ~DarkGray~$what" } `
        -Footer @("$(KeyCap (T 'Entrée' 'Enter')) $(T 'restaurer' 'restore')   $(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')")
  if ($r.Key -ne 'ENTER') { return }
  $pick = $items[$r.Index]
  $l = Get-Lock
  if ($l -and $l.host -ne $Me -and (Lock-IsFresh $l)) { Page (T 'Historique' 'History') 'hist'; Ln ('~Red~' + ((T '{0} héberge en ce moment : restaure quand il aura fini.' '{0} is hosting: restore when they are done.') -f $l.host)); Done-Key; return }
  if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { Page (T 'Historique' 'History') 'hist'; Ln ('~Red~' + (T "Ferme d'abord le serveur SPT." 'Close the SPT server first.')); Done-Key; return }

  Remove-Item -LiteralPath $Save -Recurse -Force -ErrorAction SilentlyContinue
  Git checkout $pick.Hash -- save | Out-Null
  Page ((T 'Restaurer la version du {0} ?' 'Restore the version from {0}?') -f $pick.When) 'hist'
  Box-Top (T 'Cette version contient' 'This version contains')
  foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $Save 'profiles') -File -Filter *.json -ErrorAction SilentlyContinue)) {
    $pi = Get-ProfileInfo $f.FullName
    if ($pi.Nick) { Box-Ln ("~White~$(Pad $pi.Nick 16) ~DarkGray~$(T 'niv.' 'lvl') ~White~$(Pad ([string]$pi.Level) 3) " + (Bar $pi.Level 79 22) + "  ~Cyan~$((Fmt-Num $pi.Xp).PadLeft(10)) xp") }
  }
  Box-Bot
  Ln ('~DarkGray~' + (T "La version actuelle reste dans l'historique (on peut y revenir)." 'The current version stays in history (you can come back to it).'))
  if (-not (Ask-YesNo (T 'Restaurer pour tout le monde ?' 'Restore for everyone?'))) { Repo-Refresh | Out-Null; return }
  $all = @{}
  foreach ($root in @($User, $Save)) { foreach ($k in (Get-Keys $root)) { $all[$k] = $true } }
  Backup-Local @($all.Keys)
  foreach ($k in @($all.Keys)) { Copy-Key $Save $User $k }
  $res = Commit-Push "[$Me] restauration de la sauvegarde du $($pick.When)"
  Page (T 'Historique' 'History') 'hist'
  if ($res -eq 'ok' -or $res -eq 'nochange') { Update-Base @(); Set-SyncResult 'ok' | Out-Null; Ln ("~Green~$($script:Ok) " + (T 'Sauvegarde restaurée et envoyée.' 'Save restored and uploaded.')) }
  else { Ln ('~Yellow~' + (T 'Restaurée sur ce PC ; elle sera envoyée à la prochaine synchro.' 'Restored on this PC; it will upload on next sync.')) }
  Done-Key
}

# ---------------------------------------------------------------------
#  Mods : liste du groupe
# ---------------------------------------------------------------------
$script:ModUpdates = @{}

function Mods-Head { Logo (T 'sauvegarde partagée' 'shared save') "~DarkGray~$(T 'joueur' 'player') ~White~$Me"; Ln }
function Show-EditResult([string]$r) {
  if ($r -eq 'ok') { return $true }
  Page (T 'Mods' 'Mods') 'modmsg'
  if ($r -eq 'blocked') { Ln ('~Yellow~' + $script:EditWhy) }
  else { Ln ('~Yellow~' + (T 'GitHub injoignable : réessaie plus tard.' 'GitHub unreachable: try again later.')) }
  Done-Key
  return $false
}
function Wrap([string]$text, [int]$w) {
  $out = @(); $line = ''
  foreach ($word in ($text -split '\s+')) {
    if (-not $word) { continue }
    if (($line.Length + $word.Length + 1) -gt $w) { $out += $line; $line = $word } else { $line = ($line + ' ' + $word).Trim() }
  }
  if ($line) { $out += $line }
  return $out
}
function Strip-Html([string]$h) { [Net.WebUtility]::HtmlDecode(($h -replace '<[^>]+>', ' ')) -replace '\s+', ' ' }

function Run-Mods {
  $sel = 0
  Page (T 'Mods' 'Mods') 'mods'; Ln ('~DarkGray~' + (T 'Chargement...' 'Loading...')); Screen-End
  Repo-Refresh | Out-Null
  while ($true) {
    $mods = Get-Mods (Read-Coop); $state = Read-ModState
    $order = @($mods | Sort-Object @{ e = { if ($_.core) { 0 } elseif (-not $_.auto) { 1 } else { 2 } } }, name)
    $names = @{}; foreach ($m in $mods) { $names[$m.id] = $m.name }
    $render = {
      param($m, $i, $isSel)
      $dot = if ($m.enabled) { "~Green~$($script:Dot)" } else { "~DarkGray~$($script:Off)" }
      $nc = if ($m.enabled) { 'White' } else { 'DarkGray' }
      $tag = ''
      if ($m.core) { $tag = "~DarkCyan~$(T 'base coop' 'coop core')" }
      elseif ($m.auto) { $by = @(Get-Dependents $mods $m.id | Where-Object { -not $_.auto } | ForEach-Object { $_.name }); $tag = "~DarkGray~$(T 'dépendance' 'dependency')" + $(if ($by.Count) { " ($($by[0])$(if ($by.Count -gt 1) { ' +' + ($by.Count - 1) }))" } else { '' }) }
      elseif (-not $m.enabled) { $tag = "~DarkGray~$(T 'désactivé' 'disabled')" }
      if ($script:ModUpdates[$m.id]) { $tag = "~Yellow~$([char]0x2191) $($script:ModUpdates[$m.id].version)  " + $tag }
      if ($m.enabled -and -not $state.ContainsKey($m.id)) { $tag = "~Yellow~$(T 'à installer' 'to install')  " + $tag }
      "$dot ~$nc~$(Pad ([string]$m.name) 30) ~DarkGray~$(Pad ([string]$m.version) 8) $tag"
    }
    $foot = @(
      "$(KeyCap 'A') ~White~$(T 'ajouter (Forge)' 'add (Forge)')~Gray~  $(KeyCap 'D') $(T 'activer/désactiver' 'enable/disable')  $(KeyCap 'X') $(T 'supprimer' 'delete')",
      "$(KeyCap 'U') $(T 'mises à jour' 'updates')  $(KeyCap (T 'Entrée' 'Enter')) $(T 'détails' 'details')  $(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')",
      ('~DarkGray~' + (T 'Valable pour tout le groupe : chaque PC s''installe tout seul.' 'Applies to the whole group: every PC installs by itself.'))
    )
    $r = Show-List -Name 'modlist' -Head { Mods-Head; Ln "~Cyan~$([char]0x25A0) ~White~$(T 'Mods du groupe' 'Group mods')"; Ln } -Title ((T '{0} mods' '{0} mods') -f $order.Count) `
          -Items $order -Render $render -Footer $foot -Keys @('A', 'D', 'X', 'U') -Start $sel -Visible 14
    $sel = $r.Index
    if ($r.Key -eq 'ESC') { return }
    $m = if ($order.Count) { $order[[Math]::Min($sel, $order.Count - 1)] } else { $null }
    switch ($r.Key) {
      'A'     { Run-Market; $sel = 0 }
      'U'     { Check-ModUpdates $mods }
      'D'     { if ($m) { Toggle-Mod $mods $m } }
      'X'     { if ($m) { Remove-ModEntry $mods $m } }
      'ENTER' { if ($m) { Show-ModDetails $mods $m $state } }
    }
  }
}
function Explain-Locked($m) {
  Page $m.name 'modmsg'
  if ($m.core) { Ln ('~Yellow~' + (T 'Mod de base du coop (Fika) : indispensable, on ne peut pas le retirer.' 'Coop core mod (Fika): required, it cannot be removed.')) }
  else { Ln ('~Yellow~' + (T 'Installé automatiquement comme dépendance : il partira tout seul quand plus aucun mod n''en aura besoin.' 'Installed automatically as a dependency: it will go away by itself when no mod needs it anymore.')) }
  Done-Key
}
function Toggle-Mod($mods, $m) {
  if ($m.core -or $m.auto) { Explain-Locked $m; return }
  $id = $m.id
  if ($m.enabled) {
    $dep = @(Get-Dependents $mods $id | Where-Object { -not $_.auto })
    if ($dep.Count) {
      Page ((T 'Désactiver {0}' 'Disable {0}') -f $m.name) 'modmsg'
      Ln ((T '~Gray~Ces mods en ont besoin et seront désactivés aussi : ~White~{0}' '~Gray~These mods need it and will be disabled too: ~White~{0}') -f (($dep | ForEach-Object { $_.name }) -join ', '))
      if (-not (Ask-YesNo (T 'Continuer ?' 'Continue?'))) { return }
    }
    $ids = @($id) + @($dep | ForEach-Object { $_.id })
    $r = Edit-ModList { param($l) foreach ($x in $l) { if ($ids -contains $x.id) { $x.enabled = $false } }; , $l } "desactive $($m.name)"
  } else {
    $r = Edit-ModList {
      param($l)
      $byId = @{}; foreach ($x in $l) { $byId[$x.id] = $x }
      $st = New-Object System.Collections.Stack; $st.Push($id); $seen = @{}
      while ($st.Count) { $d = $st.Pop(); if ($seen[$d] -or -not $byId[$d]) { continue }; $seen[$d] = $true; $byId[$d].enabled = $true; foreach ($y in @($byId[$d].deps)) { $st.Push($y) } }
      , $l
    } "active $($m.name)"
  }
  if (Show-EditResult $r) { Apply-Mods | Out-Null }
}
function Remove-ModEntry($mods, $m) {
  if ($m.core -or $m.auto) { Explain-Locked $m; return }
  $id = $m.id
  $dep = @(Get-Dependents $mods $id | Where-Object { -not $_.auto })
  Page ((T 'Supprimer {0}' 'Delete {0}') -f $m.name) 'modmsg'
  Ln ((T '~Gray~{0} sera retiré de la liste du groupe et désinstallé chez tout le monde.' '~Gray~{0} will be removed from the group list and uninstalled on every PC.') -f $m.name)
  if ($dep.Count) { Ln ((T '~Yellow~Ces mods en ont besoin et seront supprimés aussi : ~White~{0}' '~Yellow~These mods need it and will be deleted too: ~White~{0}') -f (($dep | ForEach-Object { $_.name }) -join ', ')) }
  Ln ('~DarkGray~' + (T 'Ses dépendances qui ne servent plus à rien partent aussi.' 'Its dependencies that are no longer needed go too.'))
  if (-not (Ask-YesNo (T 'Supprimer ?' 'Delete?'))) { return }
  $ids = @($id) + @($dep | ForEach-Object { $_.id })
  $r = Edit-ModList { param($l) $n = New-Object System.Collections.ArrayList; foreach ($x in $l) { if ($ids -notcontains $x.id) { [void]$n.Add($x) } }; , $n } "supprime $($m.name)"
  if (Show-EditResult $r) { Apply-Mods | Out-Null }
}
function Show-ModDetails($mods, $m, $state) {
  Page $m.name 'moddet'
  Box-Top (T 'Détails' 'Details')
  Box-Ln ("~DarkGray~version   ~White~$($m.version)" + $(if ($script:ModUpdates[$m.id]) { "   ~Yellow~$([char]0x2191) $($script:ModUpdates[$m.id].version) $(T 'disponible' 'available')" } else { '' }))
  Box-Ln ("~DarkGray~$(T 'état' 'state')      " + $(if ($m.enabled) { "~Green~$(T 'actif' 'enabled')" } else { "~DarkGray~$(T 'désactivé' 'disabled')" }) + "   ~DarkGray~$(T 'sur ce PC' 'on this PC') " + $(if ($state.ContainsKey($m.id)) { "~Green~$($script:Ok) $(T 'installé' 'installed')" } else { "~Yellow~$(T 'pas installé' 'not installed')" }))
  $deps = @($m.deps | ForEach-Object { $d = Find-Mod $mods $_; if ($d) { $d.name } else { $_ } })
  if ($deps.Count) { Box-Ln ("~DarkGray~$(T 'a besoin de' 'needs')  ~Gray~" + ($deps -join ', ')) }
  $by = @(Get-Dependents $mods $m.id | ForEach-Object { $_.name })
  if ($by.Count) { Box-Ln ("~DarkGray~$(T 'requis par' 'needed by')  ~Gray~" + ($by -join ', ')) }
  if ($m.page) { Box-Ln ("~DarkGray~page      ~Gray~$($m.page)") }
  Box-Bot
  Ln ("$(KeyCap 'O') $(T 'ouvrir la page' 'open page')   $(KeyCap 'D') $(T 'activer/désactiver' 'enable/disable')   $(KeyCap 'X') $(T 'supprimer' 'delete')   $(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')")
  Screen-End
  switch (Read-Key) {
    'O' { if ($m.page) { Start-Process $m.page } }
    'D' { Toggle-Mod $mods $m }
    'X' { Remove-ModEntry $mods $m }
  }
  Screen-Reset
}
function Check-ModUpdates($mods) {
  $list = @($mods | Where-Object { -not $_.core -and $_.forgeId -and $_.kind -ne 'addon' })
  $addonUpd = @{}
  $found = @()
  $i = 0
  foreach ($m in $list) {
    $i++
    Page (T 'Mises à jour' 'Updates') 'upd'
    Ln ("~Cyan~$(Spin) ~Gray~$(T 'vérification' 'checking') " + (Bar $i $list.Count 24) + "  ~White~$($m.name)")
    Screen-End
    $v = Forge-LatestVersion $m.kind ([int]$m.forgeId)
    if (-not $v) { continue }
    $newer = $false
    try { $newer = ([version]($v.version -replace '[^\d\.].*$', '')) -gt ([version]($m.version -replace '[^\d\.].*$', '')) } catch { $newer = ($v.version -ne $m.version) }
    if ($newer) {
      $script:ModUpdates[$m.id] = $v; $found += $m
      $fa = Forge-FikaAddon ([int]$m.forgeId) ([string]$v.version)
      if ($fa) { $addonUpd["addon:$($fa.Addon.id)"] = $fa }
    }
  }
  Page (T 'Mises à jour' 'Updates') 'upd'
  if (-not $found.Count) { Ln ("~Green~$($script:Ok) " + (T 'Tous les mods sont à jour.' 'All mods are up to date.')); Done-Key; return }
  Box-Top ((T '{0} mise(s) à jour' '{0} update(s)') -f $found.Count)
  foreach ($m in $found) { Box-Ln ("~White~$(Pad $m.name 32) ~DarkGray~$(Pad $m.version 9) ~Gray~$([char]0x2192) ~Yellow~$($script:ModUpdates[$m.id].version)") }
  Box-Bot
  if (-not (Ask-YesNo (T 'Mettre à jour pour tout le groupe ?' 'Update for the whole group?'))) { return }
  # nouvelles dépendances eventuelles
  $extra = [ordered]@{}
  foreach ($m in $found) { foreach ($d in @($script:ModUpdates[$m.id].dependencies | ForEach-Object { $_ } | Where-Object { $_ })) { if (-not (Find-Mod $mods "mod:$($d.id)")) { try { Resolve-ForgeMod ([int]$d.id) 'mod' $mods $extra $true | Out-Null } catch {} } } }
  $upd = $script:ModUpdates
  $r = Edit-ModList {
    param($l)
    foreach ($x in $l) {
      $v = $upd[$x.id]
      if ($v -and ($found | Where-Object { $_.id -eq $x.id })) {
        $x.version = [string]$v.version; $x.url = [string]$v.link
        $nd = @($v.dependencies | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { "mod:$($_.id)" })
        $x.deps = @(@($nd) + @($x.deps | Where-Object { $_ -like 'addon:*' }) | Select-Object -Unique)
      }
      $fa = $addonUpd[$x.id]
      if ($fa) { $x.version = [string]$fa.Version.version; $x.url = [string]$fa.Version.link }
    }
    foreach ($e in $extra.Values) { if (-not ($l | Where-Object { $_.id -eq $e.id })) { [void]$l.Add($e) } }
    , $l
  } 'mises a jour'
  if (Show-EditResult $r) { foreach ($m in $found) { $script:ModUpdates.Remove($m.id) }; Apply-Mods | Out-Null }
}

# ---------------------------------------------------------------------
#  Marché des mods (Forge sp-mod.com)
# ---------------------------------------------------------------------
function Run-Market {
  $query = ''; $page = 1; $sel = 0
  while ($true) {
    Page (T 'Marché des mods' 'Mod market') 'market'
    Ln ("~Cyan~$(Spin) ~Gray~$(T 'recherche sur sp-mod.com' 'searching sp-mod.com')..."); Screen-End
    $res = Forge-Search $query $page
    if (-not $res) { Page (T 'Marché des mods' 'Mod market') 'market'; Ln ('~Yellow~' + (T 'sp-mod.com injoignable.' 'sp-mod.com unreachable.')); Done-Key; return }
    $items = @($res.data | ForEach-Object { $_ })
    $last = [int]$res.meta.last_page; if ($last -lt 1) { $last = 1 }
    $mine = @{}; foreach ($m in (Get-Mods (Read-Coop))) { if ($m.forgeId) { $mine["$($m.forgeId)"] = $true } }
    $title = if ($query) { "`"$query`"" } else { T 'les plus téléchargés' 'most downloaded' }
    $render = {
      param($it, $i, $isSel)
      $have = if ($mine["$($it.id)"]) { "~Green~$($script:Ok)" } else { ' ' }
      $fk = if ($it.fika_compatibility -eq $true) { '~Green~Fika' } else { '~DarkGray~Fika?' }
      "$have ~White~$(Pad ([string]$it.name) 38) ~DarkGray~$([char]0x2193)$(Pad (Fmt-Big $it.downloads) 6) $fk"
    }
    $foot = @(
      "$(KeyCap 'R') ~White~$(T 'rechercher' 'search')~Gray~  $(KeyCap (T 'Entrée' 'Enter')) $(T 'voir / installer' 'view / install')  $(KeyCap 'N') $(T 'page suivante' 'next page')  $(KeyCap 'P') $(T 'précédente' 'previous')",
      "$(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')   ~DarkGray~$(T 'mods compatibles SPT' 'mods compatible with SPT') $SptVersion  ~Green~$($script:Ok)~DarkGray~ = $(T 'déjà dans le groupe' 'already in group')"
    )
    $r = Show-List -Name 'marketlist' -Head { Mods-Head; Ln "~Cyan~$([char]0x25A0) ~White~$(T 'Marché des mods' 'Mod market')  ~DarkGray~sp-mod.com"; Ln } `
          -Title "$title - page $page/$last" -Items $items -Render $render -Footer $foot -Keys @('R', 'N', 'P') -Start $sel -Visible 14 `
          -Empty (T 'aucun résultat' 'no result')
    $sel = $r.Index
    switch ($r.Key) {
      'ESC'   { return }
      'R'     { $query = (Read-Line (T 'Rechercher (Entrée vide = les plus téléchargés)' 'Search (empty = most downloaded)')).Trim(); $page = 1; $sel = 0 }
      'N'     { if ($page -lt $last) { $page++; $sel = 0 } }
      'P'     { if ($page -gt 1) { $page--; $sel = 0 } }
      'ENTER' { if ($items.Count) { Show-ForgeMod $items[$r.Index] } }
    }
  }
}
function Show-ForgeMod($it) {
  Page $it.name 'forgemod'
  Ln ("~Cyan~$(Spin) ~Gray~$(T 'lecture des versions' 'reading versions')..."); Screen-End
  $v = Forge-LatestVersion 'mod' ([int]$it.id)
  $mods = Get-Mods (Read-Coop)
  $have = Find-Mod $mods "mod:$($it.id)"
  Page $it.name 'forgemod'
  Box-Top (T 'Mod' 'Mod') 'DarkCyan' "~DarkGray~$([char]0x2193) $(Fmt-Big $it.downloads)"
  foreach ($line in (Wrap ([string]$it.teaser) 66 | Select-Object -First 3)) { Box-Ln "~Gray~$line" }
  Box-Ln
  if ($v) {
    $fk = switch ([string]$v.fika_compatibility) { 'compatible' { "~Green~$($script:Ok) $(T 'compatible' 'compatible')" } 'incompatible' { "~Red~x $(T 'INCOMPATIBLE' 'INCOMPATIBLE')" } default { "~Yellow~? $(T 'non confirmé' 'not confirmed')" } }
    Box-Ln ("~DarkGray~version   ~White~$($v.version)   ~DarkGray~SPT ~Gray~$($v.spt_version_constraint)   ~DarkGray~Fika $fk")
    $deps = @($v.dependencies | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { $_.name })
    if ($deps.Count) { Box-Ln ("~DarkGray~$(T 'a besoin de' 'needs')  ~Gray~" + ($deps -join ', ') + " ~DarkGray~($(T 'installé tout seul' 'installed automatically'))") }
  } else {
    Box-Ln ('~Red~' + ((T 'Aucune version compatible SPT {0}.' 'No version compatible with SPT {0}.') -f $SptVersion))
  }
  Box-Ln ("~DarkGray~page      ~Gray~$($it.detail_url)")
  Box-Bot
  if ($have -and -not $have.auto) { Ln ("~Green~$($script:Ok) " + (T 'Déjà dans la liste du groupe.' 'Already in the group list.')) }
  $canInstall = $v -and -not ($have -and -not $have.auto)
  Ln (($(if ($canInstall) { "$(KeyCap 'I') ~White~$(T 'installer pour le groupe' 'install for the group')~Gray~   " } else { '' })) + "$(KeyCap 'O') $(T 'ouvrir la page' 'open page')   $(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')")
  Screen-End
  $k = Read-Key; Screen-Reset
  if ($k -eq 'O') { Start-Process $it.detail_url; return }
  if ($k -ne 'I' -or -not $canInstall) { return }

  $why = Test-CanEditMods
  if ($why) { Page $it.name 'forgemod'; Ln "~Yellow~$why"; Done-Key; return }
  # dependances (+ addon Fika) avant de toucher a la liste
  $found = New-Object System.Collections.ArrayList
  $prog = { param($e) [void]$found.Add($e); Page $it.name 'forgemod'; Ln ("~Cyan~$(Spin) ~Gray~$(T 'dépendances' 'dependencies') : ~White~" + (($found | ForEach-Object { $_.name }) -join ', ')); Screen-End }
  try { $acc = Resolve-ForgeMod ([int]$it.id) 'mod' $mods $null $false $prog }
  catch { Page $it.name 'forgemod'; Ln ('~Red~' + $_.Exception.Message); Done-Key; return }
  $new = @($acc.Values | Where-Object { -not (Find-Mod $mods $_.id) })
  if ($new.Count -and -not $new[0].name) { $new[0].name = $it.name; $new[0].page = $it.detail_url }
  Page $it.name 'forgemod'
  Box-Top (T 'Sera installé chez tout le groupe' 'Will be installed for the whole group') 'Green'
  foreach ($e in $new) { Box-Ln ("~Green~+ ~White~$(Pad ([string]$e.name) 36) ~DarkGray~$(Pad $e.version 9)" + $(if ($e.auto) { "~DarkGray~$(T 'dépendance' 'dependency')" } else { '' })) }
  if ($have -and $have.auto) { Box-Ln ("~Gray~$($have.name) ~DarkGray~$(T 'passe de dépendance à mod choisi' 'changes from dependency to chosen mod')") }
  Box-Bot 'Green'
  if ($v.fika_compatibility -ne 'compatible') { Ln ('~Yellow~! ' + (T "Compatibilité Fika non confirmée : ça peut poser problème en coop." 'Fika compatibility not confirmed: it may cause issues in coop.')) }
  if (-not (Ask-YesNo (T 'Installer ?' 'Install?'))) { return }
  $mainId = "mod:$($it.id)"
  $r = Edit-ModList {
    param($l)
    foreach ($e in $new) { if (-not ($l | Where-Object { $_.id -eq $e.id })) { [void]$l.Add($e) } }
    foreach ($x in $l) { if ($x.id -eq $mainId) { $x.auto = $false; $x.enabled = $true } }
    , $l
  } "ajoute $($it.name)"
  if (Show-EditResult $r) { Apply-Mods | Out-Null }
}

# ---------------------------------------------------------------------
#  Réglages de partie (partagés via SVM) + langue (personnelle)
#
#  Tout ce qui se règle ici, dans "Avancé" ou dans Greed.exe atterrit dans
#  le même préréglage SVM, synchronisé champ par champ : n'importe qui peut
#  changer n'importe quel réglage, à tout moment, même pendant que quelqu'un
#  héberge (actif au prochain démarrage de son serveur).
# ---------------------------------------------------------------------
function Settings-When {
  if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { return (T 'Actif au prochain démarrage de TON serveur (redémarrage proposé en sortant).' 'Active on the next start of YOUR server (restart offered when you leave).') }
  $l = Get-Lock
  if ($l -and $l.host -ne $Me -and (Lock-IsFresh $l)) { return ((T '{0} héberge : actif quand il redémarrera son serveur.' '{0} is hosting: active when they restart their server.') -f $l.host) }
  return (T 'Actif au prochain lancement du serveur, chez celui qui héberge.' 'Active the next time the server starts, for whoever hosts.')
}
# Enregistre un changement de réglages pour le groupe : on part de la dernière version
# (les changements des autres sont fusionnés), on applique, on envoie.
# Renvoie @{ Ok ; Text (balisé) }
function Save-GroupChange([scriptblock]$Apply, [switch]$NoPreSync) {
  $hosting = [bool](Get-Process SPT.Server -ErrorAction SilentlyContinue)
  Page (T 'Réglages de partie' 'Game settings') 'settings-save'; Ln ("~Cyan~$(Spin) ~Gray~" + (T 'Enregistrement et envoi au groupe...' 'Saving and sending to the group...')); Screen-End
  $pol = if ($hosting) { 'LocalWins' } else { 'Auto' }
  $lock = if ($hosting) { 'keep' } else { '' }
  $s0 = if ($NoPreSync) { 'ok' } else { Invoke-Sync -Policy $pol -Lock $lock -Msg 'synchro' }
  if (-not $NoPreSync -and @($script:SyncLeft | Where-Object { Is-SvmKey $_ }).Count) {
    return [pscustomobject]@{ Ok = $false; Text = '~Yellow~' + (T 'Les réglages sont en conflit avec GitHub : règle-le avec 3 (Synchroniser) puis réessaie.' 'Settings conflict with GitHub: fix it with 3 (Sync) then try again.') }
  }
  try { & $Apply | Out-Null } catch { return [pscustomobject]@{ Ok = $false; Text = '~Red~' + $_.Exception.Message } }
  $s1 = Invoke-Sync -Policy $pol -Lock $lock -Msg 'reglages'
  $what = $script:SettingsPushed
  if ($s1 -eq 'offline' -or $s0 -eq 'offline') {
    return [pscustomobject]@{ Ok = $true; Text = '~Yellow~' + (T 'Enregistré sur ce PC (GitHub injoignable) : envoi automatique dès que possible.' 'Saved on this PC (GitHub unreachable): uploads automatically as soon as possible.') }
  }
  if (@($script:SyncLeft | Where-Object { Is-SvmKey $_ }).Count) {
    return [pscustomobject]@{ Ok = $false; Text = '~Yellow~' + (T 'Enregistré sur ce PC, mais en conflit avec GitHub : règle-le avec 3 (Synchroniser).' 'Saved on this PC, but conflicting with GitHub: fix it with 3 (Sync).') }
  }
  if (-not $what) { return [pscustomobject]@{ Ok = $true; Text = "~Green~$($script:Ok) " + (T 'Rien à changer : déjà réglé comme ça.' 'Nothing to change: already set that way.') } }
  return [pscustomobject]@{ Ok = $true; Text = "~Green~$($script:Ok) " + (T 'Envoyé au groupe : ' 'Sent to the group: ') + "~White~$what" }
}

# Page /configs (SIC) du serveur qui tourne : ici, ou chez celui qui héberge
function Open-SptConfigsPage {
  $url = $null
  if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { $url = "http://127.0.0.1:$Port/configs" }
  else {
    $l = Get-Lock
    if ($l -and $l.host -ne $Me -and (Lock-IsFresh $l)) { $ip = (Get-Hosts).($l.host); if ($ip) { $url = "http://$($ip):$Port/configs" } }
  }
  if (-not $url) { return '~Yellow~' + (T "Aucun serveur ne tourne : lance la partie (1), puis W pour ouvrir la page." 'No server running: start the game (1), then W to open the page.') }
  try { Start-Process $url } catch { return '~Red~' + $_.Exception.Message }
  return '~Gray~' + (T 'Page ouverte. ~White~Appliquer~Gray~ = tout de suite, mais perdu au redémarrage. Pour garder et partager : enregistre un ~White~preset~Gray~ (icône marque-page), puis ~White~I~Gray~ ici pour l''importer.' 'Page opened. ~White~Apply~Gray~ = right away, but lost on restart. To keep and share: save a ~White~preset~Gray~ (bookmark icon), then ~White~I~Gray~ here to import it.')
}

function Run-Settings([switch]$Hosting) {
  $saved = $false
  $svm = [bool](Svm-Installed)
  $load = { $g = Get-GroupSettings; $o = [ordered]@{}; foreach ($s in $script:GroupSettings) { $o[$s.Id] = [double]$g.Values[$s.Id] }; $o }
  $orig = & $load; $work = & $load
  $lang = $script:Lang
  $nRows = $script:GroupSettings.Count + 1
  $row = 0; $msg = ''
  while ($true) {
    $dirty = @($script:GroupSettings | Where-Object { [Math]::Abs($work[$_.Id] - $orig[$_.Id]) -gt 1e-9 })
    Page (T 'Réglages de partie' 'Game settings') 'settings'
    Box-Top (T 'PARTIE  -  pour tout le groupe' 'GAME  -  for the whole group') 'DarkCyan' $(if ($svm) { "~DarkGray~SVM ~White~$(Svm-PresetName)" } else { '' })
    $i = 0; $anyPerso = $false
    foreach ($s in $script:GroupSettings) {
      if ($i -eq 3) { Box-Ln ("~DarkGray~$([char]0x2500)$([char]0x2500) $(T 'planque' 'hideout')") }
      $isSel = ($i -eq $row); $v = $work[$s.Id]
      $changed = [Math]::Abs($v - $orig[$s.Id]) -gt 1e-9
      $perso = -not $changed -and -not (Is-Step $s.Steps $v)
      if ($perso) { $anyPerso = $true }
      $pre = if ($isSel) { "~Black/Cyan~$($script:Arr)~Gray~ " } else { '  ' }
      $txt = Fmt-Setting $s $v
      $tag = if ($changed) { ' ~Yellow~*' } elseif ($perso) { ' ~Yellow~perso' } else { '' }
      $val = if (-not $svm) { "~DarkGray~$(T 'SVM absent' 'SVM missing')" } elseif ($isSel) { "~Cyan~$([char]0x25C4) ~Black/White~ $txt ~Cyan~ $([char]0x25BA)$tag" } else { "~$(if ([Math]::Abs($v - $s.Vanilla) -gt 1e-6) { 'Yellow' } else { 'White' })~  $txt  $tag" }
      Box-Ln ("$pre~$(if ($isSel) { 'White' } else { 'Gray' })~$(Pad (T $s.Fr $s.En) 24) $val")
      $i++
    }
    Box-Bot
    $isSel = ($row -eq $nRows - 1)
    Box-Top (T 'CE PC' 'THIS PC') 'DarkCyan'
    $lv = if ($lang -eq 'fr') { 'Français' } else { 'English' }
    Box-Ln ("$(if ($isSel) { "~Black/Cyan~$($script:Arr)~Gray~ " } else { '  ' })~$(if ($isSel) { 'White' } else { 'Gray' })~$(Pad (T 'Langue' 'Language') 24) " + $(if ($isSel) { "~Cyan~$([char]0x25C4) ~Black/White~ $lv ~Cyan~ $([char]0x25BA)" } else { "~White~  $lv" }))
    Box-Bot
    # aide de la ligne choisie
    if ($row -lt $script:GroupSettings.Count) { $s = $script:GroupSettings[$row]; Ln ("~DarkGray~$($script:Dot) " + (T $s.HFr $s.HEn)) } else { Ln ("~DarkGray~$($script:Dot) " + (T 'chaque joueur choisit la sienne' 'each player picks their own')) }
    if ($anyPerso) { Ln ('~DarkGray~' + (T "perso = valeur réglée à la main (Greed / avancé) : gardée telle quelle tant qu'on n'y touche pas." 'perso = hand-set value (Greed / advanced): kept as is unless you change it.')) }
    $lc = Get-LastSettingsChange
    if ($lc) { Ln ("~DarkGray~$(T 'dernier changement' 'last change') : ~White~$($lc.Who) ~DarkGray~$(Ago $lc.When) ~Gray~$($lc.What)") }
    if ($msg) { Ln; Ln $msg; $msg = '' }
    Ln
    Ln ("$(KeyCap ([string][char]0x2191 + [char]0x2193)) $(T 'choisir' 'select')  $(KeyCap ([string][char]0x2190 + [char]0x2192)) $(T 'changer' 'change')  $(KeyCap (T 'Entrée' 'Enter')) ~White~$(T 'enregistrer' 'save')" + $(if ($dirty.Count) { " ~Yellow~($($dirty.Count))" } else { '' }) + "~Gray~  $(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')")
    Ln ("$(KeyCap 'A') $(T 'avancé : toutes les valeurs SVM' 'advanced: every SVM value')   $(KeyCap 'G') $(T 'ouvrir Greed (appli SVM)' 'open Greed (SVM app)')")
    Ln ("$(KeyCap 'C') $(T 'config du serveur SPT (fichiers)' 'SPT server config (files)')   $(KeyCap 'W') $(T 'page /configs' '/configs page')   $(KeyCap 'I') $(T 'importer un preset de /configs' 'import a /configs preset')")
    Ln ('~DarkGray~' + (Settings-When))
    Screen-End
    $k = Read-Key
    $cur = if ($row -lt $script:GroupSettings.Count) { $script:GroupSettings[$row] } else { $null }
    switch ($k) {
      'UP'    { if ($row -gt 0) { $row-- } }
      'DOWN'  { if ($row -lt $nRows - 1) { $row++ } }
      'LEFT'  { if ($cur) { if ($svm) { $work[$cur.Id] = Step-Move $cur.Steps $work[$cur.Id] -1 } } else { $lang = $(if ($lang -eq 'fr') { 'en' } else { 'fr' }) } }
      'RIGHT' { if ($cur) { if ($svm) { $work[$cur.Id] = Step-Move $cur.Steps $work[$cur.Id] 1 } } else { $lang = $(if ($lang -eq 'fr') { 'en' } else { 'fr' }) } }
      'W'     { $msg = Open-SptConfigsPage }
      'C'     { if (Run-ServerConfigs) { $saved = $true } }
      'I'     { $script:ImportSaved = $false; $msg = Run-ImportSicPreset; if ($script:ImportSaved) { $saved = $true } }
      'A'     { if ($svm) { if (Run-SvmAdvanced) { $saved = $true }; $orig = & $load; $work = & $load } else { $msg = '~Yellow~' + (T 'SVM n''est pas installé (Mods > ajouter).' 'SVM is not installed (Mods > add).') } }
      'G'     { if ($svm) { $r = Run-Greed; if ($r) { $msg = $r.Text; if ($r.Saved) { $saved = $true } }; $orig = & $load; $work = & $load } else { $msg = '~Yellow~' + (T 'SVM n''est pas installé (Mods > ajouter).' 'SVM is not installed (Mods > add).') } }
      'ESC'   {
        if ($dirty.Count -and -not (Ask-YesNo ((T '{0} changement(s) pas enregistré(s). Quitter quand même ?' '{0} unsaved change(s). Leave anyway?') -f $dirty.Count))) { continue }
        if ($lang -ne $script:Lang) { $script:Lang = $lang; Save-Cfg; Screen-Reset }
        return $saved
      }
      'ENTER' {
        if ($lang -ne $script:Lang) { $script:Lang = $lang; Save-Cfg; Screen-Reset }
        if (-not $dirty.Count) { $msg = "~Green~$($script:Ok) " + (T 'Enregistré.' 'Saved.'); continue }
        $changes = @{}; foreach ($s in $dirty) { $changes[$s.Id] = $work[$s.Id] }
        $r = Save-GroupChange { Set-GroupSettings $changes }
        $msg = $r.Text
        if ($r.Ok) { $saved = $true }
        $orig = & $load; $work = & $load
      }
    }
  }
}

# ---------------------------------------------------------------------
#  Éditeur de valeurs JSON (préréglage SVM ou fichier de config du serveur SPT)
#  $GetPath : { } -> chemin du fichier ; -Svm : règles SVM (sections, champs entiers)
#  Renvoie $true si quelque chose a été envoyé au groupe
# ---------------------------------------------------------------------
function Run-JsonEditor([string]$Title, [scriptblock]$GetPath, [switch]$Svm, [string]$Sub = '') {
  $saved = $false
  $edits = [ordered]@{}; $filter = ''; $sel = 0; $msg = ''
  $c = $null; $view = $null; $items = @(); $dirtyView = $true
  while ($true) {
    if ($null -eq $c) {
      Page $Title 'jsonedit-load'; Ln ("~Cyan~$(Spin) ~Gray~" + (T 'Lecture...' 'Reading...')); Screen-End
      $c = Json-Read (& $GetPath)
      if ($null -eq $c) { Page $Title 'jsonedit'; Ln ('~Red~' + (T 'Fichier introuvable ou illisible.' 'File not found or unreadable.')); Done-Key; return $saved }
      $dirtyView = $true
    }
    if ($dirtyView) {
      $view = Json-Clone $c
      foreach ($p in @($edits.Keys)) { Json-Set $view $p $edits[$p] }
      $flat = Json-Flat $view
      $items = @(foreach ($p in @($flat.Keys)) {
        if ($p -eq 'PresetNotes') { continue }
        if ($filter -and $p -notlike "*$filter*") { continue }
        $on = $true
        if ($Svm) { $sec = ($p -split '\.')[0]; if ((Json-Has $view "$sec.Enable$sec") -and $p -ne "$sec.Enable$sec") { $on = Svm-SectionOn $view $sec } }
        [pscustomobject]@{ Path = $p; V = $flat[$p].V; On = $on; Edited = $edits.Contains($p) }
      })
      $dirtyView = $false
    }
    $head = {
      Mods-Head
      Ln "~Cyan~$([char]0x25A0) ~White~$Title  ~DarkGray~$Sub$(if ($filter) { "  ~Yellow~$(T 'filtre' 'filter') : $filter" })"
      if ($Svm) { Ln ('~DarkGray~' + (T 'gris = section coupée (Enable... = false) : sans effet tant qu''elle est coupée' 'grey = section switched off (Enable... = false): no effect while off')) }
      else { Ln ('~DarkGray~' + (T 'actif au prochain démarrage du serveur ; partagé avec le groupe' 'active on next server start; shared with the group')) }
      if ($msg) { Ln $msg }
      Ln
    }
    $render = {
      param($it, $i, $isSel)
      $pc = if (-not $it.On) { 'DarkGray' } elseif ($isSel) { 'White' } else { 'Gray' }
      $vc = if ($it.Edited) { 'Yellow' } elseif (-not $it.On) { 'DarkGray' } else { 'White' }
      "~$pc~$(Pad $it.Path 44) ~$vc~$(Pad (Json-Show $it.V) 16)" + $(if ($it.Edited) { ' ~Yellow~*' } else { '' })
    }
    $foot = @(
      "$(KeyCap (T 'Entrée' 'Enter')) $(T 'modifier' 'edit')  $(KeyCap 'N') $(T 'ajouter une valeur' 'add a value')  $(KeyCap 'R') $(T 'rechercher' 'search')  $(KeyCap 'S') ~White~$(T 'envoyer au groupe' 'send to group')" + $(if ($edits.Count) { " ~Yellow~($($edits.Count))" } else { '' }),
      "$(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')"
    )
    $r = Show-List -Name 'jsonedit' -Head $head -Title ((T '{0} valeurs' '{0} values') -f $items.Count) -Items $items -Render $render -Footer $foot -Keys @('N', 'R', 'S') -Start $sel -Visible 15 -Empty (T 'aucune valeur' 'no value')
    $sel = $r.Index; $msg = ''
    $intOnly = { param($path, $old) if ($Svm) { Svm-IsIntField $path } else { ($old -is [int]) -or ($old -is [int64]) -or ($old -is [int16]) } }
    switch ($r.Key) {
      'ENTER' {
        $it = $items[$r.Index]
        if ($it.V -is [bool]) { $edits[$it.Path] = -not $it.V; $dirtyView = $true; continue }
        if ($null -ne $it.V -and -not ($it.V -is [ValueType]) -and -not ($it.V -is [string])) { $msg = '~Yellow~' + (T 'Liste : non modifiable ici.' 'List: not editable here.'); continue }
        $in = Read-Line ((T '{0} (actuel {1}, Entrée vide = annuler)' '{0} (now {1}, empty = cancel)') -f $it.Path, (Json-Show $it.V))
        if (-not $in.Trim()) { continue }
        $pv = Json-Parse $in $it.V -IntOnly:(& $intOnly $it.Path $it.V)
        if (-not $pv.Ok) { $msg = '~Red~' + $pv.Why; continue }
        $edits[$it.Path] = $pv.V; $dirtyView = $true
      }
      'N' {
        $path = (Read-Line (T 'Chemin de la valeur (ex. Section.Valeur ; Entrée vide = annuler)' 'Value path (e.g. Section.Value; empty = cancel)')).Trim()
        if (-not $path) { continue }
        if ($path -notmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$') { $msg = '~Red~' + (T 'Chemin invalide : Section.Valeur.' 'Invalid path: Section.Value.'); continue }
        $in = Read-Line ((T 'Valeur pour {0}' 'Value for {0}') -f $path)
        if (-not $in.Trim()) { continue }
        $old = Json-Get $view $path
        $pv = Json-Parse $in $old -IntOnly:(& $intOnly $path $old)
        if (-not $pv.Ok) { $msg = '~Red~' + $pv.Why; continue }
        $edits[$path] = $pv.V; $dirtyView = $true
        if ($Svm) {
          $sec = ($path -split '\.')[0]
          if (((Json-Has $view "$sec.Enable$sec") -and -not (Svm-SectionOn $view $sec)) -or (-not (Json-Has $view "$sec.Enable$sec") -and $path -ne "$sec.Enable$sec")) {
            $msg = '~Yellow~' + ((T 'Pense à activer la section : {0}.Enable{0} = true' 'Remember to switch the section on: {0}.Enable{0} = true') -f $sec)
          }
        }
      }
      'R' { $filter = (Read-Line (T 'Rechercher (Entrée vide = tout)' 'Search (empty = all)')).Trim(); $sel = 0; $dirtyView = $true }
      { $_ -eq 'S' -or $_ -eq 'ESC' } {
        if (-not $edits.Count) { if ($r.Key -eq 'ESC') { return $saved }; continue }
        if ($r.Key -eq 'ESC' -and -not (Ask-YesNo ((T 'Envoyer {0} changement(s) au groupe ?' 'Send {0} change(s) to the group?') -f $edits.Count))) { return $saved }
        $todo = $edits
        $res = Save-GroupChange {
          $p = & $GetPath; $c2 = Json-Read $p
          if ($null -eq $c2) { throw (T 'fichier illisible' 'file unreadable') }
          foreach ($q in @($todo.Keys)) { Json-Set $c2 $q $todo[$q] }
          Write-Utf8 $p (Json-Text $c2)
        }
        $msg = $res.Text
        if ($res.Ok) { $saved = $true; $edits = [ordered]@{}; $c = $null }
        if ($r.Key -eq 'ESC') { Page $Title 'jsonedit-done'; Ln $msg; Done-Key; return $saved }
      }
    }
  }
}
function Run-SvmAdvanced {
  Ensure-SvmPreset | Out-Null
  return (Run-JsonEditor -Title (T 'Réglages avancés' 'Advanced settings') -GetPath { Svm-PresetPath } -Svm -Sub "SVM $(Svm-PresetName)")
}

# ---------------------------------------------------------------------
#  Config du serveur SPT (SPT_Data\configs) : choisir un fichier puis l'éditer
# ---------------------------------------------------------------------
function Run-ServerConfigs {
  $saved = $false; $sel = 0
  while ($true) {
    $files = @(Get-ChildItem -LiteralPath $SptCfgDir -File -Filter *.json -ErrorAction SilentlyContinue | Where-Object { $SptCfgSkip -notcontains $_.Name } | Sort-Object Name)
    if (-not $files.Count) { Page (T 'Config du serveur SPT' 'SPT server config') 'srvcfg'; Ln ('~Yellow~' + (T 'Dossier SPT_Data\configs introuvable.' 'SPT_Data\configs folder not found.')); Done-Key; return $saved }
    $render = {
      param($f, $i, $isSel)
      $shared = Test-Path -LiteralPath (Join-Path $Save ($SptCfgKey + $f.Name))
      "~$(if ($isSel) { 'White' } else { 'Gray' })~$(Pad $f.Name 28) " + $(if ($shared) { "~Yellow~$(T 'réglé par le groupe' 'set by the group')" } else { "~DarkGray~$(T 'origine' 'stock')" })
    }
    $head = { Mods-Head; Ln "~Cyan~$([char]0x25A0) ~White~$(T 'Config du serveur SPT' 'SPT server config')  ~DarkGray~SPT_Data\configs"; Ln ('~DarkGray~' + (T 'Ce que la page /configs ne sait pas garder : ici c''est écrit sur le disque et partagé.' 'What the /configs page cannot keep: here it is written to disk and shared.')); Ln }
    $r = Show-List -Name 'srvcfg' -Head $head -Title ((T '{0} fichiers' '{0} files') -f $files.Count) -Items $files -Render $render -Footer @("$(KeyCap (T 'Entrée' 'Enter')) $(T 'ouvrir' 'open')   $(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')") -Start $sel -Visible 15
    $sel = $r.Index
    if ($r.Key -eq 'ESC') { return $saved }
    $f = $files[$r.Index]
    $path = $f.FullName
    if (Run-JsonEditor -Title (T 'Config du serveur SPT' 'SPT server config') -GetPath ([scriptblock]::Create("'" + $path.Replace("'", "''") + "'")) -Sub $f.Name) { $saved = $true }
  }
}

# ---------------------------------------------------------------------
#  Importer un preset de la page /configs (SIC)
#  La page ne sait pas enregistrer les configs de SPT sur le disque : seulement en
#  mémoire ("Appliquer") ou dans un preset (icône marque-page). Un preset contient
#  TOUTES les configs telles qu'en mémoire, y compris ce que les mods (SVM, SAIN,
#  Questing Bots...) y changent au démarrage : on montre les différences fichier
#  par fichier et on ne garde que ce que la personne reconnaît.
# ---------------------------------------------------------------------
$script:SicFiles = @{ AIRDROP = 'airdrop'; BACKUP = 'backup'; BOT = 'bot'; BTR_DELIVERY = 'btrdelivery'; PMC = 'pmc'; CORE = 'core'; HEALTH = 'health'; HIDEOUT = 'hideout'
  IN_RAID = 'inraid'; INSURANCE = 'insurance'; INVENTORY = 'inventory'; ITEM = 'item'; LOCALE = 'locale'; LOCATION = 'location'; LOOT = 'loot'; MATCH = 'match'; PLAYERSCAV = 'playerscav'
  PMC_CHAT_RESPONSE = 'pmcchatresponse'; QUEST = 'quest'; RAGFAIR = 'ragfair'; REPAIR = 'repair'; SCAVCASE = 'scavcase'; TRADER = 'trader'; WEATHER = 'weather'
  SEASONAL_EVENT = 'seasonalevents'; LOST_ON_DEATH = 'lostondeath'; GIFTS = 'gifts' }
# Lit un preset (gros fichier : Windows PowerShell refuse ConvertFrom-Json au-delà de 2 Mo)
# Renvoie @{ Name ; Configs = @{ HIDEOUT = <objet> ... } }
function Read-SicPreset([string]$path) {
  $txt = [IO.File]::ReadAllText($path)
  $res = [pscustomobject]@{ Name = ''; Configs = [ordered]@{} }
  if ($PSVersionTable.PSVersion.Major -ge 6) {
    $o = $txt | ConvertFrom-Json
    $res.Name = [string]$o.Name
    foreach ($p in @($o.Configs.PSObject.Properties)) { $res.Configs[$p.Name] = $p.Value }
    return $res
  }
  Add-Type -AssemblyName System.Web.Extensions
  $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
  $ser.MaxJsonLength = [int]::MaxValue; $ser.RecursionLimit = 1000
  $o = $ser.DeserializeObject($txt)
  $res.Name = [string]$o['Name']
  foreach ($k in @($o['Configs'].Keys)) { $res.Configs[$k] = ($ser.Serialize($o['Configs'][$k]) | ConvertFrom-Json) }
  return $res
}
function Run-ImportSicPreset {
  $dir = Join-Path $User 'config-presets'
  $list = @(Get-ChildItem -LiteralPath $dir -File -Filter *.json -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object {
    $n = $_.BaseName; try { $head = [IO.File]::ReadAllText($_.FullName).Substring(0, [Math]::Min(600, $_.Length)); if ($head -match '"Name"\s*:\s*"([^"]*)"') { $n = $Matches[1] } } catch {}
    [pscustomobject]@{ Path = $_.FullName; Name = $n; When = $_.LastWriteTime }
  })
  if (-not $list.Count) {
    return ('~Yellow~' + (T 'Aucun preset. Sur la page /configs : fais tes changements, Appliquer, puis enregistre un preset (icône marque-page à côté du nom du preset), et reviens ici (I).' 'No preset. On the /configs page: make your changes, Apply, then save a preset (bookmark icon next to the preset name), and come back here (I).'))
  }
  $head = { Mods-Head; Ln "~Cyan~$([char]0x25A0) ~White~$(T 'Importer un preset de la page /configs' 'Import a /configs page preset')"; Ln }
  $r = Show-List -Name 'sicpresets' -Head $head -Title (T 'Presets' 'Presets') -Items $list -Render { param($it, $i, $s) "~White~$(Pad $it.Name 36) ~DarkGray~$($it.When.ToString('dd/MM HH:mm'))" } -Footer @("$(KeyCap (T 'Entrée' 'Enter')) $(T 'importer' 'import')   $(KeyCap (T 'Échap' 'Esc')) $(T 'retour' 'back')")
  if ($r.Key -ne 'ENTER') { return '' }
  $pick = $list[$r.Index]
  Page (T 'Importer un preset' 'Import a preset') 'sicimport'; Ln ("~Cyan~$(Spin) ~Gray~" + (T 'Lecture du preset et comparaison avec les fichiers...' 'Reading the preset and comparing with the files...')); Screen-End
  try { $pr = Read-SicPreset $pick.Path } catch { return ('~Red~' + (T 'Preset illisible : ' 'Unreadable preset: ') + $_.Exception.Message) }
  $found = @()
  foreach ($id in @($pr.Configs.Keys)) {
    $fn = $script:SicFiles[$id]
    if (-not $fn -or "$fn.json" -eq 'http.json') { continue }
    $fp = Join-Path $SptCfgDir "$fn.json"
    $disk = Json-Read $fp
    if ($null -eq $disk) { continue }
    $all = Json-Diff $disk $pr.Configs[$id]
    $d = @($all | Where-Object { $_.OldHas -and $_.NewHas })   # valeurs changées (pas les ajouts du sérialiseur)
    if ($d.Count) { $found += [pscustomobject]@{ File = "$fn.json"; Path = $fp; Diff = $d } }
  }
  if (-not $found.Count) { return ("~Green~$($script:Ok) " + (T 'Ce preset ne change rien par rapport aux fichiers actuels.' 'This preset changes nothing compared to the current files.')) }
  $keep = @()
  $i = 0
  foreach ($f in $found) {
    $i++
    Page ((T 'Importer « {0} »  ({1}/{2})' 'Import "{0}"  ({1}/{2})') -f $pick.Name, $i, $found.Count) 'sicimport'
    Box-Top ("$($f.File)  -  " + ((T '{0} valeur(s) différente(s)' '{0} different value(s)') -f $f.Diff.Count))
    foreach ($x in @($f.Diff | Select-Object -First 14)) { Box-Ln ("~Gray~$(Pad $x.Path 42) ~DarkGray~$(Pad (Json-Show $x.Old) 10) ~Gray~$([char]0x2192) ~Yellow~$(Json-Show $x.New)") }
    if ($f.Diff.Count -gt 14) { Box-Ln ("~DarkGray~+ $($f.Diff.Count - 14)") }
    Box-Bot
    Ln ('~DarkGray~' + (T "Des différences que tu ne reconnais pas viennent sans doute d'un mod (SVM, SAIN, Questing Bots...) qui change les configs au démarrage : dans ce cas, réponds N." "Differences you don't recognise probably come from a mod (SVM, SAIN, Questing Bots...) that changes configs at startup: then answer N."))
    if (Ask-YesNo (T 'Garder ces changements pour le groupe ?' 'Keep these changes for the group?')) { $keep += $f }
  }
  if (-not $keep.Count) { return ('~DarkGray~' + (T 'Rien importé.' 'Nothing imported.')) }
  $res = Save-GroupChange {
    foreach ($f in $keep) {
      $c2 = Json-Read $f.Path
      foreach ($x in $f.Diff) { Json-Set $c2 $x.Path $x.New }
      Write-Utf8 $f.Path (Json-Text $c2)
    }
  }
  $script:ImportSaved = $res.Ok
  return $res.Text
}

# ---------------------------------------------------------------------
#  Greed.exe (appli officielle de SVM) : ouverte sur le préréglage du groupe,
#  puis tout ce qui y a été enregistré part au groupe à sa fermeture.
#  Renvoie $null ou @{ Saved ; Text }
# ---------------------------------------------------------------------
function Run-Greed {
  $exe = Join-Path $Spt 'Greed.exe'
  if (-not (Test-Path -LiteralPath $exe)) { return [pscustomobject]@{ Saved = $false; Text = '~Yellow~' + (T 'Greed.exe introuvable dans le dossier SPT (il est livré avec SVM).' 'Greed.exe not found in the SPT folder (it ships with SVM).') } }
  if (Get-Process Greed -ErrorAction SilentlyContinue) { return [pscustomobject]@{ Saved = $false; Text = '~Yellow~' + (T 'Greed est déjà ouvert : ferme-le puis recommence (G).' 'Greed is already open: close it and try again (G).') } }
  $hosting = [bool](Get-Process SPT.Server -ErrorAction SilentlyContinue)
  Page 'Greed (SVM)' 'greed'; Ln ("~Cyan~$(Spin) ~Gray~" + (T 'Récupération des derniers réglages du groupe...' 'Fetching the latest group settings...')); Screen-End
  Invoke-Sync -Policy $(if ($hosting) { 'LocalWins' } else { 'Auto' }) -Lock $(if ($hosting) { 'keep' } else { '' }) -Msg 'synchro' | Out-Null
  Ensure-SvmPreset | Out-Null
  $name = Svm-PresetName
  # Greed s'ouvre directement sur le préréglage du groupe (sinon il part d'un "Noname" vide)
  try { [IO.File]::WriteAllText((Join-Path $Spt 'GreedConfig'), "true,$name", (New-Object Text.UTF8Encoding $false)) } catch {}
  $before = @{}; foreach ($k in (Get-Keys $User)) { if (Is-SvmKey $k) { $before[$k] = Get-Hash $User $k } }
  Page 'Greed (SVM)' 'greed'
  Box-Top (T 'Greed est ouvert' 'Greed is open') 'DarkCyan'
  Box-Ln ("~Cyan~1 ~Gray~" + ((T 'Il est ouvert sur le préréglage du groupe : ~White~{0}' 'It opens on the group preset: ~White~{0}') -f $name))
  Box-Ln ("~Cyan~2 ~Gray~" + (T 'Change ce que tu veux (planque, traders, loot, raids...), puis' 'Change whatever you want (hideout, traders, loot, raids...), then') + " ~White~Save")
  Box-Ln ("~Cyan~3 ~Gray~" + (T 'Ferme Greed : SPT Coop envoie tout au groupe.' 'Close Greed: SPT Coop sends everything to the group.'))
  Box-Bot
  Ln ('~Yellow~' + (T "Garde le même nom de préréglage, et ne lance pas le serveur depuis Greed : passe par SPT Coop." "Keep the same preset name, and don't start the server from Greed: use SPT Coop."))
  Ln
  Ln ("~Cyan~$(Spin) ~Gray~" + (T 'En attente de la fermeture de Greed...' 'Waiting for Greed to close...'))
  Screen-End
  try { $p = Start-Process $exe -WorkingDirectory $Spt -PassThru; $p.WaitForExit() }
  catch { return [pscustomobject]@{ Saved = $false; Text = '~Red~' + $_.Exception.Message } }
  Screen-Reset
  $changed = $false
  foreach ($k in (Get-Keys $User)) { if ((Is-SvmKey $k) -and $before[$k] -ne (Get-Hash $User $k)) { $changed = $true } }
  foreach ($k in @($before.Keys)) { if (-not (Test-Path -LiteralPath (Join-Path $User $k))) { $changed = $true } }
  if (-not $changed) { return [pscustomobject]@{ Saved = $false; Text = '~DarkGray~' + (T 'Greed fermé : rien de changé.' 'Greed closed: nothing changed.') } }
  $nn = Svm-PresetName
  $r = Save-GroupChange { } -NoPreSync
  $t = $r.Text
  if ($nn -ne $name) { $t += '   ~Yellow~' + ((T 'Préréglage du groupe changé : {0} -> {1}' 'Group preset changed: {0} -> {1}') -f $name, $nn) }
  return [pscustomobject]@{ Saved = $r.Ok; Text = $t }
}

# ---------------------------------------------------------------------
#  Reprise après une session mal fermée (croix, plantage, coupure)
# ---------------------------------------------------------------------
function Recover-IfNeeded {
  Repo-Refresh | Out-Null
  $l = Get-Lock
  if (-not $l -or $l.host -ne $Me) { return }
  $srv = Get-Process SPT.Server -ErrorAction SilentlyContinue | Select-Object -First 1
  Page (T 'Reprise' 'Recovery') 'recover'
  if ($srv) {
    Ln ('~Cyan~' + (T 'Ton serveur tourne toujours : reprise de la sauvegarde automatique.' 'Your server is still running: resuming autosave.')); Screen-End
    $script:LockSince = $l.since
    Start-Sleep 2
    Host-Loop $srv
  } else {
    Ln ('~Yellow~' + (T "Ta dernière session d'hébergement n'a pas été fermée proprement." 'Your last hosting session was not closed properly.'))
    Ln ('~Cyan~' + (T "Envoi de ta sauvegarde et libération de l'hébergement..." 'Uploading your save and releasing hosting...')); Screen-End
    $r = Invoke-Sync -Policy LocalWins -Lock release -Msg 'fin de session (reprise)'
    if ($r -eq 'ok') { Ln ("~Green~$($script:Ok) " + (T "C'est fait." 'Done.')) } else { Ln ('~Yellow~' + (T "Envoi impossible pour l'instant, nouvel essai plus tard." 'Upload failed for now, will retry later.')) }
    Screen-End
    Start-Sleep 2
  }
}

function Run-Menu {
  Ui-Init
  Page (T 'Démarrage' 'Starting') 'start'; Ln ("~Cyan~$(Spin) ~Gray~$(T 'connexion à GitHub' 'connecting to GitHub')..."); Screen-End
  Recover-IfNeeded
  Apply-Mods | Out-Null
  if (-not (Test-GameOrServer) -and -not (Test-CanEditMods)) {
    if (Ensure-SvmPreset) { Invoke-Sync -Policy Auto -Msg 'SVM : preset SPT-Coop' | Out-Null }
  }
  Set-FikaForceIp (Get-MyIp)
  Update-LauncherServers
  while ($true) {
    if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { Repo-Refresh | Out-Null; Set-SyncResult 'server' | Out-Null }
    else {
      Invoke-Sync -Policy Auto -Msg 'synchro' | Out-Null
      Restart-IfUpdated
      if (@((Get-ModWork).Ops).Count -and -not (Test-GameOrServer)) { Apply-Mods | Out-Null }
    }
    Show-Dashboard
    $k = Read-Key 60
    switch ($k) {
      '1' { Run-Host }
      '2' { if ($script:OtherHost) { Run-Join } }
      '3' {
        Page (T 'Synchronisation' 'Sync') 'sync'
        if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { Ln ('~Yellow~' + (T "Un serveur SPT tourne : ferme-le d'abord." 'An SPT server is running: close it first.')); Done-Key }
        else {
          Ln ("~Cyan~$(Spin) ~Gray~$(T 'synchronisation' 'syncing')..."); Screen-End
          $r = Invoke-Sync -Policy Ask -Msg 'synchro'
          Page (T 'Synchronisation' 'Sync') 'sync'
          switch ($r) {
            'ok'      { Ln ("~Green~$($script:Ok) " + (T 'À jour.' 'Up to date.')); Screen-End; Start-Sleep -Milliseconds 800 }
            'offline' { Ln ('~Yellow~' + (T 'GitHub injoignable.' 'GitHub unreachable.')); Done-Key }
            default   { }
          }
        }
      }
      '4' { Run-Mods }
      '5' { Run-Settings }
      '6' { Run-History }
      'L' { $script:Lang = $(if ($script:Lang -eq 'fr') { 'en' } else { 'fr' }); Save-Cfg }
      'Q' { Cursor-On; Clear-Host; return }
    }
    Screen-Reset
  }
}

# =====================================================================
if (-not (Test-Path (Join-Path $Rt 'SPT.Server.exe'))) { Stop-WithMessage "SPT introuvable / not found : $Spt" }

switch ($Mode) {
  'Setup' {
    Sync-Mods -Quiet | Out-Null
    Set-FikaForceIp (Get-MyIp)
    $first = @(Get-ChildItem -LiteralPath $Base -Recurse -File -ErrorAction SilentlyContinue).Count -eq 0
    $r = Invoke-Sync -Policy $(if ($first) { 'RemoteWins' } else { 'Auto' }) -Msg 'synchro'
    Update-LauncherServers
    Write-Host "  Sauvegarde / save : $r" -ForegroundColor $(if ($r -eq 'ok') { 'Green' } else { 'Yellow' })
    exit 0
  }
  'Sync' {
    $r = Invoke-Sync -Policy $Policy -Msg 'synchro'
    Write-Host "  Sauvegarde / save : $r"
    exit 0
  }
  'Host'  { Ui-Init; Recover-IfNeeded; Run-Host; Run-Menu }
  'Join'  { Ui-Init; Recover-IfNeeded; Invoke-Sync -Policy Auto | Out-Null; Run-Join; Run-Menu }
  default { Run-Menu }
}
