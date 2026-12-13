/*
 *
    OBJETIVO: orquestrar a captura do baseline: criar o conjunto, executar cada
              collector em TRY/CATCH proprio, selar o conjunto e registrar janelas
              pareadas para contadores cumulativos.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/t-sql/language-elements/try-catch-transact-sql
    https://learn.microsoft.com/sql/t-sql/language-elements/waitfor-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-wait-stats-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

-- identidade estavel da instancia: nome sem dominio, para sobreviver a rename de host
CREATE OR ALTER FUNCTION tools.fn_instance_uid ()
RETURNS uniqueidentifier
AS
BEGIN
    DECLARE @key nvarchar(400)

    SET @key = LOWER(LTRIM(RTRIM(CONVERT(nvarchar(256), SERVERPROPERTY('ServerName')))))

    SET @key = CASE WHEN CHARINDEX(N'\', @key) > 0
                    THEN RIGHT(@key, LEN(@key) - CHARINDEX(N'\', @key))
                    ELSE @key
               END

    RETURN CONVERT(uniqueidentifier, HASHBYTES('MD5', @key))
END
GO

CREATE OR ALTER PROCEDURE tools.usp_run_step
    @snapshot_set_id int
  , @step_order      tinyint
  , @step_name       varchar(60)
  , @proc_name       sysname
  , @min_major       tinyint = 0
AS
BEGIN
    SET NOCOUNT ON

    DECLARE @t0 datetime2(3) = SYSUTCDATETIME()
          , @rows int = NULL
          , @sql nvarchar(400)
          , @major tinyint = CONVERT(tinyint, SERVERPROPERTY('ProductMajorVersion'))

    -- guarda de versao: recurso ausente vira IGNORADO, nunca erro fatal
    IF @major IS NULL OR @major < @min_major
    BEGIN
        INSERT INTO tools.snapshot_load_step
        (
            snapshot_set_id
          , step_order
          , step_name
          , status
          , error_message
          , duration_ms
        )
        VALUES
        (
            @snapshot_set_id
          , @step_order
          , @step_name
          , 'IGNORADO'
          , CONCAT('recurso indisponivel na versao ', ISNULL(CONVERT(varchar(10), @major), '?'))
          , DATEDIFF(MILLISECOND, @t0, SYSUTCDATETIME())
        )
        RETURN
    END

    -- collector ausente: registra PENDENTE em vez de falhar de forma opaca
    IF OBJECT_ID(@proc_name, N'P') IS NULL
    BEGIN
        INSERT INTO tools.snapshot_load_step
        (
            snapshot_set_id
          , step_order
          , step_name
          , status
          , error_message
          , duration_ms
        )
        VALUES
        (
            @snapshot_set_id
          , @step_order
          , @step_name
          , 'PENDENTE'
          , CONCAT('procedure ausente: ', @proc_name)
          , DATEDIFF(MILLISECOND, @t0, SYSUTCDATETIME())
        )
        RETURN
    END

    -- execucao isolada: falha de uma etapa nao interrompe o restante
    BEGIN TRY
        SET @sql = CONCAT(N'EXEC '
                        , QUOTENAME(PARSENAME(@proc_name, 2)), N'.'
                        , QUOTENAME(PARSENAME(@proc_name, 1))
                        , N' @snapshot_set_id = @sid')

        EXEC sys.sp_executesql @sql
             , N'@sid int'
             , @sid = @snapshot_set_id

        SET @rows = @@ROWCOUNT

        INSERT INTO tools.snapshot_load_step
        (
            snapshot_set_id
          , step_order
          , step_name
          , status
          , rows_affected
          , duration_ms
        )
        VALUES
        (
            @snapshot_set_id
          , @step_order
          , @step_name
          , 'OK'
          , @rows
          , DATEDIFF(MILLISECOND, @t0, SYSUTCDATETIME())
        )
    END TRY
    BEGIN CATCH
        INSERT INTO tools.snapshot_load_step
        (
            snapshot_set_id
          , step_order
          , step_name
          , status
          , error_number
          , error_message
          , duration_ms
        )
        VALUES
        (
            @snapshot_set_id
          , @step_order
          , @step_name
          , 'FALHA'
          , ERROR_NUMBER()
          , LEFT(ERROR_MESSAGE(), 400)
          , DATEDIFF(MILLISECOND, @t0, SYSUTCDATETIME())
        )
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE tools.usp_load_baseline
    @phase            varchar(2)        = '00'
  , @purpose          varchar(6)        = 'BASE'
  , @window_id        int               = NULL
  , @repo_commit      varchar(40)       = NULL
  , @change_summary   varchar(400)      = NULL
  , @instance_uid     uniqueidentifier  = NULL
  , @snapshot_set_id  int               = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON

    SET XACT_ABORT OFF

    DECLARE @now_utc         datetime2(3)       = SYSUTCDATETIME()
          , @now_local       datetimeoffset(3)  = SYSDATETIMEOFFSET()
          , @ms_ticks        bigint
          , @start_ticks     bigint
          , @uptime          int
          , @start_utc       datetime2(3)
          , @instance_name   sysname
          , @machine         sysname
          , @product_version varchar(64)
          , @product_major   tinyint
          , @engine_edition  tinyint
          , @is_hadr         bit
          , @step            tinyint = 0

    IF @phase NOT IN ('00', '02', '03', '04', '05', '06', '07', '08', '09', '10')
    BEGIN
        ;THROW 51004, N'@phase invalida: use 00 a 10.', 1
    END

    IF @purpose NOT IN ('BASE', 'POST', 'ADHOC')
    BEGIN
        ;THROW 51005, N'@purpose invalido: use BASE, POST ou ADHOC.', 1
    END

    -- relogio e identidade: uptime por ms_ticks evita dependencia de fuso do SO
    SELECT
        @ms_ticks = si.ms_ticks
      , @start_ticks = si.sqlserver_start_time_ms_ticks
      , @instance_name = CONVERT(sysname, SERVERPROPERTY('ServerName'))
      , @machine = CONVERT(sysname, SERVERPROPERTY('MachineName'))
      , @product_version = CONVERT(varchar(64), SERVERPROPERTY('ProductVersion'))
      , @product_major = CONVERT(tinyint, SERVERPROPERTY('ProductMajorVersion'))
      , @engine_edition = CONVERT(tinyint, SERVERPROPERTY('EngineEdition'))
      , @is_hadr = CONVERT(bit, SERVERPROPERTY('IsHadrEnabled'))
    FROM sys.dm_os_sys_info AS si

    SET @uptime = CASE WHEN @start_ticks IS NULL OR @ms_ticks IS NULL THEN NULL
                       ELSE CONVERT(int, (@ms_ticks - @start_ticks) / 60000)
                  END

    SET @start_utc = CASE WHEN @uptime IS NULL THEN NULL
                          ELSE DATEADD(MINUTE, -@uptime, @now_utc)
                     END

    SET @instance_uid = ISNULL(@instance_uid, tools.fn_instance_uid())

    -- abertura do conjunto: nasce aberto, so entra em comparacao depois de selado
    INSERT INTO tools.snapshot_set
    (
        instance_uid
      , instance_name
      , machine_name
      , phase
      , purpose
      , captured_at_utc
      , captured_at_local
      , sqlserver_start_time_utc
      , uptime_minutes
      , product_version
      , product_major
      , engine_edition
      , is_hadr_enabled
      , window_id
      , repo_commit
      , change_summary
      , capture_source
      , collector_login
      , collector_host
      , is_valid
      , created_at_utc
    )
    VALUES
    (
        @instance_uid
      , @instance_name
      , @machine
      , @phase
      , @purpose
      , @now_utc
      , @now_local
      , @start_utc
      , @uptime
      , @product_version
      , @product_major
      , @engine_edition
      , @is_hadr
      , @window_id
      , @repo_commit
      , @change_summary
      , APP_NAME()
      , SUSER_SNAME()
      , HOST_NAME()
      , 1
      , @now_utc
    )

    SET @snapshot_set_id = SCOPE_IDENTITY()

    -- etapa 1: identidade e capacidade da instancia
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'instance-inventory'
       , @proc_name = N'tools.usp_collect_instance_inventory'
       , @min_major = 13

    -- etapa 2: parametros de configuracao
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'instance-parameters'
       , @proc_name = N'tools.usp_collect_instance_parameters'
       , @min_major = 11

    -- etapa 3: inventario de bases
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'database-inventory'
       , @proc_name = N'tools.usp_collect_database_inventory'
       , @min_major = 13

    -- etapa 4: arquivos de dados e log
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'storage-inventory'
       , @proc_name = N'tools.usp_collect_storage_inventory'
       , @min_major = 11

    -- etapa 5: volume e espaco livre, isolado por poder falhar no Linux
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'volume-stats'
       , @proc_name = N'tools.usp_collect_volume_stats'
       , @min_major = 11

    -- etapa 6: tempdb
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'tempdb-inventory'
       , @proc_name = N'tools.usp_collect_tempdb_inventory'
       , @min_major = 11

    -- etapa 7: waits acumulados
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'wait-stats-snapshot'
       , @proc_name = N'tools.usp_collect_wait_stats'
       , @min_major = 11

    -- etapa 8: I/O acumulado por arquivo
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'file-io-stats'
       , @proc_name = N'tools.usp_collect_file_io'
       , @min_major = 11

    -- etapa 9: indices, com falha isolada por base
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'index-inventory'
       , @proc_name = N'tools.usp_collect_index_inventory'
       , @min_major = 11

    -- etapa 10: estatisticas, com falha isolada por base
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'statistics-inventory'
       , @proc_name = N'tools.usp_collect_statistics_inventory'
       , @min_major = 11

    -- etapa 11: histograma de custo, entrada da decisao de CTFP e MAXDOP
    SET @step = @step + 1

    EXEC tools.usp_run_step
         @snapshot_set_id = @snapshot_set_id
       , @step_order = @step
       , @step_name = 'plan-cache-cost'
       , @proc_name = N'tools.usp_collect_plan_cache_cost'
       , @min_major = 11

    -- selo: conjunto selado e imutavel e o unico que entra em comparacao
    UPDATE tools.snapshot_set
       SET sealed_at_utc = SYSUTCDATETIME()
     WHERE snapshot_set_id = @snapshot_set_id

    -- evidencia de execucao: o que passou, o que falhou e o que foi ignorado
    SELECT
        s.snapshot_set_id
      , s.set_uid
      , s.instance_name
      , s.phase
      , s.purpose
      , s.captured_at_utc
      , s.captured_at_local
      , s.uptime_minutes
      , s.sqlserver_start_time_utc
      , s.repo_commit
      , s.is_valid
      , s.sealed_at_utc
      , steps_ok = SUM(CASE WHEN st.status = 'OK' THEN 1 ELSE 0 END)
      , steps_failed = SUM(CASE WHEN st.status = 'FALHA' THEN 1 ELSE 0 END)
      , steps_ignored = SUM(CASE WHEN st.status = 'IGNORADO' THEN 1 ELSE 0 END)
      , steps_pending = SUM(CASE WHEN st.status = 'PENDENTE' THEN 1 ELSE 0 END)
    FROM tools.snapshot_set AS s
    LEFT JOIN tools.snapshot_load_step AS st
        ON st.snapshot_set_id = s.snapshot_set_id
    WHERE s.snapshot_set_id = @snapshot_set_id
    GROUP BY
        s.snapshot_set_id
      , s.set_uid
      , s.instance_name
      , s.phase
      , s.purpose
      , s.captured_at_utc
      , s.captured_at_local
      , s.uptime_minutes
      , s.sqlserver_start_time_utc
      , s.repo_commit
      , s.is_valid
      , s.sealed_at_utc

    SELECT
        st.step_order
      , st.step_name
      , st.status
      , st.rows_affected
      , st.error_number
      , st.error_message
      , st.duration_ms
    FROM tools.snapshot_load_step AS st
    WHERE st.snapshot_set_id = @snapshot_set_id
    ORDER BY
        st.step_order

    -- proximo passo explicito, derivado do resultado acima
    SELECT
        next_step = CASE WHEN EXISTS (SELECT 1 FROM tools.snapshot_load_step AS st
                                      WHERE st.snapshot_set_id = @snapshot_set_id
                                        AND st.status = 'FALHA')
                         THEN N'Revisar etapas com FALHA e tools.snapshot_collection_error antes de usar este conjunto.'
                         WHEN EXISTS (SELECT 1 FROM tools.snapshot_load_step AS st
                                      WHERE st.snapshot_set_id = @snapshot_set_id
                                        AND st.status = 'PENDENTE')
                         THEN N'Publicar os collectors ausentes: sem eles a comparacao fica incompleta.'
                         ELSE N'Conjunto selado e apto a comparacao.'
                    END
END
GO

CREATE OR ALTER PROCEDURE tools.usp_load_baseline_window
    @phase          varchar(2)        = '00'
  , @purpose        varchar(6)        = 'BASE'
  , @window_minutes int
  , @workload_note  varchar(400)      = NULL
  , @repo_commit    varchar(40)       = NULL
  , @change_summary varchar(400)      = NULL
  , @instance_uid   uniqueidentifier  = NULL
  , @start_set_id   int               = NULL OUTPUT
  , @end_set_id     int               = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON

    SET XACT_ABORT OFF

    IF @window_minutes < 1 OR @window_minutes > 720
    BEGIN
        ;THROW 51006, N'@window_minutes deve estar entre 1 e 720: WAITFOR DELAY aceita ate 24 horas.', 1
    END

    DECLARE @window_id       int
          , @started         datetime2(3) = SYSUTCDATETIME()
          , @delay           char(8)
          , @observed        int
          , @start_uptime    int
          , @end_uptime      int
          , @start_restart   datetime2(3)
          , @end_restart     datetime2(3)

    INSERT INTO tools.snapshot_window
    (
        instance_uid
      , phase
      , purpose
      , started_utc
      , requested_minutes
      , workload_note
    )
    VALUES
    (
        ISNULL(@instance_uid, tools.fn_instance_uid())
      , @phase
      , @purpose
      , @started
      , @window_minutes
      , @workload_note
    )

    SET @window_id = SCOPE_IDENTITY()

    -- captura de abertura da janela
    EXEC tools.usp_load_baseline
         @phase = @phase
       , @purpose = @purpose
       , @window_id = @window_id
       , @repo_commit = @repo_commit
       , @change_summary = @change_summary
       , @instance_uid = @instance_uid
       , @snapshot_set_id = @start_set_id OUTPUT

    SELECT
        @start_uptime = s.uptime_minutes
      , @start_restart = s.sqlserver_start_time_utc
    FROM tools.snapshot_set AS s
    WHERE s.snapshot_set_id = @start_set_id

    -- espera: a carga em execucao e bloqueante, por isso o job precisa de janela propria
    SET @delay = CONVERT(char(8), DATEADD(MINUTE, @window_minutes, CAST('00:00:00' AS time(0))), 108)

    WAITFOR DELAY @delay

    -- captura de fechamento da janela
    EXEC tools.usp_load_baseline
         @phase = @phase
       , @purpose = @purpose
       , @window_id = @window_id
       , @repo_commit = @repo_commit
       , @change_summary = @change_summary
       , @instance_uid = @instance_uid
       , @snapshot_set_id = @end_set_id OUTPUT

    SELECT
        @end_uptime = s.uptime_minutes
      , @end_restart = s.sqlserver_start_time_utc
    FROM tools.snapshot_set AS s
    WHERE s.snapshot_set_id = @end_set_id

    SET @observed = DATEDIFF(SECOND, @started, SYSUTCDATETIME())

    -- fechamento: registra se houve restart, que invalida qualquer taxa de contador
    UPDATE tools.snapshot_window
       SET start_set_id = @start_set_id
         , end_set_id = @end_set_id
         , ended_utc = SYSUTCDATETIME()
         , observed_seconds = @observed
         , is_restart_free = CASE WHEN @start_restart IS NULL OR @end_restart IS NULL THEN NULL
                                  WHEN @end_uptime >= @window_minutes THEN 1
                                  ELSE 0
                             END
     WHERE window_id = @window_id

    SELECT
        w.window_id
      , w.phase
      , w.purpose
      , w.started_utc
      , w.ended_utc
      , w.requested_minutes
      , w.observed_seconds
      , w.start_set_id
      , w.end_set_id
      , w.is_restart_free
      , w.workload_note
      , next_step = CASE WHEN w.is_restart_free = 0
                         THEN N'Restart dentro da janela: contadores foram zerados, taxa inconsistente.'
                         ELSE N'Janela pareada apta a comparacao de contadores.'
                    END
    FROM tools.snapshot_window AS w
    WHERE w.window_id = @window_id
END
GO

CREATE OR ALTER PROCEDURE tools.usp_baseline_job_capture
AS
BEGIN
    SET NOCOUNT ON

    DECLARE @mode      varchar(8)
          , @phase     varchar(2)
          , @purpose   varchar(6)
          , @minutes   int
          , @repo      varchar(40)
          , @note      varchar(400)
          , @enabled   bit
          , @instance  uniqueidentifier
          , @s0        int
          , @s1        int

    -- configuracao lida da tabela: job nao precisa ser editado por fase
    SELECT
        @mode = c.capture_mode
      , @phase = c.phase
      , @purpose = c.purpose
      , @minutes = c.window_minutes
      , @repo = c.repo_commit
      , @note = c.workload_note
      , @enabled = c.is_enabled
    FROM tools.baseline_job_config AS c
    WHERE c.config_id = 1

    IF ISNULL(@enabled, 0) = 0
    BEGIN
        PRINT N'Captura desabilitada em tools.baseline_job_config. Nada a executar.'
        RETURN
    END

    -- janela aberta ha mais de 24 horas indica carga interrompida
    IF EXISTS (SELECT 1 FROM tools.snapshot_window AS w
               WHERE w.ended_utc IS NULL
                 AND w.started_utc > DATEADD(HOUR, -24, SYSUTCDATETIME()))
    BEGIN
        ;THROW 51030, N'Ja existe janela de captura em andamento: aguarde o termino ou encerre manualmente.', 1
    END

    SET @instance = tools.fn_instance_uid()

    IF @mode = 'SNAPSHOT'
    BEGIN
        EXEC tools.usp_load_baseline
             @phase = @phase
           , @purpose = @purpose
           , @repo_commit = @repo
           , @change_summary = N'captura agendada sem janela'
           , @instance_uid = @instance
           , @snapshot_set_id = @s0 OUTPUT
        RETURN
    END

    EXEC tools.usp_load_baseline_window
         @phase = @phase
       , @purpose = @purpose
       , @window_minutes = @minutes
       , @workload_note = @note
       , @repo_commit = @repo
       , @change_summary = N'captura agendada em janela'
       , @instance_uid = @instance
       , @start_set_id = @s0 OUTPUT
       , @end_set_id = @s1 OUTPUT
END
GO

CREATE OR ALTER PROCEDURE tools.usp_set_baseline_job_config
    @capture_mode  varchar(8)   = NULL
  , @phase         varchar(2)   = NULL
  , @purpose       varchar(6)   = NULL
  , @window_minutes int         = NULL
  , @repo_commit   varchar(40)  = NULL
  , @workload_note varchar(400) = NULL
  , @is_enabled    bit          = NULL
AS
BEGIN
    SET NOCOUNT ON

    -- alteracao parcial: COALESCE preserva o que nao foi informado
    UPDATE tools.baseline_job_config
       SET capture_mode = COALESCE(@capture_mode, capture_mode)
         , phase = COALESCE(@phase, phase)
         , purpose = COALESCE(@purpose, purpose)
         , window_minutes = COALESCE(@window_minutes, window_minutes)
         , repo_commit = COALESCE(@repo_commit, repo_commit)
         , workload_note = COALESCE(@workload_note, workload_note)
         , is_enabled = COALESCE(@is_enabled, is_enabled)
         , updated_at_utc = SYSUTCDATETIME()
         , updated_by = SUSER_SNAME()
     WHERE config_id = 1

    SELECT
        c.config_id
      , c.capture_mode
      , c.phase
      , c.purpose
      , c.window_minutes
      , c.repo_commit
      , c.workload_note
      , c.is_enabled
      , c.detail_retention_days
      , c.comparison_retention_days
      , c.updated_at_utc
      , c.updated_by
    FROM tools.baseline_job_config AS c
    WHERE c.config_id = 1
END
GO
