# Changelog

## 1.2.1 — ship S3 sobrescreve objeto fixo
- Chave S3 fixa `PREFIX/snapshot.log.gz` (só prefixo + arquivo; substitui o mais atual; sem hostname nem pastas por data).

## 1.2.0 — ship S3 opcional
- Envio periódico do snapshot do dia para bucket S3 (ou endpoint compatível), desligado por padrão.
- Credenciais em `/etc/pgmonitorx/s3.env` (600); intervalo, bucket, prefixo, região e endpoint configuráveis.
- `SHIP_DRY_RUN=1` simula upload; falha de rede/CLI não interrompe a coleta; `--once` força uma tentativa se habilitado.
- Retenção também remove `actions-YYYY-MM-DD.log`; exemplo `s3.env.example` no pacote.

## 1.1.0 — base de desenvolvimento
- Monitoramento Linux/PostgreSQL, memória por PID, WAL, replicação e locks.
- Resolução automática opcional com simulação padrão e revalidação.
- Pacote para Codex: AGENTS.md, VERSION, CHANGELOG e teste estático.
- Auditoria separada, migração completa de configuração e testes de integração permanecem requisitos de evolução.
