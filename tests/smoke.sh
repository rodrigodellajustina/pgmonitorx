#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
bash -n pgmonitorx.sh install.sh
[[ -f AGENTS.md && -f pgmonitorx.service && -f pgmonitorx.conf ]]
echo 'Validacao estatica OK (sem conexao ao PostgreSQL).'
