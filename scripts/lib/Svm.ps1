# =====================================================================
#  SPT Coop - réglages de partie via SVM (Server Value Modifier)
#  Préréglage partagé : user\mods\[SVM] Server Value Modifier\Presets\<nom>.json
#  (synchronisé avec la sauvegarde, fusion champ par champ : lib\Json.ps1).
#
#  Trois façons de régler, toutes dans le même fichier, donc toujours d'accord :
#    - SPT Coop > Réglages            (XP, compétences, marché, planque...)
#    - SPT Coop > Réglages > Avancé   (n'importe quelle valeur SVM)
#    - Greed.exe (l'appli officielle de SVM), lancé depuis SPT Coop ou à la main
#  Ce qui est changé ailleurs que dans SPT Coop est détecté à la synchro,
#  envoyé au groupe et affiché sur le tableau de bord ("qui a changé quoi").
#
#  Règle d'or : on n'écrit QUE les valeurs que la personne a changées.
#  Une valeur réglée à la main (ex. XP x2,37 dans Greed) n'est jamais
#  "arrondie" ou écrasée par un autre réglage.
# =====================================================================

$script:SvmDir     = Join-Path $User 'mods\[SVM] Server Value Modifier'
$script:SvmKeyRoot = 'mods\[SVM] Server Value Modifier\'
$script:SvmVanilla = @{ Survived = 1.3; Runner = 0.5; MIA = 1.0; Killed = 1.0; Skill = 0.4; Weapon = 1.0 }
$script:XpSteps    = @(0.5, 1, 1.5, 2, 3, 4, 5, 10)
$script:SkillSteps = @(0.5, 1, 1.5, 2, 3, 5, 10)
$script:FleaSteps  = @(1, 5, 10, 15, 20)
$script:TimeSteps  = @(0.001, 0.01, 0.05, 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 3)
$script:FuelSteps  = @(0.001, 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2)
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

# Champs entiers de SVM (relevés dans ses modèles) : y écrire 0.5 ferait planter la lecture
# du préréglage, et SVM se désactiverait en entier au démarrage du serveur.
$script:SvmIntFields = @{}
foreach ($n in ('AIAmount AIDifficulty AIType Access AccessTime AirtimeMax AirtimeMin AmountOnSale ArmorDurability_Max ArmorDurability_Min ArmorMax ArmorMin ' +
  'BTRCoverPrice BTRHeight BTRStreetsChance BTRStreetsTimeMax BTRStreetsTimeMin BTRTaxiPrice BTRWidth BTRWoodsChance BTRWoodsTimeMax BTRWoodsTimeMin BackpackStacking ' +
  'BarterChance BarterMax BarterMin Bigmap_air BitcoinTime BundleOfferChance CarCustoms CarExtractTime CarInterchange CarLighthouse CarSandbox CarShoreline CarStreets CarWoods ' +
  'Charisma Chest CoopPaidCustoms CoopPaidInterchange CoopPaidLighthouse CoopPaidReserve CoopPaidSandbox CoopPaidShoreline CoopPaidStreets CoopPaidWoods CratesMax CratesMin ' +
  'CrouchToStand CultistBossesChance CultistCustoms CultistFactory CultistGroundZero CultistMaxRewards CultistShoreline CultistWoods Currency DollarStack Dollaroffers Endurance ' +
  'EuroStack Eurooffers ExpireThreshold Fence FirstHeight FirstWidth FleaArmor_Max FleaArmor_Min FleaFood_Max FleaFood_Min FleaKeys_Max FleaKeys_Min FleaMarketLevel ' +
  'FleaMedical_Max FleaMedical_Min FleaSpec_Max FleaSpec_Min FleaVests_Max FleaVests_Min FleaWeapons_Max FleaWeapons_Min FourthHeight FourthWidth FreeHealLvl FreeHealRaids ' +
  'GPStack Glukhar GoonsFactoryChance GunDurability_Max GunDurability_Min Head Height HostilePMC HostileSamePMC HoundsCustoms HoundsWoods InsuranceAttachmentChance ' +
  'InsuranceInterval InsuranceTimeOverride Interchange_air JumpConsumption Kaban KeyCardDurabilityThreshold KeyDurabilityThreshold Killa KillaFactoryChance KolontayGZ ' +
  'KolontayStreets LargeCaliberRound LayToStand LeaveTime LeftArm LeftLeg Level LevelDownMargin LevelUpMargin Lifespan Lighthouse_air MarksmanRound Mastery MaxBitcoins ' +
  'MaxEnergy MaxExtracts MaxHydration MaxItems MaxKills MaxSpecExits MaxStaminaHands MaxStaminaLegs MinDurabSell MinExtracts MinItems MinKills MinSpecExits MusclePainTime ' +
  'NonStack_max NonStack_min OnKilledState OnLeftState OnMIAState OnRunnerState OnSurvivedState PMCKill PMCRatio PMCToScav PartisanCustoms PartisanLighthouse ' +
  'PartisanShoreline PartisanWoods PeaceFighters PerOffer_max PerOffer_min PistolRound PraporStorageTime Prapor_Max Prapor_Min PremiumAmountOnSale PresetCount PresetMax ' +
  'PresetMin PrestigeCharisma PrestigeCurrency PrestigeEndurance PrestigeLevel PrestigeStrength QuestAmount QuestRedeemDefault QuestRedeemUnheard RaidTime RaiderLab ' +
  'RaiderReserve Reroll Reserve_air Reshala ReturnChancePrapor ReturnChanceTherapist RifleRound RightArm RightLeg Rogue Roubleoffers RubStack SandboxAccessLevel Sandbox_air ' +
  'Sanitar ScavKill ScavTimer ScavToPMC Season SecondHeight SecondWidth SellOffersAmount Sell_chance Shoreline_air ShotgunRound Shturman SkierFighters SkillFPoints ' +
  'SkillFatigueReset SkillPointsBeforeFatigue Skills SpecSlots Stack_max Stack_min StashLvl1 StashLvl2 StashLvl3 StashLvl4 StashTUE StockTime_Max StockTime_Min Stomach ' +
  'Streets_air Strength Tagilla TagillaNight TherapistStorageTime Therapist_Max Therapist_Min ThirdHeight ThirdWidth TimeBeforeDeployLocal Time_max Time_min Timeacceleration ' +
  'Tradeoffer_max Tradeoffer_min TransitHeight TransitWidth Trio TrioLighthouse TrioShoreline TrioWoods Types WaterFilterRate WaterFilterTime WeaponMax WeaponMin Width ' +
  'Woods_air Zryachiy').Split(' ')) { if ($n) { $script:SvmIntFields[$n] = $true } }
function Svm-IsIntField([string]$path) { return [bool]$script:SvmIntFields[($path -split '\.')[-1]] }

# ---------------------------------------------------------------------
#  Catalogue des réglages proposés dans SPT Coop (tous partagés)
#    Kind : mult (x2 = deux fois plus) | time (x0.1 = dix fois plus court) | level
#    Git  : libellé court (sans accent) pour les messages de l'historique
# ---------------------------------------------------------------------
$script:GroupSettings = @(
  [pscustomobject]@{ Id = 'xp';       Kind = 'mult';  Steps = $script:XpSteps;    Vanilla = 1.0; Path = $null;                           Git = 'XP';            Fr = "Multiplicateur d'XP";        En = 'XP multiplier';         HFr = 'XP de fin de raid (survie, MIA, mort, run-through)';            HEn = 'end-of-raid XP (survived, MIA, killed, run-through)' }
  [pscustomobject]@{ Id = 'skill';    Kind = 'mult';  Steps = $script:SkillSteps; Vanilla = 1.0; Path = $null;                           Git = 'competences';   Fr = 'Compétences';                En = 'Skills';                HFr = 'vitesse de progression des compétences et des armes';           HEn = 'skill and weapon mastery progression speed' }
  [pscustomobject]@{ Id = 'flea';     Kind = 'level'; Steps = $script:FleaSteps;  Vanilla = 15;  Path = $null;                           Git = 'marche niv.';   Fr = 'Marché dès le niveau';       En = 'Flea from level';       HFr = 'niveau pour acheter/vendre au marché (Tarkov : 15)';            HEn = 'level to buy/sell on the flea (Tarkov: 15)' }
  [pscustomobject]@{ Id = 'build';    Kind = 'time';  Steps = $script:TimeSteps;  Vanilla = 1.0; Path = 'Hideout.HideoutConstMult';      Git = 'construction';  Fr = 'Temps de construction';      En = 'Construction time';     HFr = 'planque : durée de construction et d''amélioration des modules'; HEn = 'hideout: build and upgrade time of every module' }
  [pscustomobject]@{ Id = 'craft';    Kind = 'time';  Steps = $script:TimeSteps;  Vanilla = 1.0; Path = 'Hideout.HideoutProdMult';       Git = 'fabrication';   Fr = 'Temps de fabrication';       En = 'Crafting time';         HFr = 'planque : durée des fabrications (atelier, labo, cuisine...)';  HEn = 'hideout: craft time (workbench, lab, nutrition unit...)' }
  [pscustomobject]@{ Id = 'scavcase'; Kind = 'time';  Steps = $script:TimeSteps;  Vanilla = 1.0; Path = 'Hideout.ScavCaseTime';          Git = 'coffre scav';   Fr = 'Durée du coffre scav';       En = 'Scav case time';        HFr = 'planque : temps de retour du coffre scav';                      HEn = 'hideout: scav case return time' }
  [pscustomobject]@{ Id = 'fuel';     Kind = 'mult';  Steps = $script:FuelSteps;  Vanilla = 1.0; Path = 'Hideout.FuelConsumptionRate';   Git = 'carburant';     Fr = 'Conso. de carburant';        En = 'Fuel consumption';      HFr = 'planque : vitesse à laquelle le générateur vide les bidons';    HEn = 'hideout: how fast the generator burns fuel' }
)
function Find-GroupSetting([string]$id) { foreach ($s in $script:GroupSettings) { if ($s.Id -eq $id) { return $s } }; return $null }

function Svm-Installed { Test-Path -LiteralPath (Join-Path $script:SvmDir 'Loader') }
function Svm-PresetName([string]$root = $User) {
  $loader = Join-Path $root 'mods\[SVM] Server Value Modifier\Loader\loader.json'
  $name = 'SPT-Coop'
  $l = Json-Read $loader
  if ($l -and $l.CurrentlySelectedPreset -and [string]$l.CurrentlySelectedPreset -ne 'null') { $name = [string]$l.CurrentlySelectedPreset }
  return $name
}
function Svm-PresetPath { return (Join-Path $script:SvmDir "Presets\$(Svm-PresetName).json") }
function Svm-Read { return (Json-Read (Svm-PresetPath)) }
function Is-SvmKey([string]$k) { return $k.StartsWith($script:SvmKeyRoot) }

function Svm-SectionOn($c, [string]$section) {
  if ($null -eq $c -or -not (Json-IsObj $c) -or -not (Json-IsObj $c.$section)) { return $false }
  $flag = if ($section -eq 'Fleamarket') { 'EnableFleamarket' } else { "Enable$section" }
  return [bool](Json-Get $c "$section.$flag")
}

# Valeurs EFFECTIVES (ce que le serveur appliquera) : une section SVM coupée = vanilla
function Get-SettingsFrom($c) {
  $v = [ordered]@{}
  foreach ($s in $script:GroupSettings) { $v[$s.Id] = [double]$s.Vanilla }
  if (-not $c) { return $v }
  if (Svm-SectionOn $c 'Player') {
    $x = Json-Get $c 'Player.RaidMult.Survived'; if ($null -ne $x) { $v['xp'] = [double]$x / $script:SvmVanilla.Survived }
    $x = Json-Get $c 'Player.SkillProgMult';     if ($null -ne $x) { $v['skill'] = [double]$x / $script:SvmVanilla.Skill }
  }
  if ((Svm-SectionOn $c 'Fleamarket') -and (Json-Get $c 'Fleamarket.EnablePlayerOffers')) {
    $x = Json-Get $c 'Fleamarket.FleaMarketLevel'; if ($null -ne $x) { $v['flea'] = [double]$x }
  }
  if (Svm-SectionOn $c 'Hideout') {
    foreach ($s in $script:GroupSettings) { if ($s.Path) { $x = Json-Get $c $s.Path; if ($null -ne $x) { $v[$s.Id] = [double]$x } } }
  }
  return $v
}
function Get-GroupSettings {
  $o = [pscustomobject]@{ Ok = [bool](Svm-Installed); Preset = (Svm-PresetName); Values = (Get-SettingsFrom (Svm-Read)) }
  return $o
}
# compat : ancien nom
function Get-Rates { $g = Get-GroupSettings; return [pscustomobject]@{ Ok = $g.Ok; Xp = $g.Values['xp']; Skill = $g.Values['skill']; Flea = [int]$g.Values['flea'] } }

function Is-Step($steps, [double]$v) { foreach ($s in $steps) { if ([Math]::Abs($s - $v) -le [Math]::Max(1e-6, [Math]::Abs($s) * 1e-3)) { return $true } }; return $false }
function Step-Move($steps, [double]$v, [int]$dir) {
  if ($dir -gt 0) { foreach ($s in $steps) { if ($s -gt $v * 1.0001 + 1e-9) { return [double]$s } } }
  else { for ($i = $steps.Count - 1; $i -ge 0; $i--) { if ($steps[$i] -lt $v * 0.9999 - 1e-9) { return [double]$steps[$i] } } }
  return $v
}
function Fmt-Num2([double]$v) {
  $r = if ([Math]::Abs($v) -ge 10) { [Math]::Round($v, 1) } elseif ([Math]::Abs($v) -ge 0.1) { [Math]::Round($v, 2) } else { [Math]::Round($v, 3) }
  return ([string]$r).Replace(',', '.')
}
# texte affiché pour une valeur du catalogue
function Fmt-Setting($s, [double]$v, [switch]$Short) {
  switch ($s.Kind) {
    'level' { $t = [string][int]$v; if (-not $Short -and [int]$v -eq [int]$s.Vanilla) { $t += ' (vanilla)' }; return $t }
    'time' {
      $t = 'x' + (Fmt-Num2 $v)
      if ($Short) { return $t }
      if ($v -le 0.0015) { return "$t  " + (T 'quasi instantané' 'near instant') }
      if ([Math]::Abs($v - 1) -lt 1e-6) { return "$t (vanilla)" }
      if ($v -lt 1) { return "$t  " + ((T '{0}x plus rapide' '{0}x faster') -f (Fmt-Num2 (1 / $v))) }
      return "$t  " + ((T '{0}x plus long' '{0}x longer') -f (Fmt-Num2 $v))
    }
    default {
      $t = 'x' + (Fmt-Num2 $v)
      if (-not $Short -and $s.Id -eq 'fuel' -and $v -le 0.0015) { return "$t  " + (T 'presque rien' 'almost none') }
      if (-not $Short -and [Math]::Abs($v - 1) -lt 1e-6) { $t += ' (vanilla)' }
      return $t
    }
  }
}

# ---------------------------------------------------------------------
#  Écriture : seulement les réglages changés ($changes : id -> valeur)
# ---------------------------------------------------------------------
function Set-GroupSettings($changes) {
  Ensure-SvmPreset | Out-Null
  $p = Svm-PresetPath
  $c = Json-Read $p
  if ($null -eq $c) { throw (T 'préréglage SVM introuvable ou illisible' 'SVM preset not found or unreadable') }
  $cur = Get-SettingsFrom $c
  foreach ($id in @($changes.Keys)) {
    $new = [double]$changes[$id]
    switch ($id) {
      'xp' {
        $on = Svm-SectionOn $c 'Player'
        $ratio = if ($cur['xp'] -gt 0) { $new / $cur['xp'] } else { $new }
        foreach ($k in 'Survived', 'Runner', 'MIA', 'Killed') {
          $old = Json-Get $c "Player.RaidMult.$k"
          # on garde les écarts réglés à la main entre survie/MIA/mort : tout est multiplié pareil
          $val = if ($on -and $null -ne $old) { [double]$old * $ratio } else { $script:SvmVanilla[$k] * $new }
          Json-Set $c "Player.RaidMult.$k" ([Math]::Round($val, 4))
        }
        Json-Set $c 'Player.EnablePlayer' $true
      }
      'skill' {
        $on = Svm-SectionOn $c 'Player'
        $ratio = if ($cur['skill'] -gt 0) { $new / $cur['skill'] } else { $new }
        foreach ($pair in @(@('SkillProgMult', $script:SvmVanilla.Skill), @('WeaponSkillMult', $script:SvmVanilla.Weapon))) {
          $old = Json-Get $c "Player.$($pair[0])"
          $val = if ($on -and $null -ne $old) { [double]$old * $ratio } else { $pair[1] * $new }
          Json-Set $c "Player.$($pair[0])" ([Math]::Round($val, 4))
        }
        Json-Set $c 'Player.EnablePlayer' $true
      }
      'flea' {
        $lvl = [int][Math]::Round($new)
        $on = (Svm-SectionOn $c 'Fleamarket') -and (Json-Get $c 'Fleamarket.EnablePlayerOffers')
        if ($on) {
          if ($lvl -eq $script:FleaVanilla -and (Flea-IsVanilla $c.Fleamarket)) {
            # rien d'autre de réglé dans le marché : on rend la main au marché vanilla de SPT
            Json-Set $c 'Fleamarket.EnableFleamarket' $false; Json-Set $c 'Fleamarket.EnablePlayerOffers' $false
          } else {
            Json-Set $c 'Fleamarket.FleaMarketLevel' $lvl     # le reste du marché (réglé dans Greed...) ne bouge pas
          }
        } elseif ($lvl -ne $script:FleaVanilla) {
          $fm = (ConvertTo-Json $script:FleaVanillaCfg -Depth 4) | ConvertFrom-Json
          $fm.FleaMarketLevel = $lvl
          Set-Prop $c 'Fleamarket' $fm
        }
      }
      default {
        $s = Find-GroupSetting $id
        if (-not $s -or -not $s.Path) { continue }
        $sec = ($s.Path -split '\.')[0]
        Json-Set $c $s.Path ([Math]::Round($new, 4))
        Json-Set $c "$sec.Enable$sec" $true
      }
    }
  }
  # Planque revenue entièrement à x1 et rien d'autre de réglé dedans -> section coupée (100 % vanilla)
  if ((Svm-SectionOn $c 'Hideout') -and (Hideout-IsOnlyCatalogAtVanilla $c.Hideout)) { Json-Set $c 'Hideout.EnableHideout' $false }
  Write-Utf8 $p (Json-Text $c)
}
function Flea-IsVanilla($fm) {
  $ref = Json-Flat ((ConvertTo-Json $script:FleaVanillaCfg -Depth 4) | ConvertFrom-Json)
  $cur = Json-Flat $fm
  foreach ($k in @($ref.Keys) + @($cur.Keys)) {
    if ($k -in 'FleaMarketLevel', 'EnableFleamarket', 'EnablePlayerOffers') { continue }
    $a = $ref[$k]; $b = $cur[$k]
    if (-not $a -or -not $b -or -not [string]::Equals($a.K, $b.K)) { return $false }
  }
  return $true
}
function Hideout-IsOnlyCatalogAtVanilla($h) {
  $mine = @{}; foreach ($s in $script:GroupSettings) { if ($s.Path -like 'Hideout.*') { $mine[$s.Path.Substring(8)] = $true } }
  foreach ($p in $h.PSObject.Properties) {
    if ($p.Name -eq 'EnableHideout') { continue }
    if (-not $mine[$p.Name]) { return $false }
    if ([Math]::Abs([double]$p.Value - 1) -gt 1e-6) { return $false }
  }
  return $true
}

# ---------------------------------------------------------------------
#  Ce qui a changé entre deux versions d'un fichier SVM (pour l'historique
#  et le tableau de bord). Renvoie une liste de textes courts sans accent.
# ---------------------------------------------------------------------
function Describe-SvmChange([string]$key, $old, $new, [string]$oldPreset = '', [string]$newPreset = '') {
  $out = New-Object System.Collections.ArrayList
  if ($key -like '*\Loader\loader.json') {
    $a = if ($old) { [string]$old.CurrentlySelectedPreset } else { '' }; $b = if ($new) { [string]$new.CurrentlySelectedPreset } else { '' }
    if ($a -ne $b) { [void]$out.Add("preset $a -> $b") }
    return , $out
  }
  $name = ($key -split '[\\/]')[-1] -replace '\.json$', ''
  if ($newPreset -and $name -ne $newPreset) { if ($null -ne $old -or $null -ne $new) { [void]$out.Add("preset $name modifie (pas celui utilise)") }; return , $out }
  # 1) réglages du catalogue, en valeurs effectives
  $va = Get-SettingsFrom $old; $vb = Get-SettingsFrom $new
  foreach ($s in $script:GroupSettings) {
    if ([Math]::Abs($va[$s.Id] - $vb[$s.Id]) -gt 1e-6) { [void]$out.Add("$($s.Git) $(Fmt-Setting $s $va[$s.Id] -Short) -> $(Fmt-Setting $s $vb[$s.Id] -Short)") }
  }
  # 2) le reste, valeur par valeur (Greed / réglages avancés)
  $covered = '^(Player\.(RaidMult\.|SkillProgMult$|WeaponSkillMult$|EnablePlayer$)|Fleamarket\.(FleaMarketLevel|EnableFleamarket|EnablePlayerOffers)$|Hideout\.(EnableHideout|HideoutConstMult|HideoutProdMult|ScavCaseTime|FuelConsumptionRate)$|PresetNotes$)'
  $raw = @(); $hidden = 0; $added = @()
  foreach ($d in (Json-Diff $old $new)) {
    if ($d.Path -match $covered) { continue }
    $parts = @($d.Path -split '\.'); $sec = $parts[0]
    $flag = "Enable$sec"
    if ($parts.Count -eq 2 -and $parts[1] -eq $flag) {
      if (-not $d.OldHas -and $d.New -ne $true) { continue }    # section ajoutée mais coupée : rien ne change
      $raw +=("section $sec " + $(if ($d.New -eq $true) { 'activee' } else { 'coupee' })); continue
    }
    $hasFlag = (Json-Has $old "$sec.$flag") -or (Json-Has $new "$sec.$flag")
    if ($hasFlag -and -not (Svm-SectionOn $old $sec) -and -not (Svm-SectionOn $new $sec)) { continue }  # section coupée : sans effet
    if (-not $d.OldHas -or -not $d.NewHas) {                          # valeur ajoutée/retirée (Greed écrit tout d'un coup)
      $hidden++
      if ($added.Count -lt 5) { $added += $(if ($d.NewHas) { "$($d.Path) = $(Json-Show $d.New)" } else { "$($d.Path) retire" }) }
      continue
    }
    $raw += "$($d.Path) $(Json-Show $d.Old) -> $(Json-Show $d.New)"
  }
  foreach ($r in $raw) { [void]$out.Add($r) }
  if ($hidden -and $hidden -le 4) { foreach ($a in $added) { [void]$out.Add($a) } }
  elseif ($hidden -and -not $out.Count) { [void]$out.Add("$hidden valeurs SVM ajoutees (Greed)") }
  return , $out
}
function Join-Changes($list, [int]$max = 4) {
  $l = @($list)
  if (-not $l.Count) { return '' }
  $t = ($l | Select-Object -First $max) -join ', '
  if ($l.Count -gt $max) { $t += " (+$($l.Count - $max))" }
  return $t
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
