# =====================================================================
#  SPT Coop - réglages de partie via SVM (Server Value Modifier)
#  Préréglage partagé : user\mods\[SVM] Server Value Modifier\Presets\<nom>.json
#  (synchronisé avec la sauvegarde). Valeurs vanilla relevées dans globals.json.
# =====================================================================

$script:SvmDir    = Join-Path $User 'mods\[SVM] Server Value Modifier'
$script:SvmVanilla = @{ Survived = 1.3; Runner = 0.5; MIA = 1.0; Killed = 1.0; Skill = 0.4; Weapon = 1.0 }
$script:XpSteps    = @(0.5, 1, 1.5, 2, 3, 4, 5, 10)
$script:SkillSteps = @(0.5, 1, 1.5, 2, 3, 5, 10)

function Svm-Installed { Test-Path -LiteralPath (Join-Path $script:SvmDir 'Loader') }
function Svm-PresetPath {
  $loader = Join-Path $script:SvmDir 'Loader\loader.json'
  $name = 'SPT-Coop'
  if (Test-Path -LiteralPath $loader) { try { $n = (Get-Content -LiteralPath $loader -Raw | ConvertFrom-Json).CurrentlySelectedPreset; if ($n) { $name = $n } } catch {} }
  return (Join-Path $script:SvmDir "Presets\$name.json")
}
function Svm-Read {
  $p = Svm-PresetPath
  if (-not (Test-Path -LiteralPath $p)) { return $null }
  try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}
function Get-Rates {
  $o = [pscustomobject]@{ Ok = $false; Xp = 1.0; Skill = 1.0 }
  if (Svm-Installed) { $o.Ok = $true }
  $c = Svm-Read
  if (-not $c -or -not $c.Player) { return $o }
  $o.Ok = $true
  if ($c.Player.EnablePlayer) {
    try { $o.Xp = [Math]::Round([double]$c.Player.RaidMult.Survived / $script:SvmVanilla.Survived, 2) } catch {}
    try { $o.Skill = [Math]::Round([double]$c.Player.SkillProgMult / $script:SvmVanilla.Skill, 2) } catch {}
  }
  return $o
}
function Set-Prop($obj, [string]$name, $value) {
  if ($obj.PSObject.Properties[$name]) { $obj.$name = $value } else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}
function Set-Rates([double]$xp, [double]$skill) {
  Ensure-SvmPreset | Out-Null
  $c = Svm-Read
  if (-not $c) { throw (T 'préréglage SVM introuvable' 'SVM preset not found') }
  if (-not $c.Player) { Set-Prop $c 'Player' ([pscustomobject]@{}) }
  $p = $c.Player
  Set-Prop $p 'EnablePlayer' $true
  if (-not $p.PSObject.Properties['RaidMult']) { Set-Prop $p 'RaidMult' ([pscustomobject]@{}) }
  $v = $script:SvmVanilla
  foreach ($k in 'Survived', 'Runner', 'MIA', 'Killed') { Set-Prop $p.RaidMult $k ([Math]::Round($v[$k] * $xp, 3)) }
  Set-Prop $p 'SkillProgMult' ([Math]::Round($v.Skill * $skill, 3))
  Set-Prop $p 'WeaponSkillMult' ([Math]::Round($v.Weapon * $skill, 3))
  Write-Utf8 (Svm-PresetPath) (ConvertTo-Json $c -Depth 20)
}

# SVM sans préréglage = SVM inactif ("Preset or/and Loader is not found or null").
# On crée le préréglage partagé SPT-Coop (valeurs vanilla) et on le sélectionne.
function Ensure-SvmPreset {
  if (-not (Svm-Installed)) { return $false }
  $loader = Join-Path $script:SvmDir 'Loader\loader.json'
  $name = $null
  try { $name = (Get-Content -LiteralPath $loader -Raw | ConvertFrom-Json).CurrentlySelectedPreset } catch {}
  if ($name -and $name -ne 'null' -and (Test-Path -LiteralPath (Join-Path $script:SvmDir "Presets\$name.json"))) { return $false }
  $p = Join-Path $script:SvmDir 'Presets\SPT-Coop.json'
  if (-not (Test-Path -LiteralPath $p)) {
    [IO.Directory]::CreateDirectory((Split-Path $p)) | Out-Null
    $v = $script:SvmVanilla
    $o = [ordered]@{
      PresetNotes = 'SPT Coop : réglages partagés du groupe (modifiables dans SPT Coop > Réglages)'
      Player = [ordered]@{
        EnablePlayer = $true; SkillProgMult = $v.Skill; WeaponSkillMult = $v.Weapon; HydrationLoss = 1; EnergyLoss = 1; BlackStomach = 5
        CharXP = [ordered]@{ ScavKill = 80; ScavHMult = 1.1; PMCKill = 175; PMCHMult = 1.2 }
        RaidMult = [ordered]@{ MIA = $v.MIA; Runner = $v.Runner; Survived = $v.Survived; Killed = $v.Killed }
        DiedHealth = [ordered]@{ Saveeffects = $true; Savehealth = $true; Health_blacked = 0.1 }
      }
    }
    Write-Utf8 $p (ConvertTo-Json $o -Depth 6)
  }
  Write-Utf8 $loader '{"CurrentlySelectedPreset":"SPT-Coop"}'
  return $true
}