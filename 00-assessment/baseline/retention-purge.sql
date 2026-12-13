/*
 *
    OBJETIVO: aplicar a politica de retencao do baseline, apagando dado bruto antigo
              e preservando a evidencia de comparacao pelo prazo definido.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/t-sql/statements/delete-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_purge_baseline
    @dry_run bit = 0
AS
BEGIN
    SET NOCOUNT ON

    SET XACT_ABORT OFF

    DECLARE @detail_days     int
          , @step_days       int
          , @comparison_days int
          , @set_days        int
          , @batch           int
          , @cutoff_detail   datetime2(3)
          , @cutoff_step     datetime2(3)
          , @cutoff_compare  datetime2(3)
          , @cutoff_set      datetime2(3)
          , @table           sysname
          , @sql             nvarchar(max)
          , @rows            int

    SELECT
        @detail_days = c.detail_retention_days
      , @step_days = c.step_retention_days
      , @comparison_days = c.comparison_retention_days
      , @set_days = c.set_retention_days
      , @batch = c.purge_batch_size
    FROM tools.baseline_job_config AS c
    WHERE c.config_id = 1

    SET @cutoff_detail = DATEADD(DAY, -@detail_days, SYSUTCDATETIME())
    SET @cutoff_step = DATEADD(DAY, -@step_days, SYSUTCDATETIME())
    SET @cutoff_compare = DATEADD(DAY, -@comparison_days, SYSUTCDATETIME())
    SET @cutoff_set = DATEADD(DAY, -@set_days, SYSUTCDATETIME())

    CREATE TABLE #purge_log
    (
        ordem       int             NOT NULL
      , objeto      sysname         NOT NULL
      , criterio    varchar(60)     NOT NULL
      , linhas      int             NULL
    )

    -- ========================================================
    -- Dado bruto: pesado, some primeiro
    -- ========================================================
    DECLARE @detail TABLE
    (
        ordem     int      NOT NULL
      , objeto    sysname  NOT NULL
    )

    INSERT INTO @detail
    (
        ordem
      , objeto
    )
    VALUES
        (1, N'wait_stats_snapshot')
      , (2, N'file_io_snapshot')
      , (3, N'plan_cache_cost_histogram')
      , (4, N'index_inventory')
      , (5, N'statistics_inventory')
      , (6, N'tempdb_inventory')
      , (7, N'storage_inventory')
      , (8, N'database_inventory')
      , (9, N'instance_parameter_snapshot')
      , (10, N'instance_inventory')

    DECLARE cur_detail CURSOR LOCAL FAST_FORWARD FOR
    SELECT
        d.objeto
    FROM @detail AS d
    ORDER BY
        d.ordem

    OPEN cur_detail

    FETCH NEXT FROM cur_detail INTO @table

    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF @dry_run = 0
        BEGIN
            SET @sql = N'DELETE TOP (@batch) t
                         FROM tools.' + QUOTENAME(@table) + N' AS t
                         INNER JOIN tools.snapshot_set AS s
                             ON s.snapshot_set_id = t.snapshot_set_id
                         WHERE s.captured_at_utc < @cutoff'

            EXEC sys.sp_executesql @sql
                 , N'@batch int, @cutoff datetime2(3)'
                 , @batch = @batch
                 , @cutoff = @cutoff_detail

            SET @rows = @@ROWCOUNT
        END
        ELSE
        BEGIN
            SET @sql = N'SELECT @rows = COUNT(*)
                         FROM tools.' + QUOTENAME(@table) + N' AS t
                         INNER JOIN tools.snapshot_set AS s
                             ON s.snapshot_set_id = t.snapshot_set_id
                         WHERE s.captured_at_utc < @cutoff'

            EXEC sys.sp_executesql @sql
                 , N'@rows int OUTPUT, @cutoff datetime2(3)'
                 , @rows = @rows OUTPUT
                 , @cutoff = @cutoff_detail
        END

        INSERT INTO #purge_log
        (
            ordem
          , objeto
          , criterio
          , linhas
        )
        VALUES
        (
            (SELECT d.ordem FROM @detail AS d WHERE d.objeto = @table)
          , @table
          , 'captured_at_utc < detalhe'
          , @rows
        )

        FETCH NEXT FROM cur_detail INTO @table
    END

    CLOSE cur_detail
    DEALLOCATE cur_detail

    -- ========================================================
    -- Erros de coleta e etapas: operacionais, prazo intermediario
    -- ========================================================
    IF @dry_run = 0
    BEGIN
        DELETE TOP (@batch) e
        FROM tools.snapshot_collection_error AS e
        INNER JOIN tools.snapshot_set AS s
            ON s.snapshot_set_id = e.snapshot_set_id
        WHERE s.captured_at_utc < @cutoff_step
    END

    INSERT INTO #purge_log
    (
        ordem
      , objeto
      , criterio
      , linhas
    )
    VALUES
    (
        20
      , N'snapshot_collection_error'
      , 'captured_at_utc < etapas'
      , @@ROWCOUNT
    )

    IF @dry_run = 0
    BEGIN
        DELETE TOP (@batch) st
        FROM tools.snapshot_load_step AS st
        INNER JOIN tools.snapshot_set AS s
            ON s.snapshot_set_id = st.snapshot_set_id
        WHERE s.captured_at_utc < @cutoff_step
    END

    INSERT INTO #purge_log
    (
        ordem
      , objeto
      , criterio
      , linhas
    )
    VALUES
    (
        21
      , N'snapshot_load_step'
      , 'captured_at_utc < etapas'
      , @@ROWCOUNT
    )

    -- ========================================================
    -- Evidencia: prazo longo, primeiro entre os dependentes do conjunto
    -- ========================================================
    IF @dry_run = 0
    BEGIN
        DELETE TOP (@batch) b
        FROM tools.baseline_comparison AS b
        WHERE b.computed_at_utc < @cutoff_compare
    END

    INSERT INTO #purge_log
    (
        ordem
      , objeto
      , criterio
      , linhas
    )
    VALUES
    (
        30
      , N'baseline_comparison'
      , 'computed_at_utc < comparacao'
      , @@ROWCOUNT
    )

    -- ========================================================
    -- Janelas antes dos conjuntos: a FK impede a ordem inversa
    -- ========================================================
    IF @dry_run = 0
    BEGIN
        DELETE TOP (@batch) w
        FROM tools.snapshot_window AS w
        WHERE ISNULL(w.ended_utc, w.started_utc) < @cutoff_set
          AND NOT EXISTS (SELECT 1 FROM tools.snapshot_set AS s WHERE s.window_id = w.window_id)
    END

    INSERT INTO #purge_log
    (
        ordem
      , objeto
      , criterio
      , linhas
    )
    VALUES
    (
        40
      , N'snapshot_window'
      , 'ended_utc < conjuntos'
      , @@ROWCOUNT
    )

    IF @dry_run = 0
    BEGIN
        DELETE TOP (@batch) s
        FROM tools.snapshot_set AS s
        WHERE s.captured_at_utc < @cutoff_set
          AND NOT EXISTS (SELECT 1 FROM tools.snapshot_window AS w WHERE w.start_set_id = s.snapshot_set_id)
          AND NOT EXISTS (SELECT 1 FROM tools.snapshot_window AS w WHERE w.end_set_id = s.snapshot_set_id)
    END

    INSERT INTO #purge_log
    (
        ordem
      , objeto
      , criterio
      , linhas
    )
    VALUES
    (
        41
      , N'snapshot_set'
      , 'captured_at_utc < conjuntos'
      , @@ROWCOUNT
    )

    -- evidencia da purga
    SELECT
        p.ordem
      , p.objeto
      , p.criterio
      , p.linhas
      , modo = CASE WHEN @dry_run = 1 THEN 'SIMULACAO' ELSE 'EXECUCAO' END
    FROM #purge_log AS p
    ORDER BY
        p.ordem

    SELECT
        proximo_passo = CASE WHEN @dry_run = 1
                             THEN N'Simulacao apenas: reexecutar com @dry_run = 0 para apagar.'
                             ELSE N'Se algum objeto ficou com linhas no limite do lote, executar novamente.'
                        END
END
GO
