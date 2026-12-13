/*
 *
    OBJETIVO: inventariar arquivos do tempdb com tamanho, crescimento, ocupacao e
              consumo por tipo de objeto, insumo direto da fase 03.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-db-file-space-usage-transact-sql
    https://learn.microsoft.com/sql/relational-databases/databases/tempdb-database
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_tempdb_inventory
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    -- ocupacao do tempdb: a DMV so responde no contexto de tempdb
    CREATE TABLE #usage
    (
        file_id                 int             NOT NULL
      , version_store_mb        decimal(18,2)   NULL
      , user_object_mb          decimal(18,2)   NULL
      , internal_object_mb      decimal(18,2)   NULL
    )

    INSERT INTO #usage
    (
        file_id
      , version_store_mb
      , user_object_mb
      , internal_object_mb
    )
    EXEC tempdb.sys.sp_executesql N'
        SELECT
            u.file_id
          , CAST(u.version_store_reserved_page_count AS decimal(18,2)) * 8.0 / 1024.0
          , CAST(u.user_object_reserved_page_count AS decimal(18,2)) * 8.0 / 1024.0
          , CAST(u.internal_object_reserved_page_count AS decimal(18,2)) * 8.0 / 1024.0
        FROM sys.dm_db_file_space_usage AS u'

    -- modo ad hoc: leitura sem persistencia
    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            f.file_id
          , logical_name = f.name
          , physical_name = f.physical_name
          , type_desc = f.type_desc
          , size_mb = CAST(f.size AS decimal(18,2)) * 8.0 / 1024.0
          , growth_mb = CASE WHEN f.is_percent_growth = 1 THEN NULL
                             ELSE CAST(f.growth AS decimal(18,2)) * 8.0 / 1024.0
                        END
          , is_percent_growth = f.is_percent_growth
          , used_mb = CAST(FILEPROPERTY(f.name, 'SpaceUsed') AS decimal(18,2)) * 8.0 / 1024.0
          , free_mb = CAST(f.size AS decimal(18,2)) * 8.0 / 1024.0 - CAST(FILEPROPERTY(f.name, 'SpaceUsed') AS decimal(18,2)) * 8.0 / 1024.0
          , file_count = COUNT(*) OVER ()
          , version_store_mb = u.version_store_mb
          , user_object_mb = u.user_object_mb
          , internal_object_mb = u.internal_object_mb
        FROM sys.master_files AS f
        LEFT JOIN #usage AS u
            ON u.file_id = f.file_id
        WHERE f.database_id = 2
        ORDER BY
            f.file_id
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica dos arquivos do tempdb
    INSERT INTO tools.tempdb_inventory
    (
        snapshot_set_id
      , file_id
      , logical_name
      , physical_name
      , type_desc
      , size_mb
      , growth_mb
      , is_percent_growth
      , used_mb
      , free_mb
      , file_count
      , version_store_mb
      , user_object_mb
      , internal_object_mb
      , status
    )
    SELECT
        @snapshot_set_id
      , f.file_id
      , f.name
      , f.physical_name
      , f.type_desc
      , CAST(f.size AS decimal(18,2)) * 8.0 / 1024.0
      , CASE WHEN f.is_percent_growth = 1 THEN NULL
             ELSE CAST(f.growth AS decimal(18,2)) * 8.0 / 1024.0
        END
      , f.is_percent_growth
      , CAST(FILEPROPERTY(f.name, 'SpaceUsed') AS decimal(18,2)) * 8.0 / 1024.0
      , CAST(f.size AS decimal(18,2)) * 8.0 / 1024.0 - CAST(FILEPROPERTY(f.name, 'SpaceUsed') AS decimal(18,2)) * 8.0 / 1024.0
      , COUNT(*) OVER ()
      , u.version_store_mb
      , u.user_object_mb
      , u.internal_object_mb
      , 'OK'
    FROM sys.master_files AS f
    LEFT JOIN #usage AS u
        ON u.file_id = f.file_id
    WHERE f.database_id = 2
END
GO
