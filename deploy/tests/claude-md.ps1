# Verifica CLAUDE.md (e .claude/rules/*.md, se existirem):
# - CLAUDE.md existe, tem no maximo 250 linhas e todas as secoes obrigatorias;
# - nenhum arquivo contem travessao (U+2014);
# - todo caminho entre crases no formato pasta/arquivo existe a partir da raiz.
#   Regex do caminho: ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)+/?$
#   Fica de fora (de proposito): texto com espaco, *, <, >, $, :, ou iniciado por /
#   (rotas HTTP, globs, placeholders e comandos).
# - titulos de secao sao procurados fora de blocos de codigo (``` ... ```).
# Uso, na raiz do repositorio: pwsh -File deploy/tests/claude-md.ps1 [-Path copia/de/CLAUDE.md]
param([string]$Path)
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$main = if ($Path) { (Resolve-Path $Path).Path } else { Join-Path $root 'CLAUDE.md' }
if (-not (Test-Path $main)) { Write-Host 'FAIL CLAUDE.md ausente'; exit 1 }

$files = @($main)
$rulesDir = Join-Path $root '.claude\rules'
if (Test-Path $rulesDir) { $files += (Get-ChildItem $rulesDir -Filter *.md).FullName }

$fail = 0
$emDash = [string][char]0x2014
$pathRe = '^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)+/?$'

foreach ($f in $files) {
  $rel = $f.StartsWith($root) ? $f.Substring($root.Length + 1) : $f
  $text = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8)
  if ($text.Contains($emDash)) { Write-Host "FAIL $rel contem travessao"; $fail = 1 }
  $seen = @{}
  foreach ($m in [regex]::Matches($text, '`([^`\r\n]+)`')) {
    $p = $m.Groups[1].Value
    if ($p -notmatch $pathRe -or $seen.ContainsKey($p)) { continue }
    $seen[$p] = 1
    if (Test-Path -LiteralPath (Join-Path $root $p)) { continue }
    Write-Host "FAIL $rel cita caminho inexistente: $p"; $fail = 1
  }
  Write-Host "OK   $rel ($($seen.Count) caminhos conferidos)"
}

$mainText = [IO.File]::ReadAllText($main, [Text.Encoding]::UTF8)
$lines = ($mainText -split "`n").Count
# Remove blocos de codigo: comentario de shell como "# Producao" nao conta como titulo.
$prose = [regex]::Replace($mainText, '(?ms)^```.*?^```[^\r\n]*', '')
if ($lines -gt 250) { Write-Host "FAIL CLAUDE.md tem $lines linhas (maximo 250)"; $fail = 1 }

# Titulos com acento montados por codigo para o script ficar ASCII.
$a = [char]0xE3; $c = [char]0xE7; $o = [char]0xF3
$sections = "Vis${a}o geral", "Mapa do reposit${o}rio", 'Fluxo de dados', 'Comandos',
  "Regras obrigat${o}rias", "Diretrizes de evolu${c}${a}o", "Produ${c}${a}o"
foreach ($s in $sections) {
  if ($prose -match "(?m)^#{1,3}\s+$([regex]::Escape($s))") { Write-Host "OK   secao $s" }
  else { Write-Host "FAIL falta secao: $s"; $fail = 1 }
}

if ($fail -eq 0) { Write-Host 'PASS' }
exit $fail
