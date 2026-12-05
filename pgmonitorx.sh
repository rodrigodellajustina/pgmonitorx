#!/usr/bin/env bash
# pgmonitorx 1.2 - Debian/Linux e PostgreSQL 17; auto-resolver opt-in; ship S3 opcional
set -u
umask 077
export LC_ALL=C
# Configuracao usada tambem na execucao manual.
if [[ -r /etc/pgmonitorx/pgmonitorx.conf ]]; then
  set -a
  # shellcheck disable=SC1091
  source /etc/pgmonitorx/pgmonitorx.conf
  set +a
fi
PG_SERVICE="${PG_SERVICE:-postgresql@17-main.service}"
export PGPASSFILE="${PGPASSFILE:-/etc/pgmonitorx/pgpass}"
export PGHOST="${PGHOST:-127.0.0.1}" PGPORT="${PGPORT:-8745}" PGDATABASE="${PGDATABASE:-ssplus}" PGUSER="${PGUSER:-postgres}" PGCONNECT_TIMEOUT=5
INTERVAL="${INTERVAL:-60}"
LOG_DIR="${LOG_DIR:-/var/log/pgmonitorx}"
RETENTION="${RETENTION:-30}"
LOG_QUERIES="${LOG_QUERIES:-0}"
LOG_LOCK_QUERIES="${LOG_LOCK_QUERIES:-1}"
MEMORY_TOP="${MEMORY_TOP:-20}"
AUTO_TERMINATE_LOCKS="${AUTO_TERMINATE_LOCKS:-0}"
LOCK_MIN_WAITERS="${LOCK_MIN_WAITERS:-3}"
LOCK_MIN_MINUTES="${LOCK_MIN_MINUTES:-5}"
LOCK_BLOCKER_USER="${LOCK_BLOCKER_USER:-ssplus}"
LOCK_ALLOW_ACTIVE="${LOCK_ALLOW_ACTIVE:-0}"
SHIP_ENABLED="${SHIP_ENABLED:-0}"
SHIP_INTERVAL_MINUTES="${SHIP_INTERVAL_MINUTES:-15}"
SHIP_BACKEND="${SHIP_BACKEND:-s3}"
SHIP_S3_BUCKET="${SHIP_S3_BUCKET:-}"
SHIP_S3_PREFIX="${SHIP_S3_PREFIX:-pgmonitorx/}"
SHIP_S3_REGION="${SHIP_S3_REGION:-us-east-1}"
SHIP_S3_ENDPOINT="${SHIP_S3_ENDPOINT:-}"
SHIP_S3_CREDENTIALS="${SHIP_S3_CREDENTIALS:-/etc/pgmonitorx/s3.env}"
SHIP_TIMEOUT_SECONDS="${SHIP_TIMEOUT_SECONDS:-60}"
SHIP_COMPRESS="${SHIP_COMPRESS:-1}"
SHIP_DRY_RUN="${SHIP_DRY_RUN:-0}"
[[ "$AUTO_TERMINATE_LOCKS" =~ ^[01]$ && "$LOCK_ALLOW_ACTIVE" =~ ^[01]$ && "$LOCK_MIN_WAITERS" =~ ^[1-9][0-9]{0,3}$ && "$LOCK_MIN_MINUTES" =~ ^[1-9][0-9]{0,3}$ && -n "$LOCK_BLOCKER_USER" ]] || { echo 'Configuracao do auto-resolver invalida'; exit 1; }
[[ "$SHIP_ENABLED" =~ ^[01]$ && "$SHIP_COMPRESS" =~ ^[01]$ && "$SHIP_DRY_RUN" =~ ^[01]$ ]] || { echo 'SHIP_ENABLED, SHIP_COMPRESS e SHIP_DRY_RUN devem ser 0 ou 1'; exit 1; }
[[ "$SHIP_INTERVAL_MINUTES" =~ ^[1-9][0-9]{0,4}$ && "$SHIP_TIMEOUT_SECONDS" =~ ^[1-9][0-9]{0,3}$ ]] || { echo 'SHIP_INTERVAL_MINUTES e SHIP_TIMEOUT_SECONDS devem ser inteiros positivos'; exit 1; }
[[ "$SHIP_BACKEND" == s3 ]] || { echo 'SHIP_BACKEND suportado: s3'; exit 1; }
if [[ "$SHIP_ENABLED" == 1 ]]; then
  [[ -n "$SHIP_S3_BUCKET" ]] || { echo 'SHIP_ENABLED=1 exige SHIP_S3_BUCKET'; exit 1; }
fi

[[ "$INTERVAL" =~ ^[1-9][0-9]*$ && "$RETENTION" =~ ^[1-9][0-9]*$ && "$MEMORY_TOP" =~ ^[1-9][0-9]*$ ]] || { echo 'INTERVAL, RETENTION e MEMORY_TOP devem ser inteiros positivos'; exit 1; }
mkdir -p "$LOG_DIR" || exit 1
chmod 700 "$LOG_DIR" || exit 1
exec 9>"$LOG_DIR/.lock" || exit 1
flock -n 9 || { echo 'Monitor ja esta em execucao'; exit 1; }
trap 'exit 0' TERM INT
export PGAPPNAME=pgmonitorx
export PGOPTIONS='-c statement_timeout=5000 -c lock_timeout=1000 -c default_transaction_read_only=on'
SHIP_STATE="$LOG_DIR/.ship_state"
section() { printf '\n--- %s ---\n' "$1"; }
sql() { timeout -k 2s 12s psql -X -w -P pager=off -v ON_ERROR_STOP=1 -c "$1" 2>&1 || echo '[Consulta indisponivel ou timeout]'; }
sql_expanded() { timeout -k 2s 12s psql -X -w -x -P pager=off -v ON_ERROR_STOP=1 -c "$1" 2>&1 || echo '[Consulta indisponivel ou timeout]'; }
ship_log() {
  local msg="$1" actions
  actions="$LOG_DIR/actions-$(date +%F).log"
  printf '%s SHIP %s\n' "$(date -Is)" "$msg" | tee -a "$actions" >/dev/null
  printf '%s SHIP %s\n' "$(date -Is)" "$msg"
}
# Envio opcional para S3. Nunca interrompe a coleta; --once sempre tenta se habilitado.
maybe_ship_logs() {
  local force="${1:-0}" now last_ship due_epoch src_log host stamp key tmp_payload ext aws_args rc size
  [[ "$SHIP_ENABLED" == 1 ]] || return 0
  now=$(date +%s)
  last_ship=0
  if [[ -r "$SHIP_STATE" ]]; then
    read -r last_ship <"$SHIP_STATE" || last_ship=0
    [[ "$last_ship" =~ ^[0-9]+$ ]] || last_ship=0
  fi
  due_epoch=$((last_ship + SHIP_INTERVAL_MINUTES * 60))
  if [[ "$force" != 1 && "$now" -lt "$due_epoch" ]]; then
    return 0
  fi
  src_log="$LOG_DIR/snapshot-$(date +%F).log"
  # Marca tentativa (sucesso ou falha) para respeitar o intervalo e evitar spam.
  mark_ship_attempt() { printf '%s\n' "$now" >"$SHIP_STATE" || true; }
  if [[ ! -s "$src_log" ]]; then
    ship_log "SKIP motivo=arquivo_vazio path=$src_log"
    mark_ship_attempt
    return 0
  fi
  host=$(hostname -s 2>/dev/null || hostname)
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  # Normaliza prefixo com barra final unica.
  local prefix="$SHIP_S3_PREFIX"
  [[ "$prefix" == */ ]] || prefix="${prefix}/"
  [[ "$prefix" == /* ]] && prefix="${prefix#/}"
  ext=log
  tmp_payload=""
  if [[ "$SHIP_COMPRESS" == 1 ]]; then
    if ! command -v gzip >/dev/null; then
      ship_log "ERROR motivo=gzip_ausente"
      mark_ship_attempt
      return 0
    fi
    tmp_payload=$(mktemp "$LOG_DIR/.ship.XXXXXX") || {
      ship_log "ERROR motivo=mktemp"
      mark_ship_attempt
      return 0
    }
    if ! gzip -c -- "$src_log" >"$tmp_payload"; then
      rm -f -- "$tmp_payload"
      ship_log "ERROR motivo=compressao"
      mark_ship_attempt
      return 0
    fi
    ext=log.gz
  else
    tmp_payload=$src_log
  fi
  size=$(wc -c <"$tmp_payload" | tr -d ' ')
  key="${prefix}${host}/$(date +%Y/%m/%d)/snapshot-${host}-${stamp}.${ext}"
  if [[ "$SHIP_DRY_RUN" == 1 ]]; then
    ship_log "DRY_RUN backend=s3 bucket=$SHIP_S3_BUCKET key=s3://${SHIP_S3_BUCKET}/${key} bytes=$size region=$SHIP_S3_REGION endpoint=${SHIP_S3_ENDPOINT:-aws}"
    [[ "$SHIP_COMPRESS" == 1 ]] && rm -f -- "$tmp_payload"
    mark_ship_attempt
    return 0
  fi
  if ! command -v aws >/dev/null; then
    [[ "$SHIP_COMPRESS" == 1 ]] && rm -f -- "$tmp_payload"
    ship_log "ERROR motivo=aws_cli_ausente"
    mark_ship_attempt
    return 0
  fi
  if [[ -r "$SHIP_S3_CREDENTIALS" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$SHIP_S3_CREDENTIALS"
    set +a
  elif [[ -z "${AWS_ACCESS_KEY_ID:-}" && -z "${AWS_ROLE_ARN:-}" && -z "${AWS_CONTAINER_CREDENTIALS_RELATIVE_URI:-}" && -z "${AWS_WEB_IDENTITY_TOKEN_FILE:-}" ]]; then
    # Sem arquivo e sem credencial de instancia/role tipica: aviso, ainda tenta (IAM role EC2).
    ship_log "WARN motivo=credenciais_arquivo_ausente path=$SHIP_S3_CREDENTIALS (tentando IAM/ambiente)"
  fi
  aws_args=(s3 cp --only-show-errors --region "$SHIP_S3_REGION")
  if [[ -n "$SHIP_S3_ENDPOINT" ]]; then
    aws_args+=(--endpoint-url "$SHIP_S3_ENDPOINT")
  fi
  ship_log "ATTEMPT backend=s3 bucket=$SHIP_S3_BUCKET key=$key bytes=$size"
  if timeout -k 5s "${SHIP_TIMEOUT_SECONDS}s" aws "${aws_args[@]}" -- "$tmp_payload" "s3://${SHIP_S3_BUCKET}/${key}"; then
    ship_log "OK backend=s3 bucket=$SHIP_S3_BUCKET key=$key bytes=$size"
    rc=0
  else
    rc=$?
    ship_log "ERROR motivo=upload_falhou rc=$rc bucket=$SHIP_S3_BUCKET key=$key"
  fi
  mark_ship_attempt
  [[ "$SHIP_COMPRESS" == 1 ]] && rm -f -- "$tmp_payload"
  return 0
}
locks() {
  local blocked_sql="a.query" blocker_sql="b.query"
  if [[ "$LOG_LOCK_QUERIES" != 1 ]]; then blocked_sql="'[oculto]'::text"; blocker_sql="'[oculto]'::text"; fi
  sql_expanded "WITH waiting AS MATERIALIZED (
    SELECT a.*, pg_blocking_pids(a.pid) AS blockers
    FROM pg_stat_activity a
    WHERE a.wait_event_type='Lock'
      AND a.pid<>pg_backend_pid()
  ) SELECT a.pid AS pid_bloqueado, p.pid AS pid_bloqueador,
    a.datname AS banco_bloqueado, a.usename AS usuario_bloqueado, a.client_addr AS ip_bloqueado,
    a.application_name AS app_bloqueada,
    b.usename AS usuario_bloqueador, b.client_addr AS ip_bloqueador,
    b.application_name AS app_bloqueadora,
    date_trunc('second',clock_timestamp()-a.query_start) AS tempo_execucao,
    date_trunc('second',clock_timestamp()-l.waitstart) AS tempo_lock,
    date_trunc('second',clock_timestamp()-b.xact_start) AS tempo_transacao_bloqueadora,
    date_trunc('second',clock_timestamp()-b.state_change) AS tempo_estado_bloqueador,
    a.wait_event AS tipo_lock, l.locktype, l.mode AS modo_solicitado,
    CASE WHEN l.database IN (0,(SELECT oid FROM pg_database WHERE datname=current_database())) THEN l.relation::regclass::text ELSE l.relation::text END AS relacao,
    CASE WHEN p.pid=0 THEN 'prepared transaction' ELSE b.state END AS estado_bloqueador,
    $blocked_sql AS query_bloqueada, $blocker_sql AS query_bloqueadora
  FROM waiting a CROSS JOIN LATERAL (SELECT DISTINCT unnest(a.blockers) AS pid) p
  LEFT JOIN pg_stat_activity b ON b.pid=p.pid
  LEFT JOIN LATERAL (SELECT waitstart,locktype,mode,database,relation FROM pg_locks WHERE pid=a.pid AND NOT granted ORDER BY waitstart NULLS LAST LIMIT 1) l ON true
  ORDER BY tempo_lock DESC NULLS LAST, a.pid,p.pid;"
}
# Cada consulta usa uma nova conexao/visao das estatisticas. Nunca atua em --once.
resolver_sql() {
  local mode="$1" target_pid="${2:-0}" target_start="${3:-}"
  local tail_sql
  if [[ "$mode" == action ]]; then
    tail_sql="SELECT pid, waiters, oldest_wait, pg_terminate_backend(pid, 1000) AS terminated FROM eligible WHERE pid = :'target_pid'::integer AND backend_start = :'target_start'::timestamptz;"
  else
    tail_sql="SELECT pid, backend_start, waiters, oldest_wait, state FROM eligible ORDER BY waiters DESC, oldest_wait DESC, pid LIMIT 1;"
  fi
  timeout -k 2s 12s psql -X -w -A -t -F '|' -P pager=off -v ON_ERROR_STOP=1 \
    -v min_waiters="$LOCK_MIN_WAITERS" -v min_minutes="$LOCK_MIN_MINUTES" \
    -v blocker_user="$LOCK_BLOCKER_USER" -v allow_active="$LOCK_ALLOW_ACTIVE" \
    -v target_pid="$target_pid" -v target_start="$target_start" <<SQL
WITH long_waits AS MATERIALIZED (
  SELECT l.pid, min(l.waitstart) AS waitstart
  FROM pg_locks l JOIN pg_stat_activity a ON a.pid=l.pid
  WHERE NOT l.granted AND l.waitstart IS NOT NULL
    AND a.datname=current_database() AND a.backend_type='client backend'
    AND a.wait_event_type='Lock' AND a.pid<>pg_backend_pid()
  GROUP BY l.pid
  HAVING min(l.waitstart) <= statement_timestamp() - make_interval(mins => :'min_minutes'::integer)
), edges AS MATERIALIZED (
  SELECT w.pid AS waiter, w.waitstart, x.pid AS blocker
  FROM long_waits w CROSS JOIN LATERAL (SELECT DISTINCT unnest(pg_blocking_pids(w.pid)) AS pid) x
  WHERE x.pid>0 AND x.pid<>w.pid
), counts AS (
  SELECT blocker, count(DISTINCT waiter) AS waiters,
         statement_timestamp()-min(waitstart) AS oldest_wait
  FROM edges GROUP BY blocker HAVING count(DISTINCT waiter)>=:'min_waiters'::integer
), eligible AS MATERIALIZED (
  SELECT b.pid,b.backend_start,b.state,c.waiters,c.oldest_wait
  FROM counts c JOIN pg_stat_activity b ON b.pid=c.blocker
  JOIN pg_roles r ON r.rolname=b.usename
  WHERE b.datname=current_database() AND b.backend_type='client backend'
    AND b.pid<>pg_backend_pid() AND b.usename=:'blocker_user'
    AND NOT r.rolsuper AND NOT r.rolreplication
    AND NOT pg_is_in_recovery()
    AND b.xact_start IS NOT NULL
    AND (b.state IN ('idle in transaction','idle in transaction (aborted)')
      OR (:'allow_active'='1' AND b.state='active'))
    AND cardinality(pg_blocking_pids(b.pid))=0
)
$tail_sql
SQL
}
resolve_locks() {
  local candidate pid started waiters oldest state result
  printf 'Auto-resolver: enabled=%s min_waiters=%s min_minutes=%s user=%s allow_active=%s\n' "$AUTO_TERMINATE_LOCKS" "$LOCK_MIN_WAITERS" "$LOCK_MIN_MINUTES" "$LOCK_BLOCKER_USER" "$LOCK_ALLOW_ACTIVE"
  if ! candidate=$(resolver_sql preview); then echo 'AUTO_LOCK_ERROR: falha na consulta; nenhuma acao'; return; fi
  if [[ -z "$candidate" ]]; then echo 'Nenhum bloqueador elegivel'; return; fi
  IFS='|' read -r pid started waiters oldest state <<< "$candidate"
  printf '%s AUTO_LOCK_CANDIDATE pid=%s backend_start=%s waiters=%s oldest_wait=%s state=%s\n' "$(date -Is)" "$pid" "$started" "$waiters" "$oldest" "$state"
  if [[ "$AUTO_TERMINATE_LOCKS" != 1 || "${1:-}" == --once ]]; then echo 'AUTO_LOCK_DRY_RUN: nenhuma sessao encerrada'; return; fi
  [[ "$pid" =~ ^[1-9][0-9]*$ && -n "$started" ]] || { echo 'AUTO_LOCK_ERROR: candidato invalido'; return; }
  printf '%s AUTO_LOCK_ATTEMPT pid=%s backend_start=%s\n' "$(date -Is)" "$pid" "$started"
  if result=$(resolver_sql action "$pid" "$started"); then
    if [[ -n "$result" ]]; then printf '%s AUTO_LOCK_RESULT pid|waiters|oldest_wait|terminated=%s\n' "$(date -Is)" "$result"
    else echo 'AUTO_LOCK_SKIP: criterio deixou de ser atendido'; fi
  else echo 'AUTO_LOCK_ERROR: falha ou timeout; resultado da tentativa deve ser verificado'; fi
}
private_memory() {
  # Uma leitura por processo; limite de tempo externo evita atrasar a coleta.
  timeout -k 1s 15s bash -c '
    for pid in $(pgrep -x postgres); do
      f=/proc/$pid/smaps_rollup
      [[ -r "$f" ]] || continue
      awk -v pid="$pid" '\''/^Rss:/{r=$2} /^Pss:/{p=$2; ok=1} /^Private_Clean:|^Private_Dirty:|^Private_Hugetlb:/{u+=$2} /^Swap:/{s=$2} END {if(ok) printf "%s %.2f %.2f %.2f %.2f\n",pid,u/1024,p/1024,r/1024,s/1024}'\'' "$f" 2>/dev/null
    done' | awk -v n="$MEMORY_TOP" '
      {print; count++; u+=$2; p+=$3; s+=$5}
      END {printf "TOTAL_AMOSTRADO processos=%d privada_MiB=%.2f pss_MiB=%.2f swap_MiB=%.2f\n",count,u,p,s > "/dev/stderr"}' | sort -k2,2nr | head -n "$MEMORY_TOP"
  local status=("${PIPESTATUS[@]}")
  [[ "${status[0]}" == 0 ]] || echo '[Coleta PSS incompleta ou timeout]'
}
command -v psql >/dev/null && command -v pg_isready >/dev/null || { echo "Instale o cliente PostgreSQL" >&2; exit 1; }
last_epoch=$(date +%s); last_epoch=$((last_epoch-3600))
while :; do
  start=$(date +%s)
  log="$LOG_DIR/snapshot-$(date +%F).log"
  {
    printf '\n========== SNAPSHOT %s | %s ==========\n' "$(date -Is)" "$(hostname)"
    section 'MEMORIA E SWAP'; free -h; swapon --show
    grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree|Shmem|PageTables|AnonPages|Slab|HugePages_Total|HugePages_Free|Hugepagesize|Committed_AS|CommitLimit):' /proc/meminfo
    awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} /^SwapTotal:/{s=$2} /^SwapFree:/{f=$2} END {if(t && a/t<0.1) print "ALERTA: memoria disponivel abaixo de 10%"; if(s && (s-f)/s>0.8) print "ALERTA: swap acima de 80%"}' /proc/meminfo
    section 'CPU, CARGA, SWAP IN/OUT E IO'; uptime; vmstat 1 2
    for f in /proc/pressure/{cpu,memory,io}; do if [[ -r "$f" ]]; then echo "$f"; cat "$f"; fi; done
    section 'DISCOS'; timeout 5s df -h -l; timeout 5s df -i -l
    if command -v iostat >/dev/null; then section 'LATENCIA DE DISCO'; timeout 5s iostat -xz -y 1 1; fi
    section 'PROCESSOS - RSS INCLUI MEMORIA COMPARTILHADA'; ps -eo pid,ppid,user,comm,%cpu,%mem,rss,vsz --sort=-rss | head -21
    printf 'Processos postgres: '; pgrep -cx postgres || true
    section 'MEMORIA PRIVADA POR PID POSTGRES - MiB'; echo 'PID PRIVADA PSS RSS SWAP'; private_memory
    section 'SERVICO POSTGRESQL'; systemctl show "$PG_SERVICE" -p ActiveState -p SubState -p MainPID -p MemoryCurrent -p MemoryPeak -p MemoryMax -p TasksCurrent -p OOMPolicy
    cg=$(systemctl show "$PG_SERVICE" -p ControlGroup --value 2>/dev/null)
    if [[ -n "$cg" && -r "/sys/fs/cgroup$cg/memory.stat" ]]; then section 'MEMORIA CGROUP POSTGRESQL - bytes'; grep -E '^(anon|file|shmem|pagetables|kernel|slab) ' "/sys/fs/cgroup$cg/memory.stat"; fi
    section 'EVENTOS KERNEL DESDE SNAPSHOT ANTERIOR'; journalctl -k --since "@$last_epoch" --until "@$start" --no-pager | grep -Ei 'oom|out of memory|killed process|segfault|I/O error|blocked for more than' || true
    section 'EVENTOS DO SERVICO'; journalctl -u "$PG_SERVICE" --since "@$last_epoch" --until "@$start" --no-pager -n 100
    section 'POSTGRESQL - DISPONIBILIDADE'; if timeout 5s pg_isready -t 3; then
      sql "SELECT now(), version(), pg_postmaster_start_time(), now()-pg_postmaster_start_time() AS uptime, pg_is_in_recovery();"
      section 'PARAMETROS'; sql "SELECT name, current_setting(name) AS valor, source, pending_restart FROM pg_settings WHERE name IN ('max_connections','superuser_reserved_connections','reserved_connections','shared_buffers','work_mem','maintenance_work_mem','autovacuum_work_mem','effective_cache_size','huge_pages','huge_pages_status','max_worker_processes','max_parallel_workers','max_parallel_workers_per_gather','hash_mem_multiplier','temp_buffers','autovacuum_max_workers','idle_session_timeout','idle_in_transaction_session_timeout','statement_timeout','log_min_duration_statement','log_temp_files','logging_collector','log_directory','log_line_prefix','shared_preload_libraries','track_activity_query_size','log_lock_waits','deadlock_timeout','wal_level','archive_mode','archive_command','archive_library','wal_keep_size','max_wal_size','min_wal_size','max_slot_wal_keep_size','max_wal_senders','max_replication_slots','logical_decoding_work_mem') ORDER BY name;"
      section 'CONEXOES - TOTAL E LIMITE'; sql "SELECT count(*) FILTER (WHERE backend_type='client backend') AS conexoes, current_setting('max_connections')::int AS limite, count(*) FILTER (WHERE state='active' AND backend_type='client backend') AS ativas, count(*) FILTER (WHERE state='idle') AS idle, count(*) FILTER (WHERE state LIKE 'idle in transaction%') AS idle_transacao FROM pg_stat_activity WHERE pid<>pg_backend_pid();"
      section 'CONEXOES POR ORIGEM'; sql "SELECT datname, usename, application_name, client_addr, state, count(*) AS qtd, max(clock_timestamp()-backend_start) AS conexao_mais_antiga FROM pg_stat_activity WHERE backend_type='client backend' AND pid<>pg_backend_pid() GROUP BY 1,2,3,4,5 ORDER BY qtd DESC LIMIT 100;"
      section 'SESSOES ATIVAS E TRANSACOES OCIOSAS'; sql "SELECT pid,datname,usename,application_name,client_addr,state,wait_event_type,wait_event,clock_timestamp()-query_start AS tempo_query,clock_timestamp()-xact_start AS tempo_transacao,pg_blocking_pids(pid) AS bloqueadores FROM pg_stat_activity WHERE backend_type='client backend' AND pid<>pg_backend_pid() AND (state='active' OR state LIKE 'idle in transaction%') ORDER BY xact_start NULLS LAST LIMIT 30;"
      if [[ "$LOG_QUERIES" == 1 ]]; then section 'SQL ATIVO (PODE CONTER DADOS SENSIVEIS)'; sql "SELECT pid,datname,left(regexp_replace(query,E'[\\\\n\\\\r]+',' ','g'),500) AS query FROM pg_stat_activity WHERE state='active' AND pid<>pg_backend_pid() ORDER BY query_start LIMIT 20;"; fi
      section 'ESTATISTICAS POR BASE - CONTADORES ACUMULADOS'; sql "SELECT datname,numbackends,xact_commit,xact_rollback,blks_read,blks_hit,temp_files,pg_size_pretty(temp_bytes) AS temp,temp_bytes,deadlocks,sessions,sessions_abandoned,sessions_fatal,sessions_killed,stats_reset FROM pg_stat_database WHERE datname IS NOT NULL ORDER BY numbackends DESC;"
      section 'CHECKPOINTS E WAL'; sql 'SELECT * FROM pg_stat_checkpointer; SELECT * FROM pg_stat_wal;'
      section 'VACUUM EM EXECUCAO'; sql 'SELECT pid,datname,phase,heap_blks_total,heap_blks_scanned,heap_blks_vacuumed FROM pg_stat_progress_vacuum;'
      section 'REPLICACAO ATIVA'; sql "SELECT pid,application_name,client_addr,state,sync_state,write_lag,flush_lag,replay_lag,pg_size_pretty(pg_wal_lsn_diff(CASE WHEN pg_is_in_recovery() THEN pg_last_wal_receive_lsn() ELSE pg_current_wal_lsn() END,replay_lsn)) AS atraso_wal FROM pg_stat_replication;"
      section 'SLOTS DE REPLICACAO'; sql "SELECT slot_name,slot_type,database,active,active_pid,wal_status,pg_size_pretty(pg_wal_lsn_diff(CASE WHEN pg_is_in_recovery() THEN pg_last_wal_receive_lsn() ELSE pg_current_wal_lsn() END,restart_lsn)) AS wal_retido FROM pg_replication_slots;"
      section 'ARQUIVAMENTO WAL'; sql 'SELECT * FROM pg_stat_archiver; SELECT pg_size_pretty(sum(size)) AS tamanho_wal FROM pg_ls_waldir();'
      section 'RESUMO DE LOCKS'; sql "SELECT count(*) FILTER (WHERE NOT granted) AS locks_aguardando,count(DISTINCT pid) FILTER (WHERE NOT granted) AS processos_aguardando,count(*) FILTER (WHERE granted) AS locks_concedidos FROM pg_locks;"
      section 'LOCKS E SESSOES BLOQUEADORAS'; locks
      section 'AUTO LOCK RESOLVER'; resolve_locks "${1:-}"
    else echo 'ALERTA: PostgreSQL nao responde'; fi
    printf '\n========== FIM %s ==========\n' "$(date -Is)"
  } >>"$log" 2>&1 || { echo "Falha ao gravar $log" >&2; exit 1; }
  last_epoch=$start
  find "$LOG_DIR" -maxdepth 1 -type f \( -name 'snapshot-????-??-??.log' -o -name 'actions-????-??-??.log' \) -mtime "+$RETENTION" -delete
  if [[ "${1:-}" == --once ]]; then
    maybe_ship_logs 1 || true
    exit 0
  fi
  maybe_ship_logs 0 || true
  elapsed=$(($(date +%s)-start)); delay=$((INTERVAL-elapsed)); ((delay>0)) || delay=1
  sleep "$delay" & wait $!
done
