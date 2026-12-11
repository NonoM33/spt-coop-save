# =====================================================================
#  SPT Coop - gestion des mods
#
#  coop.json (partagé sur GitHub) = la liste des mods de TOUT le groupe :
#    { id, name, version, url, kind (mod|addon), forgeId, page, core,
#      enabled, auto (installé comme dépendance), deps [ids] }
#  Chaque PC installe / retire tout seul pour coller à cette liste.
#  mods-etat.json (local) = ce qui est installé ici : { id: { url, version, files[] } }
#
#  Dépendances : ajouter un mod ajoute ses dépendances (auto) ; une dépendance
#  qui ne sert plus à aucun mod est retirée toute seule.
# =====================================================================

$script:ForgeApi  = 'https://sp-mod.com/api/v0'
$script:ModStateF = Join-Path $LocalDir 'mods-etat.json'
$script:OldStateF = Join-Path $LocalDir 'mods-installes.json'
$script:DlDir     = Join-Path $Work 'telechargements'
$script:TmpDir    = Join-Path $Work 'tmp'
$script:CoopFile  = Join-Path $Repo 'coop.json'

# ---------------------------------------------------------------------
#  Forge (sp-mod.com)
# ---------------------------------------------------------------------
function Forge-Get([string]$path) {
  try { return (Invoke-RestMethod ($script:ForgeApi + $path) -TimeoutSec 25 -Headers @{ Accept = 'application/json' }) } catch { return $null }
}
function Forge-Search([string]$query, [int]$page = 1) {
  $q = "/mods?filter[spt_version]=$SptVersion&per_page=20&page=$page"
  if ($query) { $q += '&query=' + [uri]::EscapeDataString($query) } else { $q += '&sort=-downloads' }
  return (Forge-Get $q)
}
# derniere version compatible avec notre SPT (+ dependances)
function Forge-LatestVersion([string]$kind, [int]$id) {
  if ($kind -eq 'addon') {
    $r = Forge-Get "/addon/$id/versions"
  } else {
    $r = Forge-Get "/mod/$id/versions?filter[spt_version]=$SptVersion&sort=-version&include=dependencies"
  }
  if (-not $r) { return $null }
  $v = @($r.data | ForEach-Object { $_ })
  if ($kind -eq 'addon') { $v = @($v | Sort-Object { try { [version]$_.version } catch { [version]'0.0' } } -Descending) }
  return $(if ($v.Count) { $v[0] } else { $null })
}
# addons Fika d'un mod (ex. Questing Bots Fika Sync), version qui colle au mod
function Forge-FikaAddon([int]$modId, [string]$modVersion) {
  $r = Forge-Get "/addons?filter[mod_id]=$modId"
  if (-not $r) { return $null }
  foreach ($a in @($r.data | ForEach-Object { $_ })) {
    if ($a.name -notmatch 'fika') { continue }
    $vs = Forge-Get "/addon/$($a.id)/versions"
    $mm = ($modVersion -split '\.')[0..1] -join '.'
    $best = @($vs.data | ForEach-Object { $_ } | Where-Object { ($_.mod_version_constraint -replace '^[~^=v ]+', '') -like "$mm*" } |
              Sort-Object { try { [version]$_.version } catch { [version]'0.0' } } -Descending) | Select-Object -First 1
    if ($best) { return [pscustomobject]@{ Addon = $a; Version = $best } }
  }
  return $null
}

# ---------------------------------------------------------------------
#  coop.json
# ---------------------------------------------------------------------
function Read-Coop { Get-Content $script:CoopFile -Raw -Encoding UTF8 | ConvertFrom-Json }
function Get-Mods($coop) {
  $l = New-Object System.Collections.ArrayList
  foreach ($m in @($coop.mods | ForEach-Object { $_ })) {
    foreach ($p in 'core', 'enabled', 'auto') { if (-not $m.PSObject.Properties[$p]) { $m | Add-Member -NotePropertyName $p -NotePropertyValue ($p -eq 'enabled') } }
    if (-not $m.PSObject.Properties['deps']) { $m | Add-Member -NotePropertyName deps -NotePropertyValue @() }
    $m.deps = @($m.deps | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { [string]$_ })
    [void]$l.Add($m)
  }
  return , $l
}
function Write-Coop($coop, $mods) {
  $o = [ordered]@{ sptVersion = $coop.sptVersion; port = $coop.port; mods = @($mods | ForEach-Object {
        [ordered]@{ id = $_.id; name = $_.name; version = $_.version; url = $_.url; kind = $_.kind; forgeId = $_.forgeId; page = $_.page
                    core = [bool]$_.core; enabled = [bool]$_.enabled; auto = [bool]$_.auto; deps = [string[]]@($_.deps) } }) }
  Write-Utf8 $script:CoopFile (ConvertTo-Json $o -Depth 6)
}
function Find-Mod($mods, [string]$id) { foreach ($m in $mods) { if ($m.id -eq $id) { return $m } }; return $null }

# Qui a besoin de qui : retire les dependances orphelines, active/desactive les dependances auto
function Normalize-Mods($mods) {
  $byId = @{}; foreach ($m in $mods) { $byId[$m.id] = $m }
  $closure = {
    param($roots)
    $seen = @{}; $st = New-Object System.Collections.Stack
    foreach ($r in $roots) { foreach ($d in @($r.deps)) { $st.Push($d) } }
    while ($st.Count) { $d = $st.Pop(); if ($seen[$d]) { continue }; $seen[$d] = $true; if ($byId[$d]) { foreach ($x in @($byId[$d].deps)) { $st.Push($x) } } }
    $seen
  }
  $need = & $closure @($mods | Where-Object { -not $_.auto -and $_.enabled })
  $ref  = & $closure @($mods | Where-Object { -not $_.auto })
  $out = New-Object System.Collections.ArrayList
  foreach ($m in $mods) {
    if ($m.auto) {
      if (-not $ref[$m.id]) { continue }               # plus personne n'en a besoin -> retire
      $m.enabled = [bool]$need[$m.id]
    }
    [void]$out.Add($m)
  }
  return , $out
}
# mods actifs qui ont besoin (directement ou non) de $id
function Get-Dependents($mods, [string]$id) {
  $res = @(); $byId = @{}; foreach ($m in $mods) { $byId[$m.id] = $m }
  foreach ($m in $mods) {
    if ($m.id -eq $id -or -not $m.enabled) { continue }
    $seen = @{}; $st = New-Object System.Collections.Stack; foreach ($d in @($m.deps)) { $st.Push($d) }
    while ($st.Count) { $d = $st.Pop(); if ($seen[$d]) { continue }; $seen[$d] = $true; if ($d -eq $id) { $res += $m; break }; if ($byId[$d]) { foreach ($x in @($byId[$d].deps)) { $st.Push($x) } } }
  }
  return $res
}

# Prepare les entrees a ajouter pour un mod Forge (+ dependances + addon Fika), sans rien installer
function Resolve-ForgeMod([int]$forgeId, [string]$kind = 'mod', $mods, $acc = $null, [bool]$auto = $false, [scriptblock]$Progress = $null) {
  if (-not $acc) { $acc = [ordered]@{} }
  $id = "${kind}:$forgeId"
  if ($acc.Contains($id)) { return $acc }
  $existing = Find-Mod $mods $id
  if ($existing) { $acc[$id] = $existing; return $acc }
  $v = Forge-LatestVersion $kind $forgeId
  if (-not $v) { throw ((T 'Aucune version compatible SPT {0} pour ce mod.' 'No version compatible with SPT {0} for this mod.') -f $SptVersion) }
  $info = (Forge-Get "/$kind/$forgeId").data
  $name = if ($info) { $info.name } else { $null }
  $page = if ($info) { $info.detail_url } else { $null }
  $e = [pscustomobject]@{ id = $id; name = $name; version = [string]$v.version; url = [string]$v.link; kind = $kind; forgeId = $forgeId; page = $page
                          core = $false; enabled = $true; auto = $auto; deps = @() }
  $acc[$id] = $e
  if ($Progress) { & $Progress $e }
  foreach ($d in @($v.dependencies | ForEach-Object { $_ } | Where-Object { $_ })) {
    $did = "mod:$($d.id)"; $e.deps += $did
    if (-not $acc.Contains($did) -and -not (Find-Mod $mods $did)) {
      Resolve-ForgeMod ([int]$d.id) 'mod' $mods $acc $true $Progress | Out-Null
      if ($acc[$did] -and -not $acc[$did].name) { $acc[$did].name = $d.name; $acc[$did].page = $d.detail_url }
    }
  }
  if ($kind -eq 'mod') {
    $fa = Forge-FikaAddon $forgeId $e.version
    if ($fa) {
      $aid = "addon:$($fa.Addon.id)"; $e.deps += $aid
      if (-not $acc.Contains($aid) -and -not (Find-Mod $mods $aid)) {
        $acc[$aid] = [pscustomobject]@{ id = $aid; name = $fa.Addon.name; version = [string]$fa.Version.version; url = [string]$fa.Version.link; kind = 'addon'
                                        forgeId = [int]$fa.Addon.id; page = $fa.Addon.detail_url; core = $false; enabled = $true; auto = $true; deps = @() }
        if ($Progress) { & $Progress $acc[$aid] }
      }
    }
  }
  return $acc
}

# ---------------------------------------------------------------------
#  Etat local (ce qui est installe sur CE PC)
# ---------------------------------------------------------------------
function Read-ModState {
  $s = @{}
  if (Test-Path $script:ModStateF) {
    try { $o = Get-Content $script:ModStateF -Raw | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $s[$p.Name] = $p.Value } } catch {}
    return $s
  }
  # ancien format : simple liste d'adresses telechargees -> on retrouve les mods par leur adresse
  if (Test-Path $script:OldStateF) {
    $urls = @()
    try { $urls = @((Get-Content $script:OldStateF -Raw | ConvertFrom-Json) | ForEach-Object { $_ } | ForEach-Object { [string]$_ }) } catch {}
    foreach ($m in (Get-Mods (Read-Coop))) {
      $old = if ($m.PSObject.Properties['oldUrl']) { $m.oldUrl } else { $m.url }
      if ($urls -contains $m.url -or $urls -contains $old) { $s[$m.id] = [pscustomobject]@{ url = $m.url; version = $m.version; files = $null; archive = [IO.Path]::GetFileName($old) } }
    }
    Save-ModState $s
  }
  return $s
}
function Save-ModState($s) {
  $o = [ordered]@{}; foreach ($k in ($s.Keys | Sort-Object)) { $o[$k] = $s[$k] }
  Write-Utf8 $script:ModStateF (ConvertTo-Json $o -Depth 5)
}

# ---------------------------------------------------------------------
#  Telechargement + mise en forme d'une archive
# ---------------------------------------------------------------------
function Get-7z {
  $7z = @("$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $7z) {
    winget install --id 7zip.7zip -e --source winget --accept-package-agreements --accept-source-agreements --silent --disable-interactivity | Out-Null
    $7z = "$env:ProgramFiles\7-Zip\7z.exe"
    if (-not (Test-Path $7z)) { throw (T '7-Zip est nécessaire (https://www.7-zip.org).' '7-Zip is required (https://www.7-zip.org).') }
  }
  return $7z
}
function Safe-Name([string]$s) { ($s -replace '[^\w\.\-]+', '_') }
function Download-Mod($m) {
  [IO.Directory]::CreateDirectory($script:DlDir) | Out-Null
  $base = Safe-Name "$($m.id)-$($m.version)"
  $hit = Get-ChildItem -LiteralPath $script:DlDir -Filter "$base.*" -File -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($hit) { return $hit.FullName }
  $tmp = Join-Path $script:DlDir "$base.part"
  $r = Invoke-WebRequest -UseBasicParsing -Uri $m.url -OutFile $tmp -PassThru -TimeoutSec 600
  $final = ''
  try { $final = [string]$r.BaseResponse.ResponseUri.AbsolutePath } catch {}
  $cd = ''; try { $cd = [string]$r.Headers['Content-Disposition'] } catch {}
  $ext = [IO.Path]::GetExtension($(if ($cd -match 'filename="?([^";]+)') { $Matches[1] } else { $final })).ToLower()
  if (-not $ext -or $ext.Length -gt 5) { $ext = '.bin' }
  $ct = ''; try { $ct = [string]$r.Headers['Content-Type'] } catch {}
  if ($ct -match 'text/html') { Remove-Item $tmp -Force; throw (T 'le lien mène à une page web, pas à un fichier : installation manuelle nécessaire' 'the link leads to a web page, not a file: manual install needed') }
  $dst = Join-Path $script:DlDir "$base$ext"
  Move-Item $tmp $dst -Force
  return $dst
}
# Extrait et range l'archive comme le dossier SPT : BepInEx\..., SPT_Runtime\user\mods\..., Greed.exe
# Renvoie le dossier prepare (a copier dans SPT)
function Stage-Package([string]$file) {
  $raw = Join-Path $script:TmpDir 'raw'; $out = Join-Path $script:TmpDir 'out'
  foreach ($d in $raw, $out) { if (Test-Path $d) { Remove-Item $d -Recurse -Force }; [IO.Directory]::CreateDirectory($d) | Out-Null }
  if ($file -match '\.dll$') {
    [IO.Directory]::CreateDirectory("$out\BepInEx\plugins") | Out-Null
    Copy-Item -LiteralPath $file "$out\BepInEx\plugins\" -Force
    return $out
  }
  $7z = Get-7z
  & $7z x $file "-o$raw" -y -bso0 -bsp0 -bse0 | Out-Null
  if ($LASTEXITCODE -gt 1) { throw (T 'archive illisible' 'unreadable archive') }
  $known = 'BepInEx', 'SPT_Runtime', 'SPT', 'user', 'plugins', 'patchers', 'mods', 'config'
  $cur = $raw
  for ($i = 0; $i -lt 4; $i++) {
    $items = @(Get-ChildItem -LiteralPath $cur -Force)
    if (@($items | Where-Object { $_.PSIsContainer -and $known -contains $_.Name }).Count) { break }
    $dirs = @($items | Where-Object { $_.PSIsContainer })
    $files = @($items | Where-Object { -not $_.PSIsContainer -and $_.Extension -notmatch '^\.(md|txt|url|png|jpg)$' })
    if ($dirs.Count -eq 1 -and $files.Count -eq 0) { $cur = $dirs[0].FullName } else { break }
  }
  foreach ($it in @(Get-ChildItem -LiteralPath $cur -Force)) {
    if ($it.PSIsContainer) {
      $dest = switch ($it.Name) {
        'BepInEx' { 'BepInEx' }; 'SPT_Runtime' { 'SPT_Runtime' }; 'SPT' { 'SPT_Runtime' }; 'user' { 'SPT_Runtime\user' }
        'plugins' { 'BepInEx\plugins' }; 'patchers' { 'BepInEx\patchers' }; 'config' { 'BepInEx\config' }; 'mods' { 'SPT_Runtime\user\mods' }
        default {
          if (@(Get-ChildItem -LiteralPath $it.FullName -Recurse -Filter *.dll -File).Count) { "BepInEx\plugins\$($it.Name)" } else { $null }
        }
      }
      if ($dest) {
        $target = Join-Path $out $dest; [IO.Directory]::CreateDirectory($target) | Out-Null
        Copy-Item -Path "$([Management.Automation.WildcardPattern]::Escape($it.FullName))\*" $target -Recurse -Force
      }
    } elseif ($it.Extension -eq '.dll') {
      [IO.Directory]::CreateDirectory("$out\BepInEx\plugins") | Out-Null; Copy-Item -LiteralPath $it.FullName "$out\BepInEx\plugins\" -Force
    } elseif ($it.Extension -eq '.exe') {
      Copy-Item -LiteralPath $it.FullName $out -Force
    }
  }
  if (-not @(Get-ChildItem -LiteralPath $out -Recurse -File).Count) { throw (T "format d'archive inconnu" 'unknown archive layout') }
  return $out
}
function Get-StagedFiles([string]$out) {
  $n = $out.TrimEnd('\').Length + 1
  @(Get-ChildItem -LiteralPath $out -Recurse -File | ForEach-Object { $_.FullName.Substring($n) })
}

function Install-Mod($m, $state) {
  $file = Download-Mod $m
  $out = Stage-Package $file
  $files = Get-StagedFiles $out
  foreach ($f in $files) {
    $dst = Join-Path $Spt $f
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst)) | Out-Null
    Copy-Item -LiteralPath (Join-Path $out $f) $dst -Force
  }
  Remove-Item $script:TmpDir -Recurse -Force -ErrorAction SilentlyContinue
  $state[$m.id] = [pscustomobject]@{ url = $m.url; version = $m.version; files = [string[]]$files; archive = [IO.Path]::GetFileName($file) }
  Save-ModState $state
}
# fichiers d'un mod installe (relit l'archive si installe avant la v3)
function Get-ModFiles([string]$id, $state) {
  $s = $state[$id]
  $files = @($s.files | ForEach-Object { $_ } | Where-Object { $_ })
  if ($files.Count) { return $files }
  $arc = if ($s.archive) { Join-Path $script:DlDir $s.archive } else { $null }
  if (-not $arc -or -not (Test-Path -LiteralPath $arc)) { $arc = Download-Mod ([pscustomobject]@{ id = $id; version = $s.version; url = $s.url }) }
  $files = Get-StagedFiles (Stage-Package $arc)
  Remove-Item $script:TmpDir -Recurse -Force -ErrorAction SilentlyContinue
  return $files
}
# supprime des fichiers (sauf ceux d'un autre mod) ; -Deep : retire aussi le dossier du mod entier
function Remove-ModFiles($files, [string]$ownerId, $state, [switch]$Deep) {
  $others = @{}
  foreach ($k in $state.Keys) { if ($k -ne $ownerId) { foreach ($f in @($state[$k].files)) { if ($f) { $others[[string]$f] = $true } } } }
  $dirs = @{}
  foreach ($f in $files) {
    if ($others[$f]) { continue }
    $p = Join-Path $Spt $f
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
    $d = [IO.Path]::GetDirectoryName($p); while ($d -and $d.Length -gt $Spt.Length + 1) { $dirs[$d] = $true; $d = [IO.Path]::GetDirectoryName($d) }
  }
  $keep = @('BepInEx', 'BepInEx\plugins', 'BepInEx\patchers', 'BepInEx\config', 'SPT_Runtime', 'SPT_Runtime\user', 'SPT_Runtime\user\mods') | ForEach-Object { Join-Path $Spt $_ }
  $modRoots = @((Join-Path $Spt 'SPT_Runtime\user\mods\*'), (Join-Path $Spt 'BepInEx\plugins\*'))
  foreach ($d in ($dirs.Keys | Sort-Object Length -Descending)) {
    if ($keep -contains $d -or -not (Test-Path -LiteralPath $d)) { continue }
    $rest = @(Get-ChildItem -LiteralPath $d -Recurse -File -Force -ErrorAction SilentlyContinue)
    if (-not $rest.Count) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue; continue }
    # le dossier du mod contient encore ce que le mod a cree lui-meme (cache, logs) : parti avec lui
    $mine = -not @($rest | Where-Object { $others[$_.FullName.Substring($Spt.Length + 1)] }).Count
    if ($Deep -and $mine -and @($modRoots | Where-Object { $d -like $_ }).Count) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
  }
}
function Uninstall-Mod([string]$id, $state) {
  $files = Get-ModFiles $id $state
  Remove-ModFiles $files $id $state -Deep
  $state.Remove($id)
  Save-ModState $state
}
# mise a jour : on installe par-dessus, puis on retire seulement les fichiers qui n'existent plus
function Update-Mod($m, $state) {
  $old = @(); try { $old = Get-ModFiles $m.id $state } catch {}
  Install-Mod $m $state
  $now = @{}; foreach ($f in @($state[$m.id].files)) { $now[[string]$f] = $true }
  Remove-ModFiles @($old | Where-Object { -not $now[$_] }) $m.id $state
}
# ---------------------------------------------------------------------
#  Aligne CE PC sur coop.json (installe / met a jour / retire)
#  Renvoie 'ok' | 'busy' (jeu ou serveur ouvert) | 'error'
# ---------------------------------------------------------------------
function Get-ModWork {
  $mods = Get-Mods (Read-Coop); $state = Read-ModState
  $want = @{}; foreach ($m in $mods) { if ($m.enabled) { $want[$m.id] = $m } }
  $ops = @()
  foreach ($k in @($state.Keys)) {
    if (-not $want[$k]) { $ops += [pscustomobject]@{ Op = 'remove'; Id = $k; Name = $(if ($x = Find-Mod $mods $k) { $x.name } else { $k }); Ver = $state[$k].version; Mod = $null; Status = 'wait'; Err = '' } }
    elseif ($want[$k].url -ne $state[$k].url) { $ops += [pscustomobject]@{ Op = 'update'; Id = $k; Name = $want[$k].name; Ver = $want[$k].version; Mod = $want[$k]; Status = 'wait'; Err = '' } }
  }
  foreach ($m in $want.Values) { if (-not $state.ContainsKey($m.id)) { $ops += [pscustomobject]@{ Op = 'install'; Id = $m.id; Name = $m.name; Ver = $m.version; Mod = $m; Status = 'wait'; Err = '' } } }
  return [pscustomobject]@{ Ops = $ops; State = $state }
}
# l'archive d'un mod contient ses reglages par defaut : on remet les reglages d'avant
# l'installation ($snap = copie prise juste avant, y compris un changement pas encore
# envoye, fait dans Greed par exemple) ; a defaut, la derniere version synchronisee.
# (seulement pour les mods presents : pas de dossier fantome pour un mod retire)
function Snapshot-SharedConfigs([string]$snap) {
  if (Test-Path -LiteralPath $snap) { Remove-Item -LiteralPath $snap -Recurse -Force }
  foreach ($k in (Get-Keys $User)) { if ($k -notlike 'profiles\*' -and -not (Is-SptCfgKey $k)) { Copy-Key $User $snap $k } }
}
function Restore-SharedConfigs([string]$snap) {
  $all = @{}
  foreach ($r in @($snap, $Base)) { if ($r -and (Test-Path -LiteralPath $r)) { foreach ($k in (Get-Keys $r)) { if ($k -notlike 'profiles\*' -and -not (Is-SptCfgKey $k)) { $all[$k] = $true } } } }
  foreach ($k in @($all.Keys)) {
    $top = ($k -split '\\')[0..1] -join '\'
    if (-not (Test-Path -LiteralPath (Join-Path $User $top))) { continue }
    if ($snap -and (Test-Path -LiteralPath (Join-Path $snap $k))) { Copy-Key $snap $User $k }
    elseif (Test-Path -LiteralPath (Join-Path $Base $k)) { Copy-Key $Base $User $k }
  }
}
# Mods fournis avec SPT Coop (scripts\server-mod\<dossier>) : copiés dans user\mods et tenus à jour.
#   SptCoopConfigPersist : "Appliquer" sur la page /configs est aussi gardé sur le disque
#   (sinon tout revient à zéro au redémarrage) ; la synchro le partage ensuite.
function Install-BundledMods {
  $src = Join-Path $PSScriptRoot '..\server-mod'
  if (-not (Test-Path -LiteralPath $src)) { return }
  if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { return }     # DLL verrouillée : au prochain coup
  foreach ($d in @(Get-ChildItem -LiteralPath $src -Directory)) {
    $dst = Join-Path $User "mods\$($d.Name)"
    foreach ($f in @(Get-ChildItem -LiteralPath $d.FullName -File -Recurse)) {
      $rel = $f.FullName.Substring($d.FullName.Length + 1)
      $t = Join-Path $dst $rel
      if ((Test-Path -LiteralPath $t) -and (Get-FileHash -LiteralPath $t -Algorithm SHA1).Hash -eq (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA1).Hash) { continue }
      try { [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($t)) | Out-Null; Copy-Item -LiteralPath $f.FullName -Destination $t -Force } catch {}
    }
  }
}
function Test-GameOrServer { [bool](Get-Process SPT.Server, EscapeFromTarkov -ErrorAction SilentlyContinue) }

function Draw-ModOps($ops, [string]$title) {
  Page $title 'modops'
  Box-Top (T 'Mods' 'Mods')
  foreach ($o in $ops) {
    $verb = switch ($o.Op) { 'install' { T 'installer' 'install' } 'update' { T 'mettre à jour' 'update' } 'remove' { T 'retirer' 'remove' } }
    $icon = switch ($o.Status) { 'wait' { "~DarkGray~$($script:Off)" } 'run' { "~Cyan~$(Spin)" } 'ok' { "~Green~$($script:Ok)" } 'err' { '~Red~x' } }
    $col = switch ($o.Status) { 'ok' { 'Gray' } 'err' { 'Red' } 'run' { 'White' } default { 'DarkGray' } }
    Box-Ln ("$icon ~$col~" + (Pad ([string]$o.Name) 34) + " ~DarkGray~" + (Pad "$verb $($o.Ver)" 24))
    if ($o.Err) { Box-Ln ("    ~Red~" + $o.Err) }
  }
  Box-Bot
  Screen-End
}

function Sync-Mods([switch]$Quiet) {
  $w = Get-ModWork
  if (-not $w.Ops.Count) { return 'ok' }
  if (Test-GameOrServer) { return 'busy' }
  $ops = $w.Ops; $state = $w.State
  $ok = $true
  $snap = Join-Path $Work 'reglages-avant-mods'
  Snapshot-SharedConfigs $snap
  foreach ($o in $ops) {
    $o.Status = 'run'
    if (-not $Quiet) { Draw-ModOps $ops (T 'Mise à jour des mods du groupe' 'Updating the group mods') }
    else { Write-Host "  $($o.Op) $($o.Name) $($o.Ver)" }
    try {
      switch ($o.Op) {
        'remove'  { Uninstall-Mod $o.Id $state }
        'update'  { Update-Mod $o.Mod $state }
        'install' { Install-Mod $o.Mod $state }
      }
      $o.Status = 'ok'
    } catch {
      $o.Status = 'err'; $o.Err = [string]$_.Exception.Message; $ok = $false
    }
  }
  Restore-SharedConfigs $snap
  Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
  if (-not $Quiet) {
    Draw-ModOps $ops (T 'Mise à jour des mods du groupe' 'Updating the group mods')
    if ($ok) { Start-Sleep -Milliseconds 700 } else { Done-Key }
  }
  return $(if ($ok) { 'ok' } else { 'error' })
}

# ---------------------------------------------------------------------
#  Modifier la liste du groupe (commit + push, avec nouvel essai si
#  quelqu'un a envoye en meme temps). $change : { param($mods) ; renvoie la liste }
# ---------------------------------------------------------------------
function Test-CanEditMods {
  if (Get-Process SPT.Server -ErrorAction SilentlyContinue) { return (T "Un serveur SPT tourne sur ce PC : ferme-le d'abord." 'An SPT server is running on this PC: close it first.') }
  if (Get-Process EscapeFromTarkov -ErrorAction SilentlyContinue) { return (T "Le jeu est ouvert : ferme-le d'abord." 'The game is running: close it first.') }
  $l = Get-Lock
  if ($l -and $l.host -ne $Me -and (Lock-IsFresh $l)) { return ((T '{0} héberge en ce moment : attends la fin de sa partie.' '{0} is hosting right now: wait until the session ends.') -f $l.host) }
  return $null
}
function Edit-ModList([scriptblock]$change, [string]$msg) {
  for ($try = 0; $try -lt 4; $try++) {
    if (-not (Repo-Refresh)) { return 'offline' }
    $why = Test-CanEditMods; if ($why) { $script:EditWhy = $why; return 'blocked' }
    $coop = Read-Coop
    $mods = Normalize-Mods (& $change (Get-Mods $coop))
    Write-Coop $coop $mods
    $r = Commit-Push "[$Me] mods : $msg"
    if ($r -eq 'ok' -or $r -eq 'nochange') { return 'ok' }
    if ($r -eq 'offline') { return 'offline' }
  }
  return 'offline'
}
