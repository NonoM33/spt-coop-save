# =====================================================================
#  SPT Coop - outils JSON : lecture/écriture, chemins "Section.Cle",
#  différences et fusion "à 3 versions" champ par champ.
#
#  Fusion : base (dernière version synchronisée) / ce PC / GitHub
#    - un champ changé d'un seul côté -> on garde ce changement
#    - le même champ changé des deux côtés -> vrai conflit (rare)
#  => Charles change le temps de construction pendant que Nono change
#     l'XP : les deux changements sont gardés, sans question.
# =====================================================================

function Set-Prop($obj, [string]$name, $value) {
  if ($obj.PSObject.Properties[$name]) { $obj.$name = $value } else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}
function Json-IsObj($x) { return ($x -is [System.Management.Automation.PSCustomObject]) }
function Json-Read([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  try { return ([IO.File]::ReadAllText($path) | ConvertFrom-Json) } catch { return $null }
}
function Json-Text($obj) { ConvertTo-Json -InputObject $obj -Depth 50 }
function Json-Clone($obj) { if ($null -eq $obj) { return $null }; return ((Json-Text $obj) | ConvertFrom-Json) }

# valeur -> texte comparable (3 et 3.0 identiques, true/false, "texte", [listes])
function Json-Key($v) {
  if ($null -eq $v) { return 'null' }
  if ($v -is [bool]) { return $(if ($v) { 'true' } else { 'false' }) }
  if ($v -is [string]) { return (ConvertTo-Json -InputObject $v -Compress) }
  if ($v -is [ValueType]) { return ([double]$v).ToString('R', [Globalization.CultureInfo]::InvariantCulture) }
  return (ConvertTo-Json -InputObject $v -Compress -Depth 50)
}
# valeur -> texte lisible pour l'écran
function Json-Show($v) {
  if ($null -eq $v) { return '-' }
  if ($v -is [string]) { return $v }
  return (Json-Key $v)
}

# Aplatit un objet : "Hideout.HideoutConstMult" -> @{ V = valeur ; K = clé de comparaison }
function Json-Flat($node, [string]$prefix = '', $acc = $null) {
  if ($null -eq $acc) { $acc = [ordered]@{} }
  if (Json-IsObj $node) {
    $props = @($node.PSObject.Properties)
    if ($props.Count -eq 0) { if ($prefix) { $acc[$prefix] = @{ V = $node; K = '{}' } }; return $acc }
    foreach ($p in $props) {
      $k = if ($prefix) { "$prefix.$($p.Name)" } else { $p.Name }
      Json-Flat $p.Value $k $acc | Out-Null
    }
  } elseif ($prefix) {
    $acc[$prefix] = @{ V = $node; K = (Json-Key $node) }
  }
  return $acc
}
function Json-Get($root, [string]$path) {
  $o = $root
  foreach ($n in ($path -split '\.')) {
    if (-not (Json-IsObj $o) -or -not $o.PSObject.Properties[$n]) { return $null }
    $o = $o.$n
  }
  return $o
}
function Json-Has($root, [string]$path) {
  $parts = $path -split '\.'; $o = $root
  foreach ($n in $parts) { if (-not (Json-IsObj $o) -or -not $o.PSObject.Properties[$n]) { return $false }; $o = $o.$n }
  return $true
}
function Json-Set($root, [string]$path, $value) {
  $parts = @($path -split '\.'); $o = $root
  for ($i = 0; $i -lt $parts.Count - 1; $i++) {
    $n = $parts[$i]
    if (-not $o.PSObject.Properties[$n] -or -not (Json-IsObj $o.$n)) { Set-Prop $o $n ([pscustomobject]@{}) }
    $o = $o.$n
  }
  Set-Prop $o $parts[-1] $value
}
function Json-Remove($root, [string]$path) {
  $parts = @($path -split '\.'); $o = $root
  for ($i = 0; $i -lt $parts.Count - 1; $i++) {
    if (-not (Json-IsObj $o) -or -not $o.PSObject.Properties[$parts[$i]]) { return }
    $o = $o.($parts[$i])
  }
  if ((Json-IsObj $o) -and $o.PSObject.Properties[$parts[-1]]) { $o.PSObject.Properties.Remove($parts[-1]) }
}

# Différences entre deux objets : @( @{ Path; Old; New; OldHas; NewHas } )
function Json-Diff($old, $new) {
  $fo = if ($null -ne $old) { Json-Flat $old } else { [ordered]@{} }
  $fn = if ($null -ne $new) { Json-Flat $new } else { [ordered]@{} }
  $out = New-Object System.Collections.ArrayList
  $seen = @{}
  foreach ($p in @($fo.Keys) + @($fn.Keys)) {
    if ($seen[$p]) { continue }; $seen[$p] = $true
    $a = $fo[$p]; $b = $fn[$p]
    $ka = if ($a) { $a.K } else { $null }; $kb = if ($b) { $b.K } else { $null }
    if ([string]::Equals($ka, $kb)) { continue }
    [void]$out.Add([pscustomobject]@{ Path = $p; Old = $(if ($a) { $a.V } else { $null }); New = $(if ($b) { $b.V } else { $null }); OldHas = [bool]$a; NewHas = [bool]$b })
  }
  return , $out
}

# Fusion à 3 versions. Renvoie @{ Result (part de GitHub + changements de ce PC) ; Conflicts }
# Conflicts : champs changés des deux côtés, avec les deux valeurs (Result garde GitHub)
function Json-Merge3($base, $local, $remote) {
  $fb = Json-Flat $base; $fl = Json-Flat $local; $fr = Json-Flat $remote
  $res = Json-Clone $remote
  $conf = New-Object System.Collections.ArrayList
  $seen = @{}
  foreach ($p in @($fb.Keys) + @($fl.Keys) + @($fr.Keys)) {
    if ($seen[$p]) { continue }; $seen[$p] = $true
    $b = $fb[$p]; $l = $fl[$p]; $r = $fr[$p]
    $kb = if ($b) { $b.K } else { $null }; $kl = if ($l) { $l.K } else { $null }; $kr = if ($r) { $r.K } else { $null }
    if ([string]::Equals($kl, $kr)) { continue }          # identiques des deux côtés
    if ([string]::Equals($kl, $kb)) { continue }          # seul GitHub a changé : déjà dans Result
    if ([string]::Equals($kr, $kb)) {                     # seul ce PC a changé
      if ($l) { Json-Set $res $p $l.V } else { Json-Remove $res $p }
      continue
    }
    [void]$conf.Add([pscustomobject]@{ Path = $p; Base = $(if ($b) { $b.V } else { $null }); Local = $(if ($l) { $l.V } else { $null }); Remote = $(if ($r) { $r.V } else { $null }); LocalHas = [bool]$l; RemoteHas = [bool]$r })
  }
  return [pscustomobject]@{ Result = $res; Conflicts = $conf }
}
# Tranche les champs en conflit : 'local' (ce PC) ou 'remote' (GitHub, déjà en place)
function Json-ApplyPrefer($merge, [string]$prefer) {
  if ($prefer -ne 'local') { return }
  foreach ($c in $merge.Conflicts) { if ($c.LocalHas) { Json-Set $merge.Result $c.Path $c.Local } else { Json-Remove $merge.Result $c.Path } }
}

# "0,5" / "x2" / "true" / "texte" -> valeur typée ; $old donne le type attendu
function Json-Parse([string]$s, $old, [switch]$IntOnly) {
  $t = $s.Trim()
  if ($old -is [bool] -or $t -match '^(true|false|vrai|faux|oui|non|on|off)$') {
    return [pscustomobject]@{ Ok = $true; V = ($t -match '^(true|vrai|oui|on|1)$') }
  }
  $n = $t -replace '^[xX]\s*', '' -replace ',', '.'
  $d = 0.0
  if ($n -match '^-?\d+(\.\d+)?$' -and [double]::TryParse($n, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
    if ($IntOnly) {
      if ($d -ne [Math]::Floor($d)) { return [pscustomobject]@{ Ok = $false; V = $null; Why = (T 'nombre entier attendu' 'whole number expected') } }
      return [pscustomobject]@{ Ok = $true; V = [int64]$d }
    }
    if ($d -eq [Math]::Floor($d) -and ($old -is [int] -or $old -is [int64])) { return [pscustomobject]@{ Ok = $true; V = [int64]$d } }
    return [pscustomobject]@{ Ok = $true; V = $d }
  }
  if ($old -is [ValueType] -and $old -isnot [bool]) { return [pscustomobject]@{ Ok = $false; V = $null; Why = (T 'nombre attendu' 'number expected') } }
  return [pscustomobject]@{ Ok = $true; V = $t }
}
