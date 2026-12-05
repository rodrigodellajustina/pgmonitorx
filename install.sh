#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ $EUID == 0 ]] || { echo 'Execute com sudo'; exit 1; }
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
for c in psql pg_isready flock timeout systemctl journalctl vmstat; do
 command -v "$c" >/dev/null || { echo "Dependencia ausente: $c. Consulte README.md"; exit 1; }
done
bash -n pgmonitorx.sh
install -d -m 700 /opt/pgmonitorx /etc/pgmonitorx /var/log/pgmonitorx
if [[ ! pgmonitorx.sh -ef /opt/pgmonitorx/pgmonitorx.sh ]]; then
 install -m 700 pgmonitorx.sh /opt/pgmonitorx/pgmonitorx.sh
else
 chmod 700 pgmonitorx.sh
fi
install -m 644 pgmonitorx.service /etc/systemd/system/pgmonitorx.service
if [[ ! -e /etc/pgmonitorx/pgmonitorx.conf ]]; then
 install -m 600 pgmonitorx.conf /etc/pgmonitorx/pgmonitorx.conf
fi
if [[ ! -e /etc/pgmonitorx/pgpass ]]; then
 if [[ -f /root/.pgpass ]]; then
  install -m 600 /root/.pgpass /etc/pgmonitorx/pgpass
 else
  install -m 600 /dev/null /etc/pgmonitorx/pgpass
 fi
fi
if [[ -f s3.env.example ]]; then
 install -m 600 s3.env.example /etc/pgmonitorx/s3.env.example
fi
if [[ ! -e /etc/pgmonitorx/s3.env ]]; then
 install -m 600 /dev/null /etc/pgmonitorx/s3.env
fi
systemctl daemon-reload
echo 'Instalado. Revise /etc/pgmonitorx/pgmonitorx.conf e pgpass.'
echo 'Ship S3: preencha /etc/pgmonitorx/s3.env (veja s3.env.example) e SHIP_* no conf se desejar.'
echo 'Pare apenas o monitor antigo, teste --once e habilite pgmonitorx conforme README.md.'
