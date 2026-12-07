# =====================================================================
#  SPT Coop - affichage : cadres, couleurs, badges, barres, listes
#  Balisage des couleurs dans le texte : ~Couleur~ ou ~Texte/Fond~
#  ex. "~Green~OK ~Gray~suite"   "~Black/Cyan~ 1 ~Gray~ Jouer"
# =====================================================================

$script:BoxW        = 72      # largeur interieure des cadres
$script:ScreenW     = 78      # largeur totale d'une ligne affichee
$script:LastScreen  = ''
$script:LinesNow    = 0
$script:LinesBefore = 0

function Ui-Init {
  try { $Host.UI.RawUI.WindowTitle = 'SPT Coop' } catch {}
  try {
    $raw = $Host.UI.RawUI
    if ($raw.BufferSize.Width -lt 82) { $raw.BufferSize = New-Object Management.Automation.Host.Size(82, [Math]::Max($raw.BufferSize.Height, 300)) }
    if ($raw.WindowSize.Width -lt 82 -or $raw.WindowSize.Height -lt 44) {
      $max = $raw.MaxPhysicalWindowSize
      $raw.WindowSize = New-Object Management.Automation.Host.Size([Math]::Min(82, $max.Width), [Math]::Min(46, $max.Height))
    }
  } catch {}
  Cursor-Off
}
function Cursor-Off { try { [Console]::CursorVisible = $false } catch {} }
function Cursor-On  { try { [Console]::CursorVisible = $true } catch {} }

# ---------- balisage ----------
$script:MarkRx = '~([A-Za-z]+(?:/[A-Za-z]+)?)~'
function Markup-Len([string]$m) { ([regex]::Replace($m, $script:MarkRx, '')).Length }
function Out-Markup([string]$m, [int]$max = 10000) {
  $parts = [regex]::Split($m, $script:MarkRx)
  $fg = 'Gray'; $bg = $null; $len = 0
  for ($i = 0; $i -lt $parts.Count; $i++) {
    if ($i % 2 -eq 1) { $c = $parts[$i] -split '/'; $fg = $c[0]; $bg = $(if ($c.Count -gt 1) { $c[1] } else { $null }); continue }
    $t = $parts[$i]; if (-not $t) { continue }
    if ($len + $t.Length -gt $max) { $t = $t.Substring(0, [Math]::Max(0, $max - $len - 1)) + [char]0x2026 }
    if ($bg) { Write-Host $t -ForegroundColor $fg -BackgroundColor $bg -NoNewline } else { Write-Host $t -ForegroundColor $fg -NoNewline }
    $len += $t.Length
    if ($len -ge $max) { break }
  }
  return $len
}

# ---------- ecran ----------
# Meme ecran que la fois precedente -> on redessine par-dessus (pas de clignotement)
function Screen-Begin([string]$name) {
  if ($script:LastScreen -eq $name) { try { [Console]::SetCursorPosition(0, 0) } catch { Clear-Host } }
  else { Clear-Host; $script:LinesBefore = 0 }
  $script:LastScreen = $name
  $script:LinesNow = 0
  Cursor-Off
}
function Screen-End {
  $blank = ' ' * $script:ScreenW
  for ($i = $script:LinesNow; $i -lt $script:LinesBefore; $i++) { Write-Host $blank }
  $script:LinesBefore = $script:LinesNow
}
function Screen-Reset { $script:LastScreen = '' }
function Ln-One([string]$m) {
  Write-Host '  ' -NoNewline
  $n = Out-Markup $m ($script:ScreenW - 2)
  Write-Host (' ' * [Math]::Max(0, $script:ScreenW - 2 - $n))
  $script:LinesNow++
}
# ligne de texte ; trop longue -> coupee entre deux mots (les couleurs suivent)
function Ln([string]$m = '') {
  $max = $script:ScreenW - 2
  if ((Markup-Len $m) -le $max) { Ln-One $m; return }
  $parts = [regex]::Split($m, $script:MarkRx)
  $line = ''; $len = 0; $color = ''
  for ($i = 0; $i -lt $parts.Count; $i++) {
    if ($i % 2 -eq 1) { $color = "~$($parts[$i])~"; $line += $color; continue }
    foreach ($w in [regex]::Split($parts[$i], '(?<= )')) {
      if (-not $w) { continue }
      if ($len -gt 0 -and $len + $w.TrimEnd().Length -gt $max) { Ln-One ($line -replace '\s+((~[A-Za-z/]+~)*)$', '$1'); $line = $color; $len = 0; $w = $w.TrimStart() }
      $line += $w; $len += $w.Length
    }
  }
  if ($len -gt 0) { Ln-One $line }
}

# ---------- cadres ----------
function Box-Top([string]$title = '', [string]$c = 'DarkCyan', [string]$right = '') {
  Write-Host '  ' -NoNewline
  Write-Host ([string][char]0x250C + [char]0x2500) -ForegroundColor $c -NoNewline
  $used = 1
  if ($title) { Write-Host " $title " -ForegroundColor White -NoNewline; $used += $title.Length + 2 }
  $rl = Markup-Len $right
  $fill = $script:BoxW - $used - $(if ($rl) { $rl + 3 } else { 0 })
  Write-Host ([string][char]0x2500 * [Math]::Max(1, $fill)) -ForegroundColor $c -NoNewline
  if ($rl) { Write-Host ' ' -NoNewline; Out-Markup $right | Out-Null; Write-Host (' ' + [char]0x2500) -ForegroundColor $c -NoNewline }
  Write-Host ([string][char]0x2510 + '    ') -ForegroundColor $c
  $script:LinesNow++
}
function Box-Ln([string]$m = '', [string]$c = 'DarkCyan') {
  Write-Host '  ' -NoNewline
  Write-Host ([string][char]0x2502 + ' ') -ForegroundColor $c -NoNewline
  $n = Out-Markup $m ($script:BoxW - 2)
  Write-Host (' ' * [Math]::Max(0, $script:BoxW - 1 - $n)) -NoNewline
  Write-Host ([string][char]0x2502 + '    ') -ForegroundColor $c
  $script:LinesNow++
}
function Box-Bot([string]$c = 'DarkCyan') {
  Write-Host '  ' -NoNewline
  Write-Host ([string][char]0x2514 + ([string][char]0x2500 * $script:BoxW) + [char]0x2518 + '    ') -ForegroundColor $c
  $script:LinesNow++
}

# ---------- petits elements ----------
function Badge([string]$t, [string]$fg = 'White', [string]$bg = 'DarkGreen') { "~$fg/$bg~ $t ~Gray~" }
function KeyCap([string]$k, [switch]$Off) { if ($Off) { "~Black/DarkGray~ $k ~Gray~" } else { "~Black/Cyan~ $k ~Gray~" } }
function Bar([double]$v, [double]$max, [int]$w = 18, [string]$c = 'Cyan') {
  $n = 0; if ($max -gt 0) { $n = [int][Math]::Round([Math]::Min(1, [Math]::Max(0, $v / $max)) * $w) }
  "~$c~" + ([string][char]0x2588 * $n) + '~DarkGray~' + ([string][char]0x2591 * ($w - $n)) + '~Gray~'
}
function Pad([string]$t, [int]$w) { if ($t.Length -ge $w) { $t.Substring(0, $w) } else { $t.PadRight($w) } }
$script:Ok   = [string][char]0x221A     # coche
$script:Dot  = [string][char]0x2022
$script:Arr  = [string][char]0x25BA
$script:Off  = [string][char]0x25CB

function Logo([string]$sub, [string]$who) {
  $F = [char]0x2588; $U = [char]0x2580; $L = [char]0x2584
  $r1 = 'FUU FUF UFU   FUU FUF FUF FUF'.Replace('F', $F).Replace('U', $U).Replace('L', $L)
  $r2 = 'LLF FUU  F    FLL FLF FLF FUU'.Replace('F', $F).Replace('U', $U).Replace('L', $L)
  $dc = 'DarkCyan'
  Write-Host '  ' -NoNewline; Write-Host ([string][char]0x2554 + ([string][char]0x2550 * $script:BoxW) + [char]0x2557 + '    ') -ForegroundColor $dc
  foreach ($row in @(@($r1, $who), @($r2, $sub))) {
    Write-Host '  ' -NoNewline; Write-Host ([string][char]0x2551 + '  ') -ForegroundColor $dc -NoNewline
    Write-Host $row[0] -ForegroundColor Cyan -NoNewline
    $right = $row[1]; $rl = Markup-Len $right
    Write-Host (' ' * [Math]::Max(1, $script:BoxW - 2 - $row[0].Length - $rl - 2)) -NoNewline
    Out-Markup $right | Out-Null
    Write-Host '  ' -NoNewline; Write-Host ([string][char]0x2551 + '    ') -ForegroundColor $dc
  }
  Write-Host '  ' -NoNewline; Write-Host ([string][char]0x255A + ([string][char]0x2550 * $script:BoxW) + [char]0x255D + '    ') -ForegroundColor $dc
  $script:LinesNow += 4
}

# ---------- saisie ----------
# Renvoie la touche : 'UP','DOWN','ENTER','ESC','LEFT','RIGHT', une lettre/chiffre en majuscule, ou $null (delai)
function Read-Key([int]$seconds = 0) {
  $end = if ($seconds -gt 0) { (Get-Date).AddSeconds($seconds) } else { [datetime]::MaxValue }
  while ((Get-Date) -lt $end) {
    $avail = $false
    try { $avail = [Console]::KeyAvailable } catch { $s = ([string](Read-Host ' ')).Trim().ToUpper(); if (@('ESC','UP','DOWN','LEFT','RIGHT','ENTER','PGUP','PGDN') -contains $s) { return $s }; if ($s) { return $s.Substring(0, 1) } else { return 'ENTER' } }
    if ($avail) {
      $k = [Console]::ReadKey($true)
      switch ($k.Key) {
        'UpArrow'    { return 'UP' }
        'DownArrow'  { return 'DOWN' }
        'LeftArrow'  { return 'LEFT' }
        'RightArrow' { return 'RIGHT' }
        'PageUp'     { return 'PGUP' }
        'PageDown'   { return 'PGDN' }
        'Enter'      { return 'ENTER' }
        'Escape'     { return 'ESC' }
        'Backspace'  { return 'ESC' }
      }
      $ch = $k.KeyChar.ToString().ToUpper()
      if ($ch.Trim()) { return $ch }
    }
    Start-Sleep -Milliseconds 80
  }
  return $null
}
function Read-Line([string]$prompt) {
  Cursor-On
  Write-Host ''
  $r = Read-Host "  $prompt"
  Cursor-Off
  Screen-Reset
  return $r
}
function Pause-Key([string]$t) {
  Write-Host ''
  Out-Markup "  ~DarkGray~$t" | Out-Null
  Write-Host ''
  Read-Key | Out-Null
  Screen-Reset
}

# ---------- liste navigable (fleches + Entree, ou chiffre direct) ----------
# $Render : { param($item, $index, $selected) -> texte balise }
# $Head   : { } dessine le haut de l'ecran
# $Keys   : touches d'action en plus (ex. 'R','N') -> renvoyees telles quelles
# Renvoie @{ Key = 'ENTER'|'ESC'|<touche> ; Index = n }
function Show-List {
  param([string]$Name, [scriptblock]$Head, [string]$Title, [object[]]$Items, [scriptblock]$Render,
        [string[]]$Footer = @(), [string[]]$Keys = @(), [int]$Start = 0, [int]$Visible = 12, [string]$Empty = '')
  $sel = [Math]::Min([Math]::Max(0, $Start), [Math]::Max(0, $Items.Count - 1)); $top = 0
  while ($true) {
    if ($sel -lt $top) { $top = $sel }
    if ($sel -ge $top + $Visible) { $top = $sel - $Visible + 1 }
    Screen-Begin $Name
    if ($Head) { & $Head }
    $right = if ($Items.Count -gt $Visible) { "~DarkGray~$($top + 1)-$([Math]::Min($Items.Count, $top + $Visible))/$($Items.Count)" } else { '' }
    Box-Top $Title 'DarkCyan' $right
    if ($Items.Count -eq 0) { Box-Ln "~DarkGray~$Empty" }
    for ($i = $top; $i -lt [Math]::Min($Items.Count, $top + $Visible); $i++) {
      $isSel = ($i -eq $sel)
      $num = if ($i -lt 9) { [string]($i + 1) } elseif ($i -eq 9) { '0' } else { ' ' }
      $pre = if ($isSel) { "~Black/Cyan~$([char]0x25BA)$num ~Gray~ " } else { "~DarkGray~ $num  ~Gray~" }
      Box-Ln ($pre + (& $Render $Items[$i] $i $isSel))
    }
    Box-Bot
    foreach ($f in $Footer) { Ln $f }
    Screen-End
    $k = Read-Key
    switch -Regex ($k) {
      '^UP$'    { if ($sel -gt 0) { $sel-- }; continue }
      '^DOWN$'  { if ($sel -lt $Items.Count - 1) { $sel++ }; continue }
      '^PGUP$'  { $sel = [Math]::Max(0, $sel - $Visible); continue }
      '^PGDN$'  { $sel = [Math]::Min($Items.Count - 1, $sel + $Visible); continue }
      '^ENTER$' { if ($Items.Count -gt 0) { return @{ Key = 'ENTER'; Index = $sel } }; continue }
      '^ESC$'   { return @{ Key = 'ESC'; Index = $sel } }
      '^[0-9]$' {
        $n = if ($k -eq '0') { 9 } else { [int]$k - 1 }
        if ($n -lt $Items.Count) { return @{ Key = 'ENTER'; Index = $n } }
        continue
      }
      default   { if ($Keys -contains $k) { return @{ Key = $k; Index = $sel } } }
    }
  }
}

# ---------- animation d'attente ----------
$script:SpinI = 0
function Spin { $f = @('|', '/', '-', '\'); $script:SpinI = ($script:SpinI + 1) % 4; $f[$script:SpinI] }

# ---------- langue (chaque joueur choisit la sienne : config.json -> Lang) ----------
$script:Lang = 'fr'
function T([string]$fr, [string]$en) { if ($script:Lang -eq 'en') { $en } else { $fr } }
function Ago($dt) {
  if (-not $dt) { return (T 'jamais' 'never') }
  $m = [int][Math]::Floor(((Get-Date) - $dt).TotalMinutes)
  if ($m -lt 1)    { return (T "à l'instant" 'just now') }
  if ($m -lt 60)   { return ((T 'il y a {0} min' '{0} min ago') -f $m) }
  if ($m -lt 1440) { return ((T 'il y a {0} h' '{0} h ago') -f [int][Math]::Floor($m / 60)) }
  return ((T 'il y a {0} j' '{0} d ago') -f [int][Math]::Floor($m / 1440))
}
function Fmt-Num($x) { ([string]([int64]$x)) -replace '(?<=\d)(?=(\d{3})+$)', ' ' }
function Fmt-Big($x) {
  $x = [double]$x
  if ($x -ge 1e6) { return ('{0:0.#}M' -f ($x / 1e6)).Replace(',', '.') }
  if ($x -ge 1e3) { return ('{0:0}k' -f ($x / 1e3)) }
  return [string][int]$x
}
function Fmt-Mult([double]$v) { 'x' + ([string]([Math]::Round($v, 2))).Replace(',', '.') }

# ---------- ecrans simples ----------
function Page([string]$title, [string]$name = '') {
  if (-not $name) { $name = $title }
  Screen-Begin $name
  Logo (T 'sauvegarde partagée' 'shared save') "~DarkGray~$(T 'joueur' 'player') ~White~$script:Me"
  Ln
  Ln "~Cyan~$([char]0x25A0) ~White~$title"
  Ln
}
function Say([string]$m) { Ln $m }
function Ask-YesNo([string]$q) {
  Ln
  Ln "$q   $(KeyCap (T 'O' 'Y')) $(T 'oui' 'yes')   $(KeyCap 'N') $(T 'non' 'no')"
  Screen-End
  while ($true) {
    $k = Read-Key
    if ($k -eq 'O' -or $k -eq 'Y' -or $k -eq 'ENTER') { Screen-Reset; return $true }
    if ($k -eq 'N' -or $k -eq 'ESC') { Screen-Reset; return $false }
  }
}
function Done-Key([string]$t = '') {
  if (-not $t) { $t = T 'une touche pour continuer' 'press any key' }
  Ln
  Ln "~DarkGray~$t"
  Screen-End
  Read-Key | Out-Null
  Screen-Reset
}
