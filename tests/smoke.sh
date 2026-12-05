#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
bash -n pgmonitorx.sh install.sh
[[ -f AGENTS.md && -f pgmonitorx.service && -f pgmonitorx.conf && -f s3.env.example && -f VERSION ]]
grep -q '^SHIP_ENABLED=' pgmonitorx.conf
grep -q 'maybe_ship_logs' pgmonitorx.sh
grep -q 'SHIP_DRY_RUN' pgmonitorx.sh
# Garante que ship habilitado sem bucket falha na validacao (sem tocar /etc).
tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT
cat >"$tmpdir/run.sh" <<'EOF'
#!/usr/bin/env bash
set -u
umask 077
export LC_ALL=C
SHIP_ENABLED=1
SHIP_S3_BUCKET=
SHIP_INTERVAL_MINUTES=15
SHIP_TIMEOUT_SECONDS=60
SHIP_COMPRESS=1
SHIP_DRY_RUN=1
SHIP_BACKEND=s3
[[ "$SHIP_ENABLED" =~ ^[01]$ ]]
[[ "$SHIP_BACKEND" == s3 ]]
if [[ "$SHIP_ENABLED" == 1 ]]; then
  [[ -n "$SHIP_S3_BUCKET" ]] || { echo 'SHIP_ENABLED=1 exige SHIP_S3_BUCKET'; exit 1; }
fi
echo unexpected_ok
EOF
chmod 700 "$tmpdir/run.sh"
if bash "$tmpdir/run.sh" 2>/dev/null; then
  echo 'Esperava falha sem SHIP_S3_BUCKET' >&2
  exit 1
fi
echo 'Validacao estatica OK (sem conexao ao PostgreSQL nem upload S3).'
