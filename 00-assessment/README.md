# Fase 00 — Assessment

Captura, persistência e comparação do baseline de performance. Sem baseline não há como provar efeito de nenhuma mudança das fases seguintes.

Escopo: inventário da instância, arquivos, tempdb, waits, I/O, índices, estatísticas e histograma de custo. Backup e recovery model estão fora (ver `docs/scope-and-exclusions.md`).

---

## 📋 Pré-requisitos

| Item | Exigência |
|---|---|
| Fase 01 aplicada | Schemas `tools` e `logs` existentes |
| Base de trabalho | `DBA_PerformanceHub`, local, uma por instância |
| Permissão | `sysadmin` |
| Versão mínima | SQL Server 2016 (13.x); SQL Server em Linux, 2017+ |
| SQL Server Agent | Ativo (só para execução agendada) |

---

## 📁 Estrutura
00-assessment/
├── collect/     um arquivo por família de métrica; cria view + procedure
├── live/        consulta interativa, sem persistência, sem valor como evidência
└── baseline/    schema, orquestração, comparação, relatório, retenção, jobs


`collect/` nunca grava sem um conjunto de captura. `live/` nunca grava nada.

---

## 🚀 Ordem de execução (por instância)

Executar nesta ordem, conectado em `DBA_PerformanceHub`:


1. **`baseline/baseline-schema.sql`** — cria tabelas, views normalizadas, catálogo de métricas, exclusões de wait, config e política de retenção. Idempotente.
2. **`collect/*.sql`** — qualquer ordem entre si. Cada arquivo cria uma view `tools.vsrc_*` e uma procedure `tools.usp_collect_*`.
3. **`baseline/load-baseline.sql`** — cria `tools.fn_instance_uid`, `tools.usp_run_step`, `tools.usp_load_baseline`, `tools.usp_load_baseline_window`, `tools.usp_baseline_job_capture`, `tools.usp_set_baseline_job_config`.
4. **`baseline/compare-baseline.sql`** — cria `tools.usp_compare_baseline`.
5. **`baseline/baseline-report.sql`** — cria `tools.usp_baseline_report`.
6. **`baseline/retention-purge.sql`** — cria `tools.usp_purge_baseline`.
7. **`baseline/agent-jobs.sql`** — cria os dois jobs no Agent. Executar em `msdb`.

⚠️ `agent-jobs.sql` depende de 3 e 6. Executá-lo antes cria job apontando para procedure inexistente.

Conexão: senha por `SQLCMDPASSWORD` ou prompt interativo, **nunca** `-P`. `-C` apenas em teste com certificado autoassinado; em produção conecte pelo nome real do host.

---

## ✅ Verificação após o deploy

```sql
SELECT * FROM tools.baseline_schema_version               -- deve retornar 1
SELECT COUNT(*) FROM tools.metric_catalog                 -- 14 métricas
SELECT COUNT(*) FROM tools.wait_type_exclusion            -- 24 waits excluídos
SELECT * FROM tools.baseline_job_config                   -- config_id = 1
```

Se baseline-schema.sql falhar com 51003, existe versão de schema divergente: migração necessária antes de continuar.

---

## 🔁 Primeira captura (manual)

Janela pareada de 30 minutos. Waits e I/O são cumulativos desde o restart, então exigem duas leituras com subtração — uma leitura isolada não serve.

Atenção: a procedure usa WAITFOR DELAY e fica bloqueada durante toda a janela. Execute em sessão dedicada ou pelo job — nunca em aba que você vai fechar.

Captura pontual, sem janela (use só quando contador não importa):

---

## 🛠 Captura agendada (SQL Server Agent)

Dois jobs são criados por `agent-jobs.sql`:

| Job | Agenda | Ação |
|---|---|---|
| DBA - Baseline - Captura | diária 02:00 | `tools.usp_baseline_job_capture` |
| DBA - Baseline - Retencao | domingo 03:00 | `tools.usp_purge_baseline @dry_run = 0` |

> **Nota:** Os parâmetros de captura ficam na tabela de configuração — não edite o job step.

- **Pausar sem apagar o job:** *(ação a documentar)*
- O job recusa execução (**erro 51030**) se já existir janela aberta nas últimas 24 horas.

---

## 📊 Comparação — o passo de cada fase

Cada fase recebe apenas as métricas que altera, conforme `tools.metric_catalog.relevant_phases`.

**Sequência por fase:**

1. Capturar `@purpose = 'BASE'` antes da mudança.
2. Aplicar a mudança da fase.
3. Capturar `@purpose = 'POST'` depois.
4. Comparar os dois conjuntos.

**Regras aplicadas automaticamente:**

- **Medidor** (tamanho, VLF, fragmentação, parâmetro): valor contra valor.
- **Contador** (wait, I/O, leitura de índice): taxa por segundo, calculada dentro de cada janela e só então comparada.
- Conjunto não selado, inválido, de outra instância ou fora de ordem → **erro**, sem gravar evidência.
- Restart entre as capturas → contador marcado **INCONCLUSIVO**, nunca **MELHOROU**.
- Sem janela pareada → **erro 51016**. `@allow_since_restart = 1` aceita média desde o restart, mas o resultado vem marcado como confundido.

**Vereditos:**

| Veredito | Significado |
|---|---|
| MELHOROU | Variação na direção desejada, acima da tolerância |
| PIOROU | Variação contrária, acima da tolerância |
| ALTERADO | Mudou, mas a métrica é neutra (sem direção) |
| SEM_MUDANCA | Dentro da tolerância ou sem variação |
| INCONCLUSIVO | Restart, contador reiniciado, dado ausente ou taxa confundida |

---

## 📄 Evidência

Retorna: contexto da instância, resumo por veredito, regressões, integridade da coleta e próximo passo.

- `tools.baseline_comparison` é a evidência persistida e sobrevive à purga do dado bruto.
- PDFs, imagens e planilhas de validação vão para `docs/evidence/`. **Nunca código.**

---

## 🧹 Retenção

Política em `tools.baseline_job_config`:

| Dado | Prazo |
|---|---|
| Detalhe (índices, estatísticas, waits, I/O, tempdb, storage) | 90 dias |
| Etapas e erros de coleta | 180 dias |
| Comparações (evidência) | 730 dias |
| Conjuntos e janelas | 730 dias |

> **Sempre simular antes:** *(comando a documentar)*

---

## 🔍 Diagnóstico rápido

O que foi aplicado, o que falhou e o que foi ignorado:

**Status de etapa:** `OK`, `FALHA`, `IGNORADO` (recurso ausente na versão), `PENDENTE` (collector não publicado). Uma etapa com falha não interrompe as demais.

**Códigos de erro:**

| Código | Causa |
|---|---|
| 51000 | Script executado fora de `DBA_PerformanceHub` |
| 51001 / 51002 | Schema `tools` ou logs ausente (fase 01) |
| 51003 | Versão de schema do baseline divergente |
| 51010 – 51017 | Conjuntos não comparáveis (instância, selo, validade, ordem, janela) |
| 51020 | `snapshot_set_id` inexistente |
| 51030 | Janela de captura já em andamento |
| 51040 | `sp_WhoIsActive` ausente na instância |
| 51050 | `comparison_run_id` inexistente |
| 51060 | Job de baseline em execução |

> **Consultas interativas, sem persistência:** `live/running-plans.sql`, `live/cached-plans.sql`, `live/sp_WhoIsActive.sql`.

---

## ⚠️ Limites conhecidos

- **Restart invalida taxa.** Waits e I/O zeram no start do serviço. Se a fase alterar `max server memory` ou `max degree of parallelism`, o restart é esperado — capture BASE e POST como conjuntos, não como janela, e trate o contador como **INCONCLUSIVO**.
- **`volume_stats` pode falhar no Linux.** A coluna `volume_status` registra `FALHA` em vez de deixar `NULL` ambíguo.
- **IFI no Linux é read-only na prática.** `instance_inventory.instant_file_init` captura o valor real antes de a fase 02 tentar configurar.
- **`index-inventory` custa proporcional ao número de índices.** Em base com dezenas de milhares de índices, meça o tempo uma vez antes de confiar na janela de 30 minutos.
- **`index-inventory` e `statistics-inventory` ignoram bases de sistema por padrão** (`@include_system_db = 0`).

---




