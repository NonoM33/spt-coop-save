# =====================================================================
#  SPT Coop : synchronisation de la sauvegarde via ce depot GitHub
#  -Mode Host : recupere la save, prend le verrou, lance serveur + launcher,
#               sauvegarde toutes les 5 min, rend la save a la fermeture.
#  -Mode Join : recupere les infos, ajoute les serveurs au launcher, lance le jeu.
# =====================================================================
param([ValidateSet('Host','Join')][string]$Mode = 'Join')

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo      = Split-Path $PSScriptRoot -Parent
$LocalDir  = Join-Path $env:LOCALAPPDATA 'SPT-Coop'
$LocalCfg  = Join-Path $LocalDir 'config.json'
$Pending   = Join-Path $LocalDir 'save-non-envoyee.flag'
$AutosaveMinutes = 5
$StaleLockHours  = 12

function Say($t, $c = 'Gray') { Write-Host $t -ForegroundColor $c }
function Title($t) { Write-Host ''; Write-Host "=== $t ===" -ForegroundColor Cyan }
function Stop-WithMessage($t) { Say ''; Say $t Red; Read-Host 'Appuie sur Entree pour fermer' | Out-Null; exit 1 }

# ---------- configuration locale (nom du joueur, dossier SPT) ----------
if (-not (Test-Path $LocalCfg)) { Stop-WithMessage "Configuration locale absente ($LocalCfg). Relance le script d'installation." }
$Cfg  = Get-Content $LocalCfg -Raw | ConvertFrom-Json
$Me   = $Cfg.Name
$Spt  = $Cfg.SptRoot
$Rt   = Join-Path $Spt 'SPT_Runtime'
$User = Join-Path $Rt 'user'
$Save = Join-Path $Repo 'save'
$Coop = Get-Content (Join-Path $Repo 'coop.json') -Raw | ConvertFrom-Json
$Port = [int]$Coop.port

# ---------- git ----------
function Git { $out = & git -C $Repo @args 2>&1 | Out-String; $script:GitOut = $out; return ($LASTEXITCODE -eq 0) }
function Git-Pull {
  if (Git pull --rebase --autostash) { return $true }
  Git rebase --abort | Out-Null
  return $false
}
function Git-CommitPush($msg) {
  Git add -A | Out-Null
  if (-not (Git diff --cached --quiet)) { Git commit -q -m $msg | Out-Null } else { return $true }
  for ($i = 0; $i -lt 3; $i++) {
    if (Git push -q) { return $true }
    Git-Pull | Out-Null
  }
  return $false
}
function Git-PushPending {
  for ($i = 0; $i -lt 3; $i++) { if (Git push -q) { return $true }; Git-Pull | Out-Null }
  return $false
}

# ---------- fichiers synchronises (jamais les secrets : credentials, certs, cle API Fika) ----------
$SyncFiles = @(
  'mods\QuestingBots\config.json',
  'mods\Skwizzy.LootingBots\Config\config.json',
  'mods\Solarint-SAIN-ServerMod\CoreOverrides.json',
  'mods\[SVM] Server Value Modifier\Loader\loader.json'
)
$SyncDirs = @('mods\[SVM] Server Value Modifier\Presets')

function Copy-One($from, $to) {
  if (-not (Test-Path -LiteralPath $from)) { return }
  New-Item -ItemType Directory -Force -Path (Split-Path $to -Parent) | Out-Null
  Copy-Item -LiteralPath $from -Destination $to -Force
}
function Mirror-Dir($from, $to, $filter) {
  if (-not (Test-Path -LiteralPath $from)) { return }
  New-Item -ItemType Directory -Force -Path $to | Out-Null
  $src = @(Get-ChildItem -LiteralPath $from -File -Filter $filter)
  foreach ($f in $src) { Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $to $f.Name) -Force }
  $names = $src | ForEach-Object Name
  Get-ChildItem -LiteralPath $to -File -Filter $filter | Where-Object { $names -notcontains $_.Name } | Remove-Item -Force
}
function Sync-ToRepo {
  Mirror-Dir (Join-Path $User 'profiles') (Join-Path $Save 'profiles') '*.json'
  foreach ($f in $SyncFiles) { Copy-One (Join-Path $User $f) (Join-Path $Save $f) }
  foreach ($d in $SyncDirs)  { Mirror-Dir (Join-Path $User $d) (Join-Path $Save $d) '*' }
}
function Sync-FromRepo {
  $rp = Join-Path $Save 'profiles'
  if ((Test-Path $rp) -and @(Get-ChildItem $rp -Filter *.json).Count -gt 0) {
    $bk = Join-Path $User ('profiles\backups\avant-sync-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    if (Test-Path (Join-Path $User 'profiles')) {
      New-Item -ItemType Directory -Force $bk | Out-Null
      Get-ChildItem (Join-Path $User 'profiles') -File -Filter *.json | Copy-Item -Destination $bk
    }
    Mirror-Dir $rp (Join-Path $User 'profiles') '*.json'
  }
  foreach ($f in $SyncFiles) { Copy-One (Join-Path $Save $f) (Join-Path $User $f) }
  foreach ($d in $SyncDirs)  { Mirror-Dir (Join-Path $Save $d) (Join-Path $User $d) '*' }
}

# ---------- verrou d'hebergement ----------
$LockFile = Join-Path $Repo 'host.lock'
function Get-Lock { if (Test-Path $LockFile) { try { Get-Content $LockFile -Raw | ConvertFrom-Json } catch { $null } } }

# ---------- adresses Tailscale ----------
$Ts = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
function Get-MyIp { if (Test-Path $Ts) { (& $Ts ip -4 2>$null | Select-Object -First 1) } }
$HostsFile = Join-Path $Repo 'hosts.json'
function Get-Hosts { if (Test-Path $HostsFile) { Get-Content $HostsFile -Raw | ConvertFrom-Json } else { [pscustomobject]@{} } }

function Update-LauncherServers {
  $dir  = Join-Path $User 'Launcher'
  $file = Join-Path $dir 'LauncherSettings.json'
  New-Item -ItemType Directory -Force $dir | Out-Null
  $s = $null
  if (Test-Path $file) { try { $s = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
  if (-not $s) { $s = [pscustomobject]@{} }
  $keep = @()
  if ($s.PSObject.Properties['Servers'] -and $s.Servers) { $keep = @($s.Servers | Where-Object { $_.Name -notlike 'Serveur de *' -and $_.Name -ne 'Coop (serveur du pote)' }) }
  $id = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $hosts = Get-Hosts
  foreach ($p in $hosts.PSObject.Properties) {
    if ($p.Name -eq $Me) { continue }
    $id++
    $keep += [pscustomobject]@{ Name = "Serveur de $($p.Name)"; IpAddress = "$($p.Value):$Port"; ServerId = [string]$id }
  }
  if ($s.PSObject.Properties['Servers']) { $s.Servers = $keep } else { $s | Add-Member Servers $keep }
  [IO.File]::WriteAllText($file, (ConvertTo-Json $s -Depth 10), (New-Object Text.UTF8Encoding $false))
}

# ---------- mods : installe ce que coop.json demande ----------
function Ensure-Mods {
  $state = Join-Path $LocalDir 'mods-installes.json'
  $done = @(); if (Test-Path $state) { $done = @(Get-Content $state -Raw | ConvertFrom-Json) }
  $todo = @($Coop.mods | Where-Object { $done -notcontains $_.url })
  if ($todo.Count -eq 0) { return }
  Title 'Mise a jour des mods'
  $7z = @("$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $7z) { Say 'Installation de 7-Zip...'; winget install --id 7zip.7zip -e --source winget --accept-package-agreements --accept-source-agreements --silent | Out-Null; $7z = "$env:ProgramFiles\7-Zip\7z.exe" }
  $dl = Join-Path $LocalDir 'mods'; New-Item -ItemType Directory -Force $dl | Out-Null
  foreach ($m in $todo) {
    $f = Join-Path $dl ([IO.Path]::GetFileName($m.url))
    Say "  $($m.name) $($m.version)..."
    try { Invoke-WebRequest -UseBasicParsing $m.url -OutFile $f } catch { Stop-WithMessage "Telechargement impossible : $($m.url)" }
    & $7z x $f "-o$Spt" -y -bso0 -bsp0 | Out-Null
    if ($LASTEXITCODE -gt 1) { Stop-WithMessage "Extraction impossible : $($m.name)" }
    $done += $m.url
  }
  ConvertTo-Json @($done) | Set-Content $state -Encoding UTF8
  Say 'Mods a jour.' Green
}

# =====================================================================
Clear-Host
Say "SPT Coop - $Me - mode $(if ($Mode -eq 'Host') { 'HEBERGER' } else { 'REJOINDRE' })" Cyan
if (-not (Test-Path (Join-Path $Rt 'SPT.Server.exe'))) { Stop-WithMessage "SPT introuvable dans $Spt" }

Title 'Recuperation de la derniere sauvegarde'
if (-not (Git-Pull)) { Stop-WithMessage "Impossible de recuperer le depot GitHub :`n$GitOut" }
Say 'OK' Green

# une sauvegarde precedente n'a pas pu etre envoyee ?
if (Test-Path $Pending) {
  Say 'Une sauvegarde de ta derniere session n''avait pas ete envoyee, envoi...' Yellow
  if (Git-PushPending) { Remove-Item $Pending -Force; Say 'Envoyee.' Green } else { Stop-WithMessage "Envoi impossible (Internet ?) :`n$GitOut" }
}

Ensure-Mods
$lock = Get-Lock

if ($Mode -eq 'Join') {
  Update-LauncherServers
  Title 'Qui heberge ?'
  if ($lock -and $lock.host -ne $Me) {
    Say "$($lock.host) heberge depuis $($lock.since). Dans le launcher, choisis 'Serveur de $($lock.host)'." Green
  } elseif ($lock -and $lock.host -eq $Me) {
    Say 'Le verrou dit que C''EST TOI qui heberges (session precedente mal fermee ?). Lance plutot "SPT Coop - Heberger".' Yellow
  } else {
    Say 'Personne n''heberge pour l''instant. L''un de vous deux doit lancer "SPT Coop - Heberger".' Yellow
  }
  $l = Join-Path $Rt 'SPT.Launcher.exe'
  Start-Process $l -WorkingDirectory $Rt
  Start-Sleep 3
  exit 0
}

# ============================ MODE HEBERGER ============================
Title 'Verrou d''hebergement'
if ($lock -and $lock.host -ne $Me) {
  $age = (Get-Date) - [datetime]$lock.since
  Say "$($lock.host) heberge deja (depuis $($lock.since))." Yellow
  if ($age.TotalHours -lt $StaleLockHours) {
    Say 'Pour jouer avec lui, lance plutot "SPT Coop - Rejoindre".' Yellow
    Say 'Si tu es SUR que son serveur est ferme (PC plante...), tape FORCER pour prendre la main.' DarkYellow
  } else {
    Say "Ce verrou a plus de $StaleLockHours h, il est sans doute oublie. Tape FORCER pour prendre la main." DarkYellow
  }
  if ((Read-Host 'Ta reponse (Entree = annuler)') -ne 'FORCER') { exit 0 }
}
$myIp = Get-MyIp
$hosts = Get-Hosts
if ($myIp -and ($hosts.PSObject.Properties[$Me] -eq $null -or $hosts.$Me -ne $myIp)) {
  if ($hosts.PSObject.Properties[$Me]) { $hosts.$Me = $myIp } else { $hosts | Add-Member $Me $myIp }
  [IO.File]::WriteAllText($HostsFile, (ConvertTo-Json $hosts), (New-Object Text.UTF8Encoding $false))
}
$newLock = [ordered]@{ host = $Me; since = (Get-Date -Format 'yyyy-MM-dd HH:mm'); ip = $myIp }
[IO.File]::WriteAllText($LockFile, (ConvertTo-Json $newLock), (New-Object Text.UTF8Encoding $false))
if (-not (Git-CommitPush "[$Me] commence a heberger")) {
  Git checkout -- . | Out-Null
  Stop-WithMessage "Impossible de prendre le verrou (quelqu'un d'autre vient de le prendre, ou pas d'Internet) :`n$GitOut"
}
Say "Verrou pris : c'est toi l'hote." Green
Update-LauncherServers

Title 'Chargement de la sauvegarde'
Sync-FromRepo
Say 'Sauvegarde chargee dans SPT.' Green

Title 'Demarrage du serveur'
$srv = Get-Process SPT.Server -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $srv) { $srv = Start-Process (Join-Path $Rt 'SPT.Server.exe') -WorkingDirectory $Rt -PassThru }
$i = 0
while (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) -and $i -lt 180) { Start-Sleep 1; $i++; if ($srv.HasExited) { break } }
if ($srv.HasExited) { Say 'Le serveur s''est arrete au demarrage.' Red }
else {
  Say 'Serveur pret.' Green
  Start-Process (Join-Path $Rt 'SPT.Launcher.exe') -WorkingDirectory $Rt
  Say ''
  Say '#############################################################' Green
  Say '#  NE FERME PAS CETTE FENETRE : elle sauvegarde sur GitHub   #' Green
  Say "#  toutes les $AutosaveMinutes min et rend la main a la fin.               #" Green
  Say '#  Pour finir : quitte le jeu, PUIS ferme la fenetre serveur. #' Green
  Say '#############################################################' Green
  if ($myIp) { Say "Ton pote se connecte sur 'Serveur de $Me' ($myIp`:$Port)." Cyan }
  $last = Get-Date
  while (-not $srv.HasExited) {
    Start-Sleep 15
    if (((Get-Date) - $last).TotalMinutes -ge $AutosaveMinutes) {
      $last = Get-Date
      Sync-ToRepo
      if (Git-CommitPush "[$Me] sauvegarde auto") { Say ("{0:HH:mm} sauvegarde envoyee" -f (Get-Date)) DarkGray }
      else { Say ("{0:HH:mm} envoi rate, nouvel essai dans $AutosaveMinutes min" -f (Get-Date)) Yellow }
    }
  }
}

Title 'Fin de session : envoi de la sauvegarde'
Start-Sleep 2
Sync-ToRepo
if (Test-Path $LockFile) { Remove-Item $LockFile -Force }
if (Git-CommitPush "[$Me] fin d'hebergement") {
  Say 'Sauvegarde envoyee et verrou libere. Ton pote peut heberger a son tour.' Green
} else {
  New-Item -ItemType Directory -Force $LocalDir | Out-Null; Set-Content $Pending (Get-Date)
  Say 'ATTENTION : envoi impossible (Internet ?). La sauvegarde reste sur ce PC et partira au prochain lancement.' Red
  Say 'Tant que ce n''est pas envoye, ton pote ne doit PAS heberger.' Red
}
Read-Host 'Appuie sur Entree pour fermer' | Out-Null
