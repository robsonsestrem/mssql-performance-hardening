# 01 — DBA Repository

Fase 1. Cria e governa a base de objetos do DBA: o único lugar onde procedures,
functions, views, tabelas de log e scripts de terceiros são armazenados.

## Princípio

Nenhum script deste projeto cria objetos fora desta base, exceto o que precisa
estar em `master` por exigência técnica (`sp_WhoIsActive`).

## Estrutura

| Pasta | Conteúdo | Versionado |
|---|---|---|
| `objects/own/` | Procedures, functions e views suas | Sim |
| `objects/deploy-objects.sql` | Orquestrador de deploy | Sim |
| `external/` | Dependências de terceiros: manifesto e download | Manifesto sim, código não |
| `logs/` | Schema e writer do log de execução | Sim |

## Base de dados

Nome padrão `DBA_PerformanceHub`, o mesmo usado pelo projeto
`mssql-xe-observability`. Compartilhar o nome é intencional: as duas iniciativas
gravam histórico no mesmo lugar.

## Schemas

- `dbo` — objetos de compatibilidade e procedures de terceiros
- `tools` — utilitários próprios reutilizáveis
- `logs` — tabelas de histórico de execução
- `audit` — registro de mudanças de configuração

## Regra de terceiros

Código de terceiros nunca é versionado. Ver `external/README.md` e
`THIRD-PARTY-NOTICES.md` na raiz do repositório.

## Ordem de deploy

1. `create-dba-repository.sql`
2. `schemas-and-conventions.sql`
3. `logs/execution-log-schema.sql`
4. `logs/log-writer.sql`
5. `external/fetch-external.ps1` (baixa e valida)
6. `objects/deploy-objects.sql`
