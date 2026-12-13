/*
 *
    OBJETIVO: inventariar estatisticas com data da ultima atualizacao, amostragem e
              modificacoes pendentes, base de decisao da fase 05 e do job da fase 08.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-db-stats-properties-transact-sql
    https://learn.microsoft.com/sql/t-sql/statements/update-statistics-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_statistics_inventory
    @snapshot_set_id   int = NULL
  , @include_system_db bit = 0
AS
BEGIN
    SET NOCOUNT ON

    DECLARE @database_id int
          , @database_name sysname
          , @sql nvarchar(max)
          , @sql_wrapper nvarchar(max)

    CREATE TABLE #stat
    (
        database_id             int             NOT NULL
      , database_name           sysname         NULL
      , object_id               int             NOT NULL
      , stats_id                int             NOT NULL
      , object_name             sysname         NULL
      , stats_name              sysname         NULL
      , last_updated            datetime        NULL
      , rows                    bigint          NULL
      , rows_sampled            bigint          NULL
      , modification_counter    bigint          NULL
      , no_recompute            bit             NULL
      , is_incremental          bit             NULL
    )

    -- laço por base: sys.stats e database-scoped
    DECLARE cur_db CURSOR LOCAL FAST_FORWARD FOR
    SELECT
        d.database_id
      , d.name
    FROM sys.databases AS d
    WHERE d.state = 0
      AND HAS_DBACCESS(d.name) = 1
      AND
      (
          @include_system_db = 1
          OR d.database_id > 4
      )

    OPEN cur_db

    FETCH NEXT FROM cur_db INTO @database_id, @database_name

    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            SET @sql = N'
                INSERT INTO #stat
                (
                    database_id
                  , database_name
                  , object_id
                  , stats_id
                  , object_name
                  , stats_name
                  , last_updated
                  , rows
                  , rows_sampled
                  , modification_counter
                  , no_recompute
                  , is_incremental
                )
                SELECT
                    DB_ID()
                  , DB_NAME()
                  , s.object_id
                  , s.stats_id
                  , o.name
                  , s.name
                  , sp.last_updated
                  , sp.rows
                  , sp.rows_sampled
                  , sp.modification_counter
                  , s.no_recompute
                  , s.is_incremental
                FROM sys.stats AS s
                INNER JOIN sys.objects AS o
                    ON o.object_id = s.object_id
                OUTER APPLY sys.dm_db_stats_properties(s.object_id, s.stats_id) AS sp
                WHERE o.is_ms_shipped = 0
                  AND o.type = ''U'''
            
            -- Constrói o wrapper com QUOTENAME e executa via sp_executesql.
            SET @sql_wrapper = N'EXEC ' + QUOTENAME(@database_name)
                             + N'.sys.sp_executesql N'''
                             + REPLACE(@sql, N'''', N'''''')
                             + N''''

            EXEC sys.sp_executesql @sql_wrapper
        END TRY
        BEGIN CATCH
            -- falha por base registrada sem interromper a coleta
            INSERT INTO tools.snapshot_collection_error
            (
                snapshot_set_id
              , step_name
              , database_name
              , error_number
              , error_message
              , occurred_at_utc
            )
            VALUES
            (
                @snapshot_set_id
              , 'statistics-inventory'
              , @database_name
              , ERROR_NUMBER()
              , LEFT(ERROR_MESSAGE(), 400)
              , SYSUTCDATETIME()
            )
        END CATCH

        FETCH NEXT FROM cur_db INTO @database_id, @database_name
    END

    CLOSE cur_db
    DEALLOCATE cur_db

    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            s.database_name
          , s.object_name
          , s.stats_name
          , s.last_updated
          , s.rows
          , s.rows_sampled
          , s.modification_counter
          , s.no_recompute
          , s.is_incremental
        FROM #stat AS s
        ORDER BY
            s.modification_counter DESC
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica do consolidado
    INSERT INTO tools.statistics_inventory
    (
        snapshot_set_id
      , database_id
      , database_name
      , object_id
      , stats_id
      , object_name
      , stats_name
      , last_updated
      , rows
      , rows_sampled
      , modification_counter
      , no_recompute
      , is_incremental
      , status
    )
    SELECT
        @snapshot_set_id
      , s.database_id
      , s.database_name
      , s.object_id
      , s.stats_id
      , s.object_name
      , s.stats_name
      , s.last_updated
      , s.rows
      , s.rows_sampled
      , s.modification_counter
      , s.no_recompute
      , s.is_incremental
      , 'OK'
    FROM #stat AS s
END
GO
