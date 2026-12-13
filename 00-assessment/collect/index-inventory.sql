/*
 *
    OBJETIVO: inventariar indices com tamanho, uso acumulado e fragmentacao, base
              de decisao das fases 05 e 08, isolando falha por base.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-db-index-usage-stats-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-functions/sys-dm-db-index-physical-stats-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_index_inventory
    @snapshot_set_id      int = NULL
  , @include_system_db    bit = 0
AS
BEGIN
    SET NOCOUNT ON

    DECLARE @database_id int
          , @database_name sysname
          , @sql nvarchar(max)
          , @sql_wrapper nvarchar(max)

    CREATE TABLE #idx
    (
        database_id                     int             NOT NULL
      , database_name                   sysname         NULL
      , object_id                       int             NOT NULL
      , index_id                        int             NOT NULL
      , object_name                     sysname         NULL
      , index_name                      sysname         NULL
      , index_type_desc                 varchar(60)     NULL
      , is_unique                       bit             NULL
      , is_primary_key                  bit             NULL
      , is_disabled                     bit             NULL
      , fill_factor                     tinyint         NULL
      , row_count                       bigint          NULL
      , page_count                      bigint          NULL
      , user_seeks                      bigint          NULL
      , user_scans                      bigint          NULL
      , user_lookups                    bigint          NULL
      , user_updates                    bigint          NULL
      , last_user_seek                  datetime        NULL
      , last_user_scan                  datetime        NULL
      , last_user_lookup                datetime        NULL
      , last_user_update                datetime        NULL
      , avg_fragmentation_in_percent    decimal(9,4)    NULL
    )

    -- laço por base: fragmentacao e uso sao database-scoped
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
                INSERT INTO #idx
                (
                    database_id
                  , database_name
                  , object_id
                  , index_id
                  , object_name
                  , index_name
                  , index_type_desc
                  , is_unique
                  , is_primary_key
                  , is_disabled
                  , fill_factor
                  , row_count
                  , page_count
                  , user_seeks
                  , user_scans
                  , user_lookups
                  , user_updates
                  , last_user_seek
                  , last_user_scan
                  , last_user_lookup
                  , last_user_update
                  , avg_fragmentation_in_percent
                )
                SELECT
                    DB_ID()
                  , DB_NAME()
                  , p.object_id
                  , p.index_id
                  , o.name
                  , i.name
                  , i.type_desc
                  , i.is_unique
                  , i.is_primary_key
                  , i.is_disabled
                  , i.fill_factor
                  , SUM(p.row_count)
                  , SUM(p.page_count)
                  , MAX(u.user_seeks)
                  , MAX(u.user_scans)
                  , MAX(u.user_lookups)
                  , MAX(u.user_updates)
                  , MAX(u.last_user_seek)
                  , MAX(u.last_user_scan)
                  , MAX(u.last_user_lookup)
                  , MAX(u.last_user_update)
                  , CASE WHEN SUM(p.page_count) = 0 THEN NULL
                         ELSE SUM(ISNULL(p.avg_fragmentation_in_percent, 0) * p.page_count) / SUM(p.page_count)
                    END
                FROM sys.dm_db_index_physical_stats(DB_ID(), NULL, NULL, NULL, ''LIMITED'') AS p
                INNER JOIN sys.indexes AS i
                    ON i.object_id = p.object_id
                   AND i.index_id = p.index_id
                INNER JOIN sys.objects AS o
                    ON o.object_id = p.object_id
                LEFT JOIN sys.dm_db_index_usage_stats AS u
                    ON u.database_id = DB_ID()
                   AND u.object_id = p.object_id
                   AND u.index_id = p.index_id
                WHERE o.is_ms_shipped = 0
                GROUP BY
                    p.object_id
                  , p.index_id
                  , o.name
                  , i.name
                  , i.type_desc
                  , i.is_unique
                  , i.is_primary_key
                  , i.is_disabled
                  , i.fill_factor'
            
            -- Constrói o wrapper com QUOTENAME e executa via sp_executesql.
            SET @sql_wrapper = N'EXEC ' + QUOTENAME(@database_name)
                             + N'.sys.sp_executesql N'''
                             + REPLACE(@sql, N'''', N'''''')
                             + N''''

            EXEC sys.sp_executesql @sql_wrapper
        END TRY
        BEGIN CATCH
            -- base inacessivel ou corrompida nao interrompe as demais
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
              , 'index-inventory'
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

    -- modo ad hoc: devolve sem persistir
    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            i.database_name
          , i.object_name
          , i.index_name
          , i.index_type_desc
          , i.page_count
          , i.row_count
          , i.user_seeks
          , i.user_scans
          , i.user_lookups
          , i.user_updates
          , i.avg_fragmentation_in_percent
        FROM #idx AS i
        ORDER BY
            i.page_count DESC
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica do consolidado
    INSERT INTO tools.index_inventory
    (
        snapshot_set_id
      , database_id
      , database_name
      , object_id
      , index_id
      , object_name
      , index_name
      , index_type_desc
      , is_unique
      , is_primary_key
      , is_disabled
      , fill_factor
      , row_count
      , page_count
      , user_seeks
      , user_scans
      , user_lookups
      , user_updates
      , last_user_seek
      , last_user_scan
      , last_user_lookup
      , last_user_update
      , avg_fragmentation_in_percent
      , status
    )
    SELECT
        @snapshot_set_id
      , i.database_id
      , i.database_name
      , i.object_id
      , i.index_id
      , i.object_name
      , i.index_name
      , i.index_type_desc
      , i.is_unique
      , i.is_primary_key
      , i.is_disabled
      , i.fill_factor
      , i.row_count
      , i.page_count
      , i.user_seeks
      , i.user_scans
      , i.user_lookups
      , i.user_updates
      , i.last_user_seek
      , i.last_user_scan
      , i.last_user_lookup
      , i.last_user_update
      , i.avg_fragmentation_in_percent
      , 'OK'
    FROM #idx AS i
END
GO
