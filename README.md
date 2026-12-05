# pgmonitorx 1.2

Monitor contínuo para Linux Debian/Ubuntu e PostgreSQL 17+, com auto-resolver de locks opcional e envio opcional de snapshots para Amazon S3 (ou endpoint compatível).

Não depende de Docker, pg_stat_statements nem serviços externos obrigatórios. O ship S3 é opt-in.

## Onde fica cada coisa

| Caminho | Função |
|---|---|
| `/opt/pgmonitorx/pgmonitorx.sh` | Script do monitor (executável, modo `700`) |
| `/etc/systemd/system/pgmonitorx.service` | Unidade systemd |
| `/etc/pgmonitorx/pgmonitorx.conf` | **Configuração ativa** (host, porta, ship, etc.) |
| `/etc/pgmonitorx/pgpass` | Senha PostgreSQL (modo `600`) |
| `/etc/pgmonitorx/s3.env` | Credenciais AWS do ship (modo `600`) |
| `/etc/pgmonitorx/s3.env.example` | Modelo de `s3.env` |
| `/var/log/pgmonitorx/snapshot-YYYY-MM-DD.log` | Snapshots de coleta |
| `/var/log/pgmonitorx/actions-YYYY-MM-DD.log` | Auditoria (SHIP, auto-resolver) |
| `/var/log/pgmonitorx/.ship_state` | Controle do último envio S3 |

Importante: edite sempre os arquivos em **`/etc/pgmonitorx/`**. Arquivos em `/opt/pgmonitorx/` (ou no repositório git) são o pacote/fonte; o instalador **não sobrescreve** conf/`pgpass`/`s3.env` já existentes em `/etc`.

## Instalar (primeira vez)

```bash
sudo apt-get install -y unzip postgresql-client procps util-linux sysstat
# Opcional para ship S3:
sudo apt-get install -y awscli

tmp=$(mktemp -d)
unzip pgmonitorx_v1.2.zip -d "$tmp"
cd "$tmp/pgmonitorx"
sudo bash install.sh
```

O instalador:

- copia `pgmonitorx.sh` para `/opt/pgmonitorx/` com permissão `700`
- instala a unidade systemd (não inicia o serviço)
- cria `/etc/pgmonitorx/` e `/var/log/pgmonitorx/`
- cria conf/`pgpass`/`s3.env` **somente se ainda não existirem**
- não altera o PostgreSQL

Se o cliente PostgreSQL 17 já estiver instalado, não é necessário reinstalá-lo. `iostat` (sysstat) é opcional.

### Atualizar servidor que já está rodando

```bash
sudo systemctl stop pgmonitorx
cd /caminho/do/pacote/ou/repo/pgmonitorx
sudo bash install.sh
sudo chmod 700 /opt/pgmonitorx/pgmonitorx.sh
```

Depois acrescente no conf existente as variáveis novas (ex.: bloco `SHIP_*`) — o instalador não mescla automaticamente.

Se você clonou o git direto em `/opt/pgmonitorx` sem `install.sh`, o script pode ficar sem bit de execução (`Permissão negada`). Sempre rode `sudo bash install.sh` ou:

```bash
sudo chmod 700 /opt/pgmonitorx/pgmonitorx.sh
sudo bash /opt/pgmonitorx/pgmonitorx.sh --once
```

## Configurar PostgreSQL

```bash
sudo nano /etc/pgmonitorx/pgmonitorx.conf
sudo nano /etc/pgmonitorx/pgpass
sudo chmod 600 /etc/pgmonitorx/pgpass
```

Formato do `pgpass`:

```text
127.0.0.1:8745:ssplus:postgres:SUA_SENHA
```

Escape `:` e `\` com `\`. Se `/root/.pgpass` existir, o instalador o copia só na primeira instalação. Pode usar outra conta com privilégios de monitoramento (`pg_monitor`); algumas coletas (ex.: `pg_ls_waldir`) dependem de permissões extras. Não liberte `pg_hba.conf` de forma indiscriminada.

Teste de autenticação:

```bash
sudo env PGPASSFILE=/etc/pgmonitorx/pgpass psql -X -w -h 127.0.0.1 -p 8745 -U postgres -d ssplus -c 'SELECT current_database(), current_user;'
```

Ajuste host/porta/banco/usuário conforme o seu conf.

## Configurar ship S3 (opcional)

Desligado por padrão (`SHIP_ENABLED=0`). Falha de upload, timeout ou ausência do AWS CLI **não interrompe** a coleta.

### 1) Credenciais em `/etc/pgmonitorx/s3.env`

```bash
sudo cp /etc/pgmonitorx/s3.env.example /etc/pgmonitorx/s3.env
sudo nano /etc/pgmonitorx/s3.env
sudo chmod 600 /etc/pgmonitorx/s3.env
sudo chown root:root /etc/pgmonitorx/s3.env
```

Conteúdo (somente chaves; **nunca** bucket/região aqui):

```bash
AWS_ACCESS_KEY_ID=AKIA................
AWS_SECRET_ACCESS_KEY=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
# AWS_SESSION_TOKEN=   # só se a chave for temporária (STS)
```

Em EC2/ECS com IAM role no bucket, o arquivo pode ficar vazio. Não coloque access key no `pgmonitorx.conf` nem nos logs.

### 2) Destino no `/etc/pgmonitorx/pgmonitorx.conf`

Mapeamento de um URI S3:

| Parte do URI | Variável |
|---|---|
| `s3://gp-zammad/...` → bucket | `SHIP_S3_BUCKET=gp-zammad` |
| `.../log-postgres/novavia/` → pasta | `SHIP_S3_PREFIX=log-postgres/novavia/` |

Exemplo completo para `s3://gp-zammad/log-postgres/novavia/`:

```bash
SHIP_ENABLED=1
SHIP_INTERVAL_MINUTES=15
SHIP_BACKEND=s3
SHIP_S3_BUCKET=gp-zammad
SHIP_S3_PREFIX=log-postgres/novavia/
SHIP_S3_REGION=sa-east-1
SHIP_S3_ENDPOINT=
SHIP_S3_CREDENTIALS=/etc/pgmonitorx/s3.env
SHIP_TIMEOUT_SECONDS=60
SHIP_COMPRESS=1
SHIP_DRY_RUN=1
```

Comece sempre com `SHIP_DRY_RUN=1`. Ajuste `SHIP_S3_REGION` se o bucket não for `sa-east-1`. `SHIP_S3_ENDPOINT` vazio = AWS; preencha para MinIO/S3-compatível.

Objeto gerado (chave **fixixa** sob o prefixo — cada envio **substitui** o mais atual; sem hostname e sem pastas de data):

```text
s3://BUCKET/PREFIX/snapshot.log.gz
```

Exemplo com `SHIP_S3_PREFIX=log-postgres/novavia/`:

```text
s3://gp-zammad/log-postgres/novavia/snapshot.log.gz
```

Objetos antigos (com hostname ou `YYYY/MM/DD/`) de versões anteriores do ship podem ser apagados manualmente no bucket; o monitor não os remove.

### Parâmetros SHIP_*

| Variável | Padrão | Descrição |
|---|---|---|
| `SHIP_ENABLED` | `0` | `1` habilita envio |
| `SHIP_INTERVAL_MINUTES` | `15` | Intervalo mínimo entre envios |
| `SHIP_BACKEND` | `s3` | Único backend suportado |
| `SHIP_S3_BUCKET` | (vazio) | Nome do bucket (obrigatório se habilitado) |
| `SHIP_S3_PREFIX` | `pgmonitorx/` | Prefixo/pasta no bucket |
| `SHIP_S3_REGION` | `us-east-1` | Região AWS |
| `SHIP_S3_ENDPOINT` | (vazio) | URL customizada; vazio = AWS |
| `SHIP_S3_CREDENTIALS` | `/etc/pgmonitorx/s3.env` | Arquivo de access key/secret |
| `SHIP_TIMEOUT_SECONDS` | `60` | Timeout do `aws s3 cp` |
| `SHIP_COMPRESS` | `1` | `1` = `.log.gz`; `0` = log cru |
| `SHIP_DRY_RUN` | `0` | `1` só registra o que seria enviado |

### 3) Testar ship (servidor já em produção)

```bash
# Confirme que está editando /etc (não /opt)
sudo grep '^SHIP_' /etc/pgmonitorx/pgmonitorx.conf
sudo ls -la /etc/pgmonitorx/s3.env

sudo systemctl stop pgmonitorx
sudo chmod 700 /opt/pgmonitorx/pgmonitorx.sh
sudo bash /opt/pgmonitorx/pgmonitorx.sh --once
sudo grep SHIP /var/log/pgmonitorx/actions-$(date +%F).log | tail -10
```

Espere `SHIP DRY_RUN ... key=s3://gp-zammad/log-postgres/novavia/...`.

Depois ative o envio real:

```bash
sudo nano /etc/pgmonitorx/pgmonitorx.conf   # SHIP_DRY_RUN=0
sudo bash /opt/pgmonitorx/pgmonitorx.sh --once
sudo grep SHIP /var/log/pgmonitorx/actions-$(date +%F).log | tail -10
```

Espere `SHIP OK`. Confira o objeto no bucket. Em seguida:

```bash
sudo systemctl start pgmonitorx
sudo systemctl status pgmonitorx --no-pager
```

`--once` força uma tentativa de ship se `SHIP_ENABLED=1`. No serviço, o envio ocorre no máximo a cada `SHIP_INTERVAL_MINUTES` (estado em `/var/log/pgmonitorx/.ship_state`).

Linhas de auditoria típicas: `SHIP DRY_RUN`, `SHIP ATTEMPT`, `SHIP OK`, `SHIP ERROR`, `SHIP SKIP`.

## Migrar do monitor anterior

```bash
pgrep -af monitor_
```

Encerre **somente** o PID do shell antigo (`kill PID`); não encerre processos `postgres`. Se houver unidade systemd antiga, desabilite-a. Logs antigos permanecem intactos (diretórios e locks diferentes).

## Testar e iniciar o monitor

```bash
sudo systemctl stop pgmonitorx   # se já estiver ativo (flock impede 2 instâncias)
sudo bash /opt/pgmonitorx/pgmonitorx.sh --once
sudo tail -n 100 /var/log/pgmonitorx/snapshot-$(date +%F).log
sudo systemctl enable --now pgmonitorx
sudo systemctl status pgmonitorx --no-pager
```

Verifique ausência de erros de autenticação, permissão ou timeout no snapshot. O serviço reinicia em falha e sobe no boot. Reiniciar o pgmonitorx **não** reinicia o PostgreSQL.

## Logs e operação

```bash
sudo tail -f /var/log/pgmonitorx/snapshot-$(date +%F).log
sudo grep SHIP /var/log/pgmonitorx/actions-$(date +%F).log
sudo journalctl -u pgmonitorx -n 100 --no-pager
sudo systemctl restart pgmonitorx
sudo systemctl stop pgmonitorx
sudo systemctl disable --now pgmonitorx
```

Snapshots a cada `INTERVAL` segundos (padrão 60; pode demorar mais se a coleta atrasar). Retenção por mtime ≈ `RETENTION` dias (padrão 30), para `snapshot-*.log` e `actions-*.log`. Diretório `700`, arquivos sensíveis `600`.

Último snapshot completo:

```bash
sudo watch -n 600 'tac /var/log/pgmonitorx/snapshot-$(date +%F).log | sed "/^========== SNAPSHOT/q" | tac'
```

Locks do último snapshot:

```bash
sudo watch -n 10 'tac /var/log/pgmonitorx/snapshot-$(date +%F).log | sed "/^========== SNAPSHOT/q" | tac | sed -n "/--- RESUMO DE LOCKS ---/,/========== FIM/p"'
```

`LOG_LOCK_QUERIES=0` oculta SQL dos locks; `LOG_QUERIES=1` habilita amostragem de SQL ativo (pode conter dados sensíveis). Reinicie só o pgmonitorx após mudar o conf.

## Problemas comuns

| Sintoma | Causa provável | Correção |
|---|---|---|
| `Permissão negada` ao rodar `./pgmonitorx.sh` | Sem bit de execução | `sudo chmod 700 /opt/pgmonitorx/pgmonitorx.sh` ou `sudo bash /opt/pgmonitorx/pgmonitorx.sh --once` |
| `sudo: ./pgmonitorx.sh: comando não encontrado` | Sem `+x` ou shebang inválido | Use `sudo bash /opt/pgmonitorx/pgmonitorx.sh --once` e rode `install.sh` |
| Ship não dispara / ignora conf | Editou só `/opt/.../pgmonitorx.conf` | Edite `/etc/pgmonitorx/pgmonitorx.conf` |
| `SHIP ERROR motivo=aws_cli_ausente` | AWS CLI não instalado | `sudo apt-get install -y awscli` |
| `SHIP ERROR motivo=upload_falhou` | Credencial, região, bucket ou IAM | Confira `s3.env`, `SHIP_S3_REGION` e policy `s3:PutObject` no prefixo |
| `Monitor ja esta em execucao` | Serviço ou outra instância com flock | `sudo systemctl stop pgmonitorx` antes do `--once` |
| Conf antigo sem `SHIP_*` | Update sem mesclar conf | Copie o bloco `SHIP_*` do exemplo do pacote para `/etc/pgmonitorx/pgmonitorx.conf` |

## Auto Lock Resolver

Pare somente o pgmonitorx antes de atualizar. O instalador preserva conf e `pgpass`; acrescente variáveis novas do exemplo manualmente.

- `AUTO_TERMINATE_LOCKS=0` simula; `1` habilita encerramento.
- `--once` **nunca** encerra sessões.
- Critério padrão: ≥ `LOCK_MIN_WAITERS` (3) clientes distintos, cada um esperando ≥ `LOCK_MIN_MINUTES` (5), pelo mesmo bloqueador direto.
- Só banco configurado, usuário `LOCK_BLOCKER_USER`, backends cliente sem bloqueador próprio; por padrão só `idle in transaction`.
- Exclui superusuários, replicação, processos internos, standby e prepared transactions.
- `LOCK_ALLOW_ACTIVE=1` também permite bloqueadores ativos (maior risco).
- No máximo uma tentativa por snapshot; revalida PID/`backend_start`/critérios antes de agir (ainda há corrida residual).
- `pg_terminate_backend` desconecta o cliente e faz rollback da transação aberta.
- Audite `AUTO_LOCK_CANDIDATE`, `AUTO_LOCK_ATTEMPT`, `AUTO_LOCK_RESULT` nos logs. `t` confirma encerramento; `f` não. Timeout pode deixar resultado incerto.
- Mantenha simulação até validar. A sessão do monitor precisa de privilégio para sinalizar backends (`pg_signal_backend` ou superusuário).

## Limites

Em simulação não encerra sessões; em modo ativo pode causar rollback no cliente. Não altera parâmetros do banco. Locks transitórios entre snapshots podem escapar. SQL do bloqueador é a query atual/última, não necessariamente a que adquiriu o lock. PID 0 = prepared transaction. Coleta PSS tem custo e inclui processos `postgres` de outros clusters no host. Contadores PostgreSQL são acumulados; `archive_command=/bin/true` não copia WAL. O serviço roda como root para ler journal e `/proc`. Ship S3 exige rede de saída e AWS CLI; reenvia o snapshot do dia completo a cada intervalo (com compressão), não um delta. O monitor não substitui alertas externos.
