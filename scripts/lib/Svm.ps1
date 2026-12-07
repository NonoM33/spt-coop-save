# =====================================================================
#  SPT Coop - réglages de partie via SVM (Server Value Modifier)
#  Préréglage partagé : user\mods\[SVM] Server Value Modifier\Presets\<nom>.json
#  (synchronisé avec la sauvegarde). Valeurs vanilla relevées dans globals.json.
# =====================================================================

$script:SvmDir    = Join-Path $User 'mods\[SVM] Server Value Modifier'
$script:SvmVanilla = @{ Survived = 1.3; Runner = 0.5; MIA = 1.0; Killed = 1.0; Skill = 0.4; Weapon = 1.0 }
$script:XpSteps    = @(0.5, 1, 1.5, 2, 3, 4, 5, 10)
$script:SkillSteps = @(0.5, 1, 1.5, 2, 3, 5, 10)
$script:FleaSteps  = @(1, 5, 10, 15, 20)
$script:FleaVanilla = 15
# Section Fleamarket de SVM : quand elle est active, SVM réécrit TOUT le marché avec ces valeurs.
# Elles reprennent la config vanilla de SPT 4.1.6 (ragfair.json + globals.json), sauf ce que SVM
# ne sait pas reproduire : lots de boîtes de munitions, prix des lots/presets, chance de lots (0,5 -> 1 %).
$script:FleaVanillaCfg = [ordered]@{
  EnableFleamarket = $true; EnablePlayerOffers = $true; FleaMarketLevel = 15
  FleaFIR = $false; FleaNoFIRSell = $false; EventOffers = $false; FeesMult = 3
  Sell_chance = 50; Sell_mult = 1.24; Tradeoffer_min = 0; Tradeoffer_max = 1; Rep_gain = 0.02; Rep_loss = 0.03
  TieredFlea = $true; DisableBSGList = $false; OverrideOffers = $false; SellOffersAmount = 10; EnableFleaConditions = $false
  DynamicOffers = [ordered]@{
    ExpireThreshold = 1400; BundleOfferChance = 1; BarterChance = 0; Stack_min = 10; Stack_max = 600
    PerOffer_min = 7; PerOffer_max = 30; Eurooffers = 8; Dollaroffers = 14; Roubleoffers = 78
    NonStack_min = 1; NonStack_max = 10; Time_min = 6; Time_max = 60; Price_min = 0.8; Price_max = 1.2
  }
}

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
  $o = [pscustomobject]@{ Ok = $false; Xp = 1.0; Skill = 1.0; Flea = $script:FleaVanilla }
  if (Svm-Installed) { $o.Ok = $true }
  $c = Svm-Read
  if (-not $c -or -not $c.Player) { return $o }
  $o.Ok = $true
  if ($c.Player.EnablePlayer) {
    try { $o.Xp = [Math]::Round([double]$c.Player.RaidMult.Survived / $script:SvmVanilla.Survived, 2) } catch {}
    try { $o.Skill = [Math]::Round([double]$c.Player.SkillProgMult / $script:SvmVanilla.Skill, 2) } catch {}
  }
  if ($c.PSObject.Properties['Fleamarket'] -and $c.Fleamarket.EnableFleamarket -and $c.Fleamarket.EnablePlayerOffers) {
    try { $o.Flea = [int]$c.Fleamarket.FleaMarketLevel } catch {}
  }
  return $o
}
function Set-Prop($obj, [string]$name, $value) {
  if ($obj.PSObject.Properties[$name]) { $obj.$name = $value } else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}
function Set-Rates([double]$xp, [double]$skill, [int]$flea = -1) {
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
  if ($flea -ge 0) {
    if ($flea -eq $script:FleaVanilla) {
      # niveau normal : on laisse le marché vanilla intact (section SVM coupée)
      if ($c.PSObject.Properties['Fleamarket']) { Set-Prop $c.Fleamarket 'EnableFleamarket' $false; Set-Prop $c.Fleamarket 'EnablePlayerOffers' $false }
    } else {
      $fm = ConvertTo-Json $script:FleaVanillaCfg -Depth 4 | ConvertFrom-Json
      $fm.FleaMarketLevel = $flea
      Set-Prop $c 'Fleamarket' $fm
    }
  }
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
      PresetNotes = 'SPT Coop : reglages partages du groupe (SPT Coop > Reglages / Settings)'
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