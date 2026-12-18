# Verifica deploy/README.md: sem travessao e com os termos obrigatorios.
# Uso: powershell -File deploy/tests/readme.ps1
$path = Join-Path $PSScriptRoot '..\README.md'
if (-not (Test-Path $path)) { Write-Host 'FAIL README.md ausente'; exit 1 }
$text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
$required = '.listmonk-offsite', 'APP_HOST_PORT', 'smtp.gmail.com', '"ttl": "0"', '250', '24h',
  'tag:listmonk', '--no-build', 'allowlist.sh', 'pg_restore', 'vmIdleTimeout', 'Validade dos links', 'Assinar links externos',
  'ts_authkey` precisa existir antes do primeiro', 'touch "$BACKUP_HOST_DIR/.listmonk-offsite"', '225',
  'app.enable_public_subscription_page', 'http://caddy:8080', 'grep ERRO'
$fail = 0
if ($text.Contains([string][char]0x2014)) { Write-Host 'FAIL contem travessao'; $fail = 1 }
foreach ($r in $required) {
  if ($text.Contains($r)) { Write-Host "OK   $r" } else { Write-Host "FAIL falta: $r"; $fail = 1 }
}
if ($fail -eq 0) { Write-Host 'PASS' }
exit $fail
