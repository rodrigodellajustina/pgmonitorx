# pgmonitorx 1.1
Monitor com auto-resolver opcional para Linux Debian/Ubuntu e PostgreSQL 17 ou superior. Configurado inicialmente
## Instalar
```bash
sudo apt-get install -y unzip postgresql-client procps util-linux sysstat
tmp=$(mktemp -d)
unzip pgmonitorx_v1.1.zip -d "$tmp"
cd "$tmp/pgmonitorx"
sudo bash install.sh
```
Se o cliente 17 ja estiver instalado, nao e necessario reinstala-lo. iostat (sysstat) e opcional. O instalador nao inicia o servico nem modifica o PostgreSQL.

## Configurar
```bash
sudo nano /etc/pgmonitorx/pgmonitorx.conf
sudo nano /etc/pgmonitorx/pgpass
sudo chmod 600 /etc/pgmonitorx/pgpass
```
Formato pgpass: `127.0.0.1:8745:ssplus:postgres:SUA_SENHA` (substitua pela senha real; escape ':' e '\\' com '\\'). Se /root/.pgpass existir, o instalador copia seu conteudo somente na primeira instalacao. Pode usar outra conta autorizada com pg_monitor; pg_ls_waldir e outras coletas dependem das permissoes concedidas. Nao modifique pg_hba.conf para liberar acesso indiscriminadamente.

Teste a autenticacao:
```bash
sudo env PGPASSFILE=/etc/pgmonitorx/pgpass psql -X -w -h 127.0.0.1 -p 8745 -U postgres -d ssplus -c 'SELECT current_database(), current_user;'
```
Ajuste os argumentos se mudar a configuracao.

## Migrar do monitor anterior
```bash
pgrep -af monitor_
```
Identifique e encerre SOMENTE o PID do shell antigo (`kill PID`); nao encerre processos postgres. Caso exista unidade systemd antiga, desabilite-a explicitamente. Os logs antigos permanecem intactos. Os monitores usam diretorios e locks diferentes.

## Testar e iniciar
```bash
sudo /opt/pgmonitorx/pgmonitorx.sh --once
sudo tail -n 100 /var/log/pgmonitorx/snapshot-$(date +%F).log
sudo systemctl enable --now pgmonitorx
sudo systemctl status pgmonitorx --no-pager
```
O teste deve ser feito antes de iniciar o servico (flock impede duas instancias). Verifique se nao existem mensagens de autenticacao, permissao ou timeout no log. O servico reinicia em caso de falha e inicia no boot.

## Logs e operacao
```bash
sudo tail -f /var/log/pgmonitorx/snapshot-$(date +%F).log
sudo journalctl -u pgmonitorx -n 100 --no-pager
sudo systemctl restart pgmonitorx
sudo systemctl stop pgmonitorx
sudo systemctl disable --now pgmonitorx
```
Reiniciar pgmonitorx nao reinicia PostgreSQL. Logs por data local, snapshots a cada 60 s (ou mais se a coleta demorar), retencao por mtime de aproximadamente 30 dias. watch com intervalo de 600 s:
```bash
sudo watch -n 600 'tac /var/log/pgmonitorx/snapshot-$(date +%F).log | sed "/^========== SNAPSHOT/q" | tac'
```
Acompanhar locks:
```bash
sudo watch -n 10 'tac /var/log/pgmonitorx/snapshot-$(date +%F).log | sed "/^========== SNAPSHOT/q" | tac | sed -n "/--- RESUMO DE LOCKS ---/,/========== FIM/p"'
```
O ultimo snapshot pode estar em andamento. O log e protegido (diretorio 700, arquivos 600). SQL pode conter dados pessoais/segredos; LOG_LOCK_QUERIES=0 oculta SQL dos locks; LOG_QUERIES=1 habilita amostragem SQL ativo. Reinicie apenas pgmonitorx apos alterar configuracao.

## Limites
Em modo simulacao nao encerra sessoes; em modo ativo pode encerrar bloqueadores e causar rollback. Nao altera parametros do banco, nao exige pg_stat_statements. Locks transitorios entre snapshots podem escapar. SQL bloqueador e a consulta atual/ultima, nao necessariamente a que adquiriu o lock. PID 0 indica transacao preparada. A coleta PSS pode ter custo e inclui processos postgres de outros clusters no host; reduza frequencia se necessario. Contadores PostgreSQL sao acumulados; archive_command=/bin/true nao copia WAL. O servico roda como root para ler journal e /proc; restrinja acesso aos arquivos de configuracao. O monitor nao substitui alertas externos. Validado sintaticamente, nao testado em producao.

## Atualizacao e Auto Lock Resolver
Pare somente o pgmonitorx antes de atualizar. O instalador preserva configuracao e pgpass existentes; acrescente manualmente as cinco variaveis novas do arquivo de exemplo em /etc/pgmonitorx/pgmonitorx.conf. AUTO_TERMINATE_LOCKS=0 simula; 1 habilita. --once nunca encerra sessoes. LOCK_MIN_WAITERS=3 significa pelo menos tres clientes distintos, cada um aguardando ha pelo menos LOCK_MIN_MINUTES=5, pelo mesmo bloqueador direto. Apenas banco configurado, usuario LOCK_BLOCKER_USER=ssplus, bloqueadores clientes sem bloqueador proprio, em idle in transaction por padrao. Superusuarios, roles de replicacao, processos internos, standby e transacoes preparadas excluidos. LOCK_ALLOW_ACTIVE=1 permite tambem bloqueadores ativos (maior risco). Maximo uma tentativa por snapshot. Nova consulta revalida PID, backend_start, contagem e estado imediatamente antes da tentativa; ainda existe corrida entre observacao e sinal. O encerramento desconecta o cliente e desfaz a transacao aberta; pode causar erro no ERP. Sem garantia de liberacao imediata. A sessao do monitor precisa de privilegio para pg_terminate_backend (superusuario ou pg_signal_backend para alvos nao superusuarios). Audite AUTO_LOCK_CANDIDATE, AUTO_LOCK_ATTEMPT, AUTO_LOCK_RESULT nos logs diarios. Resultado t confirma encerramento; f nao confirma. Timeout pode deixar resultado incerto. Mantenha modo simulacao ate validar.
