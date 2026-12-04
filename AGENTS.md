# pgmonitorx — instruções para o Codex

## Objetivo
Produto reutilizável para monitoramento contínuo de Linux Debian/Ubuntu e PostgreSQL 17, em Bash, psql e systemd, sem dependência de pg_stat_statements, Docker ou serviços externos. Priorizar estabilidade, baixo custo de coleta e segurança em produção. Analisar todos os arquivos existentes antes de alterar; preservar funcionalidades, configurações, credenciais e logs. Não executar intervenções em produção durante desenvolvimento.

## Estrutura e operação
Código em /opt/pgmonitorx, configuração e pgpass em /etc/pgmonitorx, unidade em /etc/systemd/system/pgmonitorx.service, logs em /var/log/pgmonitorx. Serviço inicia no boot, reinicia em caso de falha, utiliza flock, permite --once e continua coletando métricas Linux quando o banco estiver indisponível. Nunca reiniciar PostgreSQL automaticamente. Instalação e atualização idempotentes, inclusive origem igual ao destino. Desinstalação deve preservar logs e configurações por padrão.

## Configuração inicial
```ini
PGHOST=127.0.0.1
PGPORT=5432
PGDATABASE=basededados
PGUSER=postgres
PGPASSFILE=/etc/pgmonitorx/pgpass
PG_SERVICE=postgresql@17-main.service
INTERVAL=60
RETENTION=30
LOG_DIR=/var/log/pgmonitorx
MEMORY_TOP=20
LOG_QUERIES=0
LOG_LOCK_QUERIES=1
AUTO_TERMINATE_LOCKS=0
LOCK_MIN_WAITERS=3
LOCK_MIN_MINUTES=5
LOCK_BLOCKER_USER=ssplus
LOCK_ALLOW_ACTIVE=0
LOCK_MAX_TERMINATIONS_PER_CYCLE=1
PG_CONNECT_TIMEOUT=5
PG_STATEMENT_TIMEOUT_MS=5000
PG_LOCK_TIMEOUT_MS=1000
```
Validar todos os parâmetros; alguns acima são requisitos de evolução, não necessariamente implementados na versão base. Senha somente no pgpass (600); diretórios e scripts protegidos, umask 077. Não registrar senhas. Consultas com timeout, evitar interpolação SQL insegura, usar privilégios mínimos.

## Métricas
- Linux: CPU, CPUs, load, uptime, RAM, cache, swap e si/so, PSI CPU/memória/I/O, latência de disco, espaço e inodes, PageTables, Huge Pages, CommitLimit/Committed_AS, OOM e eventos kernel/systemd. Ferramentas opcionais ausentes não devem interromper coleta.
- Processos PostgreSQL: PID, RSS, PSS, memória privada/compartilhada, swap, CPU; correlacionar com usuário, aplicação, IP, banco, estado e horário de início. Usar smaps_rollup quando disponível, limitar custo. Não somar RSS como memória exclusiva.
- PostgreSQL: disponibilidade, versão, uptime, recovery, latência; parâmetros de memória, conexões, timeouts, autovacuum, paralelismo, logging; conexões por origem e estado, idade da conexão, ociosidade, duração de query e transação. Estatísticas de commits/rollbacks, cache hit, leituras, temporários, deadlocks, sessões abandonadas, checkpoints, vacuum e I/O. Diferenciar acumulados de instantâneos, calcular deltas quando possível.
- WAL: wal_level, archive_mode/command/library, retenção, tamanho e quantidade dos arquivos, slots, streaming, lag em bytes e tempo, arquivamento e falhas. Usar pg_stat_replication, pg_replication_slots, pg_stat_archiver, pg_stat_wal, pg_stat_checkpointer. Não alterar replicação; alertar sobre /bin/true sem presumir ausência de backup externo.

## Locks
Usar pg_stat_activity, pg_locks e pg_blocking_pids(). Mostrar PID bloqueado e bloqueador, usuários, aplicações, IPs, banco, duração query, espera efetiva (pg_locks.waitstart), idade da transação e estado do bloqueador, tipo e modo do lock, relação se identificável, query bloqueada e query atual/última do bloqueador. Distinguir última query do SQL que adquiriu o lock. Identificar cadeias e raízes. Tratar NULL, concorrência e PIDs duplicados.

## Auto Lock Resolver
Regra: mínimo três sessões distintas aguardando o mesmo bloqueador por mais de cinco minutos cada, configurável. Encerrar apenas o bloqueador elegível via pg_terminate_backend, nunca os aguardantes. Por padrão desativado (simulação); --once sempre simula. Apenas client backend do banco monitorado e usuário autorizado, idle in transaction por padrão; ativos somente se explicitamente permitido. Proteger superusuários, replicação, autovacuum, processos internos, próprio monitor e transações preparadas. Priorizar raiz; limitar a uma intervenção por ciclo. Revalidar imediatamente antes de agir todos os critérios, PID e backend_start. Registrar tentativa e resultado, verificar liberação em coleta posterior; true não garante liberação imediata. Documentar corrida residual, desconexão e rollback. Separar diagnóstico read-only da rotina de ações; falhar de modo seguro.

## Logs e auditoria
Snapshot-YYYY-MM-DD.log (nome efetivo minúsculo snapshot-) e actions-YYYY-MM-DD.log, data/hora/host, início/fim, retenção 30 dias configurável, permissões restritas, proteção contra crescimento excessivo, exclusão apenas dos arquivos reconhecidos. Auditoria de ação: banco, PID, backend_start, usuário, aplicação, IP, estado, aguardantes e duração individual, SQL quando autorizado, motivo, simulação/execução, resultado e verificação posterior. Respeitar flags de SQL sensível.

## Entrega e testes
Manter VERSION, CHANGELOG.md, README.md, install.sh, uninstall.sh, pgmonitorx.sh, pgmonitorx.conf, pgmonitorx.service, tests/. Testar bash -n, ShellCheck se disponível, unidade systemd, instalação/reinstalação/atualização, --once, indisponibilidade/credenciais inválidas, ferramentas ausentes, rotação/retenção, locks com zero/dois/três aguardantes, tempos abaixo/acima, ativos/idle, simulação/execução em banco isolado, proteção de privilegiados e cadeias. Nunca testes destrutivos em produção. Informar testes realmente executados, limitações, arquivos alterados e instruções. Gerar ZIP de distribuição.

## Ambiente de referência
Novavia SRV-DB05, Debian, PostgreSQL 17, 127.0.0.1:8745, ssplus, ~24 GB RAM, shared_buffers 4 GB, work_mem reduzido de 128 para 64 MB, max_connections 500, ~260 conexões, swap ~1 GB. Histórico de OOM, swap cheia, I/O e locks. Não fixar esses valores no código.

## Próxima tarefa
Auditar a versão base 1.1 fornecida. Implementar lacunas desta especificação (incluindo auditoria separada, migração de configuração, testes de integração e desinstalador), sem presumir que já existem. Validar em ambiente isolado e gerar pacote completo. Relatar diferenças e riscos.
