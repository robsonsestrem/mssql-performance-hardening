/*
 *
    OBJETIVO: criar, de forma idempotente, a persistência do baseline de performance
              da fase 00 em DBA_PerformanceHub: catálogo de métricas, conjuntos de
              captura, janelas pareadas, tabelas de métrica, evidência de comparação,
              configuração do job e política de retenção.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/t-sql/statements/create-table-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-wait-stats-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-functions/sys-dm-io-virtual-file-stats-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-performance-counters-transact-sql
 *
 */
-- ============================================================
-- Fase 00 — persistência do baseline, executada em cada instância
-- ============================================================
SET NOCOUNT ON
SET ANSI_NULLS ON
SET QUOTED_IDENTIFIER ON
GO

-- contexto: a persistência é local, uma base DBA_PerformanceHub por instância
IF DB_NAME() <> N'DBA_PerformanceHub'
BEGIN
    ;THROW 51000, N'Contexto inválido: execute em DBA_PerformanceHub.', 1
END

-- pré-requisito: repositório de objetos da fase 01
IF SCHEMA_ID(N'tools') IS NULL
BEGIN
    ;THROW 51001, N'Schema tools ausente: aplique 01-dba-repository antes da fase 00.', 1
END

IF SCHEMA_ID(N'logs') IS NULL
BEGIN
    ;THROW 51002, N'Schema logs ausente: aplique 01-dba-repository antes da fase 00.', 1
END

-- controle de versão do schema: evita mistura de estruturas entre ambientes
IF OBJECT_ID(N'tools.baseline_schema_version', N'U') IS NULL
CREATE TABLE tools.baseline_schema_version
(
    schema_version  int             NOT NULL
  , applied_at_utc  datetime2(3)    NOT NULL
  , applied_by      sysname         NOT NULL
  , CONSTRAINT pk_baseline_schema_version PRIMARY KEY (schema_version)
)

IF EXISTS (SELECT 1 FROM tools.baseline_schema_version WHERE schema_version <> 1)
BEGIN
    ;THROW 51003, N'Versão de schema do baseline diferente de 1: migração necessária antes de continuar.', 1
END

-- catálogo: transforma o critério de escopo da fase em dado consultável
IF OBJECT_ID(N'tools.metric_catalog', N'U') IS NULL
CREATE TABLE tools.metric_catalog
(
    metric_key          varchar(40)     NOT NULL
  , metric_name         varchar(120)    NOT NULL
  , unit                varchar(20)     NOT NULL
  , metric_kind         varchar(8)      NOT NULL
  , metric_role         varchar(6)      NOT NULL
  , better_when         varchar(7)      NOT NULL
  , tolerance_pct       decimal(5,2)    NOT NULL
  , relevant_phases     varchar(40)     NOT NULL
  , source_object       varchar(150)    NOT NULL
  , min_major_version   tinyint         NOT NULL
  , is_active           bit             NOT NULL
  , notes               varchar(400)    NULL
  , CONSTRAINT pk_metric_catalog PRIMARY KEY (metric_key)
  , CONSTRAINT ck_metric_catalog_kind   CHECK (metric_kind IN ('GAUGE', 'COUNTER'))
  , CONSTRAINT ck_metric_catalog_role   CHECK (metric_role IN ('DELTA', 'INPUT'))
  , CONSTRAINT ck_metric_catalog_better CHECK (better_when IN ('LOWER', 'HIGHER', 'NEUTRAL'))
)

-- exclusões de wait: sem isso, ociosidade domina o total e esconde o diagnóstico
IF OBJECT_ID(N'tools.wait_type_exclusion', N'U') IS NULL
CREATE TABLE tools.wait_type_exclusion
(
    wait_type   varchar(60)     NOT NULL
  , reason      varchar(200)    NOT NULL
  , is_active   bit             NOT NULL
  , CONSTRAINT pk_wait_type_exclusion PRIMARY KEY (wait_type)
)

-- conjunto de captura: um ponto no tempo, selado ao final da carga
IF OBJECT_ID(N'tools.snapshot_set', N'U') IS NULL
CREATE TABLE tools.snapshot_set
(
    snapshot_set_id             int                 IDENTITY(1,1)   NOT NULL
  , set_uid                     uniqueidentifier    NOT NULL
  , instance_uid                uniqueidentifier    NOT NULL
  , instance_name               sysname             NOT NULL
  , machine_name                sysname             NULL
  , phase                       varchar(2)          NOT NULL
  , purpose                     varchar(6)          NOT NULL
  , captured_at_utc             datetime2(3)        NOT NULL
  , captured_at_local           datetimeoffset(3)   NOT NULL
  , sqlserver_start_time_utc    datetime2(3)        NULL
  , uptime_minutes              int                 NULL
  , product_version             varchar(64)         NULL
  , product_major               tinyint             NULL
  , engine_edition              tinyint             NULL
  , is_hadr_enabled             bit                 NULL
  , window_id                   int                 NULL
  , repo_commit                 varchar(40)         NULL
  , change_summary              varchar(400)        NULL
  , capture_source              varchar(128)        NULL
  , collector_login             sysname             NOT NULL
  , collector_host              sysname             NOT NULL
  , log_id                      bigint              NULL
  , is_valid                    bit                 NOT NULL
  , invalid_reason              varchar(300)        NULL
  , sealed_at_utc               datetime2(3)        NULL
  , created_at_utc              datetime2(3)        NOT NULL
  , CONSTRAINT pk_snapshot_set     PRIMARY KEY (snapshot_set_id)
  , CONSTRAINT uq_snapshot_set_uid UNIQUE (set_uid)
  , CONSTRAINT ck_set_phase        CHECK (phase IN ('00', '02', '03', '04', '05', '06', '07', '08', '09', '10'))
  , CONSTRAINT ck_set_purpose      CHECK (purpose IN ('BASE', 'POST', 'ADHOC'))
)

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'tools.snapshot_set') AND name = N'ix_snapshot_set_lookup')
CREATE INDEX ix_snapshot_set_lookup
    ON tools.snapshot_set (instance_uid, phase, purpose, captured_at_utc DESC)
    INCLUDE (is_valid, sealed_at_utc, window_id, uptime_minutes)

-- índice de apoio à purga por data
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'tools.snapshot_set') AND name = N'ix_snapshot_set_captured')
CREATE INDEX ix_snapshot_set_captured
    ON tools.snapshot_set (captured_at_utc)

-- janela pareada: início e fim do mesmo regime de carga
IF OBJECT_ID(N'tools.snapshot_window', N'U') IS NULL
CREATE TABLE tools.snapshot_window
(
    window_id           int             IDENTITY(1,1)   NOT NULL
  , instance_uid        uniqueidentifier    NOT NULL
  , phase               varchar(2)          NOT NULL
  , purpose             varchar(6)          NOT NULL
  , started_utc         datetime2(3)        NOT NULL
  , ended_utc           datetime2(3)        NULL
  , requested_minutes   int                 NOT NULL
  , observed_seconds    int                 NULL
  , start_set_id        int                 NULL
  , end_set_id          int                 NULL
  , is_restart_free     bit                 NULL
  , workload_note       varchar(400)        NULL
  , CONSTRAINT pk_snapshot_window PRIMARY KEY (window_id)
  , CONSTRAINT fk_window_start_set FOREIGN KEY (start_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
  , CONSTRAINT fk_window_end_set   FOREIGN KEY (end_set_id)   REFERENCES tools.snapshot_set (snapshot_set_id)
  , CONSTRAINT ck_window_minutes   CHECK (requested_minutes BETWEEN 1 AND 720)
  , CONSTRAINT ck_window_purpose   CHECK (purpose IN ('BASE', 'POST', 'ADHOC'))
)

-- resultado por etapa: a falha de uma etapa não interrompe as demais
IF OBJECT_ID(N'tools.snapshot_load_step', N'U') IS NULL
CREATE TABLE tools.snapshot_load_step
(
    snapshot_set_id int             NOT NULL
  , step_order      tinyint         NOT NULL
  , step_name       varchar(60)     NOT NULL
  , status          varchar(10)     NOT NULL
  , rows_affected   int             NULL
  , error_number    int             NULL
  , error_message   varchar(400)    NULL
  , duration_ms     int             NULL
  , CONSTRAINT pk_snapshot_load_step PRIMARY KEY (snapshot_set_id, step_order)
  , CONSTRAINT fk_load_step_set     FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
  , CONSTRAINT ck_load_step_status  CHECK (status IN ('OK', 'FALHA', 'IGNORADO', 'PENDENTE'))
)

-- erro por base: granularidade que o step não tem
IF OBJECT_ID(N'tools.snapshot_collection_error', N'U') IS NULL
CREATE TABLE tools.snapshot_collection_error
(
    error_id        bigint          IDENTITY(1,1)   NOT NULL
  , snapshot_set_id int             NOT NULL
  , step_name       varchar(60)     NOT NULL
  , database_name   sysname         NULL
  , error_number    int             NULL
  , error_message   varchar(400)    NULL
  , occurred_at_utc datetime2(3)    NOT NULL
  , CONSTRAINT pk_snapshot_collection_error PRIMARY KEY (error_id)
  , CONSTRAINT fk_collection_error_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'tools.snapshot_collection_error') AND name = N'ix_collection_error_set')
CREATE INDEX ix_collection_error_set
    ON tools.snapshot_collection_error (snapshot_set_id, step_name)

-- ============================================================
-- Métricas de estado (medidores)
-- ============================================================
IF OBJECT_ID(N'tools.instance_inventory', N'U') IS NULL
CREATE TABLE tools.instance_inventory
(
    snapshot_set_id         int             NOT NULL
  , server_name             sysname         NOT NULL
  , machine_name            sysname         NULL
  , is_clustered            bit             NULL
  , is_hadr_enabled         bit             NULL
  , hadr_role               varchar(60)     NULL
  , product_version         varchar(64)     NULL
  , product_level           varchar(64)     NULL
  , product_major           tinyint         NULL
  , engine_edition          tinyint         NULL
  , edition                 varchar(128)    NULL
  , collation_name          varchar(128)    NULL
  , cpu_count               int             NULL
  , scheduler_count         int             NULL
  , hyperthread_ratio       int             NULL
  , physical_memory_mb      int             NULL
  , committed_target_mb     bigint          NULL
  , virtual_machine_type    varchar(60)     NULL
  , instant_file_init       varchar(3)      NULL
  , uptime_minutes          int             NULL
  , status                  varchar(10)     NOT NULL
  , CONSTRAINT pk_instance_inventory PRIMARY KEY (snapshot_set_id)
  , CONSTRAINT fk_inst_inv_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF OBJECT_ID(N'tools.instance_parameter_snapshot', N'U') IS NULL
CREATE TABLE tools.instance_parameter_snapshot
(
    snapshot_set_id     int             NOT NULL
  , parameter_name      sysname         NOT NULL
  , value_in_use        nvarchar(256)   NULL
  , value_num           decimal(38,4)   NULL
  , value_configured    nvarchar(256)   NULL
  , minimum             nvarchar(64)    NULL
  , maximum             nvarchar(64)    NULL
  , is_dynamic          bit             NULL
  , is_advanced         bit             NULL
  , status              varchar(10)     NOT NULL
  , CONSTRAINT pk_instance_parameter_snapshot PRIMARY KEY (snapshot_set_id, parameter_name)
  , CONSTRAINT fk_inst_par_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF OBJECT_ID(N'tools.database_inventory', N'U') IS NULL
CREATE TABLE tools.database_inventory
(
    snapshot_set_id                 int             NOT NULL
  , database_id                     int             NOT NULL
  , database_name                   sysname         NOT NULL
  , state_desc                      varchar(60)     NULL
  , recovery_model_desc             varchar(12)     NULL
  , compatibility_level             tinyint         NULL
  , collation_name                  varchar(128)    NULL
  , is_read_committed_snapshot_on   bit             NULL
  , snapshot_isolation_state_desc   varchar(60)     NULL
  , page_verify_option_desc         varchar(30)     NULL
  , is_query_store_on               bit             NULL
  , is_auto_close_on                bit             NULL
  , is_auto_shrink_on               bit             NULL
  , is_read_only                    bit             NULL
  , log_reuse_wait_desc             varchar(60)     NULL
  , status                          varchar(10)     NOT NULL
  , CONSTRAINT pk_database_inventory PRIMARY KEY (snapshot_set_id, database_id)
  , CONSTRAINT fk_db_inv_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF OBJECT_ID(N'tools.storage_inventory', N'U') IS NULL
CREATE TABLE tools.storage_inventory
(
    snapshot_set_id   int             NOT NULL
  , database_id       int             NOT NULL
  , database_name     sysname         NULL
  , file_id           int             NOT NULL
  , logical_name      sysname         NOT NULL
  , physical_name     varchar(512)    NULL
  , type_desc         varchar(10)     NULL
  , size_mb           decimal(18,2)   NULL
  , max_size_mb       decimal(18,2)   NULL
  , growth_mb         decimal(18,2)   NULL
  , is_percent_growth bit             NULL
  , vlf_count         int             NULL
  , volume_id         varchar(512)    NULL
  , volume_free_mb    decimal(18,2)   NULL
  , volume_status     varchar(10)     NOT NULL
  , status            varchar(10)     NOT NULL
  , CONSTRAINT pk_storage_inventory PRIMARY KEY (snapshot_set_id, database_id, file_id)
  , CONSTRAINT fk_storage_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF OBJECT_ID(N'tools.tempdb_inventory', N'U') IS NULL
CREATE TABLE tools.tempdb_inventory
(
    snapshot_set_id      int             NOT NULL
  , file_id              int             NOT NULL
  , logical_name         sysname         NOT NULL
  , physical_name        varchar(512)    NULL
  , type_desc            varchar(10)     NULL
  , size_mb              decimal(18,2)   NULL
  , growth_mb            decimal(18,2)   NULL
  , is_percent_growth    bit             NULL
  , used_mb              decimal(18,2)   NULL
  , free_mb              decimal(18,2)   NULL
  , file_count           int             NULL
  , version_store_mb     decimal(18,2)   NULL
  , user_object_mb       decimal(18,2)   NULL
  , internal_object_mb   decimal(18,2)   NULL
  , status               varchar(10)     NOT NULL
  , CONSTRAINT pk_tempdb_inventory PRIMARY KEY (snapshot_set_id, file_id)
  , CONSTRAINT fk_tempdb_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF OBJECT_ID(N'tools.index_inventory', N'U') IS NULL
CREATE TABLE tools.index_inventory
(
    snapshot_set_id              int             NOT NULL
  , database_id                 int             NOT NULL
  , database_name               sysname         NULL
  , object_id                   int             NOT NULL
  , index_id                    int             NOT NULL
  , object_name                 sysname         NULL
  , index_name                  sysname         NULL
  , index_type_desc             varchar(60)     NULL
  , is_unique                   bit             NULL
  , is_primary_key              bit             NULL
  , is_disabled                 bit             NULL
  , fill_factor                 tinyint         NULL
  , row_count                   bigint          NULL
  , page_count                  bigint          NULL
  , user_seeks                  bigint          NULL
  , user_scans                  bigint          NULL
  , user_lookups                bigint          NULL
  , user_updates                bigint          NULL
  , last_user_seek              datetime        NULL
  , last_user_scan              datetime        NULL
  , last_user_lookup            datetime        NULL
  , last_user_update            datetime        NULL
  , avg_fragmentation_in_percent decimal(9,4)   NULL
  , status                      varchar(10)     NULL
  , CONSTRAINT pk_index_inventory PRIMARY KEY (snapshot_set_id, database_id, object_id, index_id)
  , CONSTRAINT fk_index_inv_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF OBJECT_ID(N'tools.statistics_inventory', N'U') IS NULL
CREATE TABLE tools.statistics_inventory
(
    snapshot_set_id        int             NOT NULL
  , database_id            int             NOT NULL
  , database_name          sysname         NULL
  , object_id              int             NOT NULL
  , stats_id               int             NOT NULL
  , object_name            sysname         NULL
  , stats_name             sysname         NULL
  , last_updated           datetime        NULL
  , rows                   bigint          NULL
  , rows_sampled           bigint          NULL
  , modification_counter   bigint          NULL
  , no_recompute          bit             NULL
  , is_incremental        bit             NULL
  , status                 varchar(10)     NULL
  , CONSTRAINT pk_statistics_inventory PRIMARY KEY (snapshot_set_id, database_id, object_id, stats_id)
  , CONSTRAINT fk_stats_inv_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

-- ============================================================
-- Métricas de fluxo (contadores cumulativos)
-- ============================================================
IF OBJECT_ID(N'tools.wait_stats_snapshot', N'U') IS NULL
CREATE TABLE tools.wait_stats_snapshot
(
    snapshot_set_id      int             NOT NULL
  , wait_type            varchar(60)     NOT NULL
  , waiting_tasks_count  bigint          NULL
  , wait_time_ms         bigint          NULL
  , signal_wait_time_ms  bigint          NULL
  , max_wait_time_ms     bigint          NULL
  , CONSTRAINT pk_wait_stats_snapshot PRIMARY KEY (snapshot_set_id, wait_type)
  , CONSTRAINT fk_wait_stats_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

IF OBJECT_ID(N'tools.file_io_snapshot', N'U') IS NULL
CREATE TABLE tools.file_io_snapshot
(
    snapshot_set_id       int             NOT NULL
  , database_id           int             NOT NULL
  , file_id               int             NOT NULL
  , sample_ms             bigint          NULL
  , num_of_reads          bigint          NULL
  , num_of_bytes_read     bigint          NULL
  , io_stall_read_ms      bigint          NULL
  , num_of_writes         bigint          NULL
  , num_of_bytes_written  bigint          NULL
  , io_stall_write_ms     bigint          NULL
  , CONSTRAINT pk_file_io_snapshot PRIMARY KEY (snapshot_set_id, database_id, file_id)
  , CONSTRAINT fk_file_io_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

-- histograma de custo estimado: métrica de ENTRADA da decisão de CTFP e MAXDOP
IF OBJECT_ID(N'tools.plan_cache_cost_histogram', N'U') IS NULL
CREATE TABLE tools.plan_cache_cost_histogram
(
    snapshot_set_id      int             NOT NULL
  , bucket_order         tinyint         NOT NULL
  , bucket_label         varchar(20)     NOT NULL
  , cost_from            decimal(18,4)   NOT NULL
  , cost_to              decimal(18,4)   NULL
  , statements           int             NOT NULL
  , total_elapsed_ms     bigint          NULL
  , max_cost             decimal(18,4)   NULL
  , sampled_statements   int             NOT NULL
  , is_sampled           bit             NOT NULL
  , CONSTRAINT pk_plan_cache_cost_histogram PRIMARY KEY (snapshot_set_id, bucket_order)
  , CONSTRAINT fk_plan_cost_set FOREIGN KEY (snapshot_set_id) REFERENCES tools.snapshot_set (snapshot_set_id)
)

-- ============================================================
-- Evidência: autossuficiente, sobrevive à purga do dado bruto
-- ============================================================
IF OBJECT_ID(N'tools.baseline_comparison', N'U') IS NULL
CREATE TABLE tools.baseline_comparison
(
    comparison_id        bigint              IDENTITY(1,1)   NOT NULL
  , comparison_run_id    uniqueidentifier    NOT NULL
  , instance_uid         uniqueidentifier    NOT NULL
  , phase                varchar(2)          NOT NULL
  , before_set_id        int                 NOT NULL
  , after_set_id         int                 NOT NULL
  , before_captured_utc  datetime2(3)        NOT NULL
  , after_captured_utc   datetime2(3)        NOT NULL
  , restart_detected     bit                 NOT NULL
  , metric_key           varchar(40)         NOT NULL
  , entity_name          varchar(300)        NOT NULL
  , unit                 varchar(20)         NULL
  , comparison_basis     varchar(6)          NOT NULL
  , before_value         decimal(38,4)       NULL
  , after_value          decimal(38,4)       NULL
  , delta                decimal(38,4)       NULL
  , delta_pct            decimal(18,4)       NULL
  , elapsed_seconds      int                 NULL
  , verdict              varchar(12)         NOT NULL
  , reason               varchar(200)        NULL
  , computed_at_utc      datetime2(3)        NOT NULL
  , CONSTRAINT pk_baseline_comparison PRIMARY KEY (comparison_id)
  , CONSTRAINT fk_bc_metric CHECK (metric_key <> N'')
  , CONSTRAINT ck_bc_basis   CHECK (comparison_basis IN ('RATE', 'VALUE'))
  , CONSTRAINT ck_bc_verdict CHECK (verdict IN ('MELHOROU', 'PIOROU', 'ALTERADO', 'SEM_MUDANCA', 'INCONCLUSIVO'))
)

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'tools.baseline_comparison') AND name = N'ix_bc_run')
CREATE INDEX ix_bc_run
    ON tools.baseline_comparison (comparison_run_id, phase, verdict)

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'tools.baseline_comparison') AND name = N'ix_bc_computed')
CREATE INDEX ix_bc_computed
    ON tools.baseline_comparison (computed_at_utc)

-- ============================================================
-- Configuração operacional: job lê daqui, não do job step
-- ============================================================
IF OBJECT_ID(N'tools.baseline_job_config', N'U') IS NULL
CREATE TABLE tools.baseline_job_config
(
    config_id                  tinyint         NOT NULL
  , capture_mode               varchar(8)      NOT NULL
  , phase                      varchar(2)      NOT NULL
  , purpose                    varchar(6)      NOT NULL
  , window_minutes             int             NOT NULL
  , repo_commit                varchar(40)     NULL
  , workload_note              varchar(400)    NULL
  , is_enabled                 bit             NOT NULL
  , detail_retention_days      int             NOT NULL
  , step_retention_days        int             NOT NULL
  , comparison_retention_days  int             NOT NULL
  , set_retention_days         int             NOT NULL
  , purge_batch_size           int             NOT NULL
  , updated_at_utc             datetime2(3)    NOT NULL
  , updated_by                 sysname         NOT NULL
  , CONSTRAINT pk_baseline_job_config PRIMARY KEY (config_id)
  , CONSTRAINT ck_job_config_single   CHECK (config_id = 1)
  , CONSTRAINT ck_job_config_mode     CHECK (capture_mode IN ('WINDOW', 'SNAPSHOT'))
)

IF NOT EXISTS (SELECT 1 FROM tools.baseline_job_config WHERE config_id = 1)
INSERT INTO tools.baseline_job_config
(
    config_id
  , capture_mode
  , phase
  , purpose
  , window_minutes
  , repo_commit
  , workload_note
  , is_enabled
  , detail_retention_days
  , step_retention_days
  , comparison_retention_days
  , set_retention_days
  , purge_batch_size
  , updated_at_utc
  , updated_by
)
VALUES
(
    1
  , 'WINDOW'
  , '00'
  , 'BASE'
  , 30
  , NULL
  , N'janela de referencia diaria'
  , 1
  , 90
  , 180
  , 730
  , 730
  , 5000
  , SYSUTCDATETIME()
  , SUSER_SNAME()
)

-- ============================================================
-- Views normalizadas: contador e medidor nunca compartilham forma
-- ============================================================
IF OBJECT_ID(N'tools.v_snapshot_counter', N'V') IS NULL
EXEC (N'
CREATE VIEW tools.v_snapshot_counter
AS
SELECT
    w.snapshot_set_id
  , CAST(''wait_stats'' AS varchar(40)) AS metric_key
  , CAST(w.wait_type AS varchar(300)) AS entity_name
  , CAST(CASE WHEN w.wait_time_ms > w.signal_wait_time_ms THEN w.wait_time_ms - w.signal_wait_time_ms ELSE 0 END AS decimal(38,4)) AS value
FROM tools.wait_stats_snapshot AS w
WHERE NOT EXISTS
(
    SELECT 1
    FROM tools.wait_type_exclusion AS e
    WHERE e.is_active = 1
      AND e.wait_type = w.wait_type
)

UNION ALL

SELECT
    f.snapshot_set_id
  , CAST(''file_io_stall'' AS varchar(40))
  , CAST(CONCAT(f.database_id, N'':'', f.file_id) AS varchar(300))
  , CAST(ISNULL(f.io_stall_read_ms, 0) + ISNULL(f.io_stall_write_ms, 0) AS decimal(38,4))
FROM tools.file_io_snapshot AS f

UNION ALL

SELECT
    i.snapshot_set_id
  , CAST(''index_reads'' AS varchar(40))
  , CAST(CONCAT(i.database_id, N'':'', i.object_id, N'':'', i.index_id) AS varchar(300))
  , CAST(ISNULL(i.user_seeks, 0) + ISNULL(i.user_scans, 0) + ISNULL(i.user_lookups, 0) AS decimal(38,4))
FROM tools.index_inventory AS i

UNION ALL

SELECT
    i.snapshot_set_id
  , CAST(''index_writes'' AS varchar(40))
  , CAST(CONCAT(i.database_id, N'':'', i.object_id, N'':'', i.index_id) AS varchar(300))
  , CAST(ISNULL(i.user_updates, 0) AS decimal(38,4))
FROM tools.index_inventory AS i;
')

IF OBJECT_ID(N'tools.v_snapshot_gauge', N'V') IS NULL
EXEC (N'
CREATE VIEW tools.v_snapshot_gauge
AS
SELECT
    p.snapshot_set_id
  , CAST(''instance_parameter'' AS varchar(40)) AS metric_key
  , CAST(p.parameter_name AS varchar(300)) AS entity_name
  , p.value_num AS value
FROM tools.instance_parameter_snapshot AS p
WHERE p.status = ''OK''
  AND p.value_num IS NOT NULL

UNION ALL

SELECT
    t.snapshot_set_id
  , CAST(''tempdb_size'' AS varchar(40))
  , CAST(t.logical_name AS varchar(300))
  , t.size_mb
FROM tools.tempdb_inventory AS t

UNION ALL

SELECT
    t.snapshot_set_id
  , CAST(''tempdb_free'' AS varchar(40))
  , CAST(t.logical_name AS varchar(300))
  , t.free_mb
FROM tools.tempdb_inventory AS t

UNION ALL

SELECT
    s.snapshot_set_id
  , CAST(''file_size'' AS varchar(40))
  , CAST(s.logical_name AS varchar(300))
  , s.size_mb
FROM tools.storage_inventory AS s

UNION ALL

SELECT
    s.snapshot_set_id
  , CAST(''file_vlf'' AS varchar(40))
  , CAST(s.logical_name AS varchar(300))
  , CAST(s.vlf_count AS decimal(38,4))
FROM tools.storage_inventory AS s

UNION ALL

SELECT
    s.snapshot_set_id
  , CAST(''volume_free'' AS varchar(40))
  , CAST(s.volume_id AS varchar(300))
  , s.volume_free_mb
FROM tools.storage_inventory AS s
WHERE s.volume_id IS NOT NULL

UNION ALL

SELECT
    i.snapshot_set_id
  , CAST(''index_fragmentation'' AS varchar(40))
  , CAST(CONCAT(i.database_id, N'':'', i.object_id, N'':'', i.index_id) AS varchar(300))
  , i.avg_fragmentation_in_percent
FROM tools.index_inventory AS i
WHERE i.page_count >= 1000

UNION ALL

SELECT
    s.snapshot_set_id
  , CAST(''stats_modifications'' AS varchar(40))
  , CAST(CONCAT(s.database_id, N'':'', s.object_id, N'':'', s.stats_id) AS varchar(300))
  , CAST(ISNULL(s.modification_counter, 0) AS decimal(38,4))
FROM tools.statistics_inventory AS s;
')

-- ============================================================
-- Semente do catálogo: contrato de escopo por fase
-- ============================================================
INSERT INTO tools.metric_catalog
(
    metric_key
  , metric_name
  , unit
  , metric_kind
  , metric_role
  , better_when
  , tolerance_pct
  , relevant_phases
  , source_object
  , min_major_version
  , is_active
  , notes
)
SELECT
    v.metric_key
  , v.metric_name
  , v.unit
  , v.metric_kind
  , v.metric_role
  , v.better_when
  , v.tolerance_pct
  , v.relevant_phases
  , v.source_object
  , v.min_major_version
  , 1
  , v.notes
FROM
(
    VALUES
        ('instance_parameter', 'Parametro de configuracao da instancia', 'valor', 'GAUGE', 'DELTA', 'NEUTRAL', CAST(0.00 AS decimal(5,2)), ',02,03,04,07,', 'sys.configurations', CAST(11 AS tinyint), CAST(NULL AS varchar(400)))
      , ('instance_identity', 'Identidade e versao da instancia', 'valor', 'GAUGE', 'INPUT', 'NEUTRAL', CAST(0.00 AS decimal(5,2)), ',00,', 'sys.dm_os_sys_info', CAST(11 AS tinyint), 'Ancoragem: muda por upgrade ou rename.')
      , ('file_size', 'Tamanho de arquivo de dados e log', 'MB', 'GAUGE', 'DELTA', 'NEUTRAL', CAST(5.00 AS decimal(5,2)), ',03,04,', 'sys.master_files', CAST(11 AS tinyint), CAST(NULL AS varchar(400)))
      , ('file_vlf', 'Contagem de VLF por log', 'VLF', 'GAUGE', 'DELTA', 'LOWER', CAST(10.00 AS decimal(5,2)), ',04,', 'sys.dm_db_log_info', CAST(14 AS tinyint), 'DMV disponivel a partir de 2016 SP2.')
      , ('volume_free', 'Espaco livre no volume', 'MB', 'GAUGE', 'DELTA', 'HIGHER', CAST(5.00 AS decimal(5,2)), ',04,', 'sys.dm_os_volume_stats', CAST(11 AS tinyint), 'Pode falhar no Linux: registrar IGNORADO.')
      , ('tempdb_size', 'Tamanho de arquivo do tempdb', 'MB', 'GAUGE', 'DELTA', 'NEUTRAL', CAST(5.00 AS decimal(5,2)), ',03,', 'sys.master_files', CAST(11 AS tinyint), CAST(NULL AS varchar(400)))
      , ('tempdb_free', 'Espaco livre no tempdb', 'MB', 'GAUGE', 'DELTA', 'HIGHER', CAST(10.00 AS decimal(5,2)), ',03,', 'FILEPROPERTY', CAST(11 AS tinyint), CAST(NULL AS varchar(400)))
      , ('index_fragmentation', 'Fragmentacao media de indice', '%', 'GAUGE', 'DELTA', 'LOWER', CAST(10.00 AS decimal(5,2)), ',05,', 'sys.dm_db_index_physical_stats', CAST(11 AS tinyint), 'Apenas indices com 1000 paginas ou mais.')
      , ('stats_modifications', 'Modificacoes pendentes de atualizacao', 'linhas', 'GAUGE', 'DELTA', 'LOWER', CAST(10.00 AS decimal(5,2)), ',05,', 'sys.dm_db_stats_properties', CAST(11 AS tinyint), 'Zera quando a estatistica e atualizada: tratado como medidor.')
      , ('wait_stats', 'Espera de recurso sem signal wait', 'ms', 'COUNTER', 'DELTA', 'LOWER', CAST(10.00 AS decimal(5,2)), ',02,06,', 'sys.dm_os_wait_stats', CAST(11 AS tinyint), 'Cumulativo desde o restart.')
      , ('file_io_stall', 'Latencia de I/O acumulada por arquivo', 'ms', 'COUNTER', 'DELTA', 'LOWER', CAST(10.00 AS decimal(5,2)), ',03,04,', 'sys.dm_io_virtual_file_stats', CAST(11 AS tinyint), 'Inicializado no start do servico.')
      , ('index_reads', 'Leituras acumuladas por indice', 'leituras', 'COUNTER', 'DELTA', 'NEUTRAL', CAST(10.00 AS decimal(5,2)), ',05,', 'sys.dm_db_index_usage_stats', CAST(11 AS tinyint), CAST(NULL AS varchar(400)))
      , ('index_writes', 'Escritas acumuladas por indice', 'escritas', 'COUNTER', 'DELTA', 'NEUTRAL', CAST(10.00 AS decimal(5,2)), ',05,', 'sys.dm_db_index_usage_stats', CAST(11 AS tinyint), CAST(NULL AS varchar(400)))
      , ('plan_cache_cost', 'Histograma de custo estimado em cache', 'faixa', 'GAUGE', 'INPUT', 'NEUTRAL', CAST(0.00 AS decimal(5,2)), ',02,06,', 'sys.dm_exec_query_stats', CAST(11 AS tinyint), 'Entrada da simulacao de CTFP e MAXDOP.')
) AS v
(
    metric_key
  , metric_name
  , unit
  , metric_kind
  , metric_role
  , better_when
  , tolerance_pct
  , relevant_phases
  , source_object
  , min_major_version
  , notes
)
WHERE NOT EXISTS
(
    SELECT 1
    FROM tools.metric_catalog AS c
    WHERE c.metric_key = v.metric_key
)

-- ============================================================
-- Semente de exclusao de waits: perfil de partida, validar por ambiente
-- ============================================================
INSERT INTO tools.wait_type_exclusion
(
    wait_type
  , reason
  , is_active
)
SELECT
    v.wait_type
  , v.reason
  , 1
FROM
(
    VALUES
        ('BROKER_TASK_STOP', 'Service Broker ocioso')
      , ('BROKER_TO_FLUSH', 'Service Broker ocioso')
      , ('CHECKPOINT_QUEUE', 'Thread de checkpoint ociosa')
      , ('CLR_AUTO_EVENT', 'Idle CLR')
      , ('CLR_MANUAL_EVENT', 'Idle CLR')
      , ('CLR_SEMAPHORE', 'Idle CLR')
      , ('DIRTY_PAGE_POLL', 'Coleta periodica de paginas sujas')
      , ('DISPATCHER_QUEUE_SEMAPHORE', 'Aguardando trabalho')
      , ('LAZYWRITER_SLEEP', 'Lazy writer ocioso')
      , ('LOGMGR_QUEUE', 'Log manager ocioso')
      , ('PREEMPTIVE_OS_AUTHENTICATIONOPS', 'Chamada de SO preemptiva')
      , ('PREEMPTIVE_OS_WAITFORSINGLEOBJECT', 'Chamada de SO preemptiva')
      , ('REQUEST_FOR_DEADLOCK_SEARCH', 'Monitor de deadlock')
      , ('SERVER_IDLE_CHECK', 'Verificacao de idle')
      , ('SLEEP_BPOOL_FLUSH', 'Buffer pool ocioso')
      , ('SLEEP_DBSTARTUP', 'Startup de base')
      , ('SLEEP_MASTERDBSTARTUP', 'Startup de master')
      , ('SLEEP_TASK', 'Thread ociosa')
      , ('SLEEP_TEMPDBSTARTUP', 'Startup de tempdb')
      , ('SQLTRACE_BUFFER_FLUSH', 'Flush de trace')
      , ('SQLTRACE_INCREMENTAL_FLUSH_SLEEP', 'Flush de trace')
      , ('WAITFOR', 'WAITFOR explicito')
      , ('XE_DISPATCHER_WAIT', 'Extended Events ocioso')
      , ('XE_TIMER_EVENT', 'Extended Events ocioso')
) AS v (wait_type, reason)
WHERE NOT EXISTS
(
    SELECT 1
    FROM tools.wait_type_exclusion AS e
    WHERE e.wait_type = v.wait_type
)

-- selo de versão do schema
IF NOT EXISTS (SELECT 1 FROM tools.baseline_schema_version)
INSERT INTO tools.baseline_schema_version
(
    schema_version
  , applied_at_utc
  , applied_by
)
VALUES
(
    1
  , SYSUTCDATETIME()
  , SUSER_SNAME()
)
GO
