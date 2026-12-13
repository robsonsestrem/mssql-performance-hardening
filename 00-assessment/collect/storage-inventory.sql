/*
 *
    OBJETIVO: inventariar arquivos de dados e log com tamanho, crescimento, contagem
              de VLF e espaco livre no volume, insumo das fases 03, 04 e 07.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-master-files-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-objects/sys-dm-db-log-info-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-functions/sys-dm-os-volume-stats-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER VIEW tools.vsrc_storage_inventory
AS
SELECT
    database_id = f.database_id
  , database_name = d.name
  , file_id = f.file_id
  , logical_name = f.name
  , physical_name = f.physical_name
  , type_desc = f.type_desc
  , size_mb = CAST(f.size AS decimal(18,2)) * 8.0 / 1024.0
  , max_size_mb = CASE WHEN f.max_size = -1 THEN NULL
                       ELSE CAST(f.max_size AS decimal(18,2)) * 8.0 / 1024.0
                  END
  , growth_mb = CASE WHEN f.is_percent_growth = 1 THEN NULL
                     ELSE CAST(f.growth AS decimal(18,2)) * 8.0 / 1024.0
                END
  , is_percent_growth = f.is_percent_growth
FROM sys.master_files AS f
INNER JOIN sys.databases AS d
    ON d.database_id = f.database_id
WHERE d.database_id NOT IN (1, 2, 3, 4)
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_storage_inventory
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    DECLARE @major tinyint = CONVERT(tinyint, SERVERPROPERTY('ProductMajorVersion'))
          , @database_id int
          , @database_name sysname
          , @sql nvarchar(max)
          , @vlf int

    -- modo ad hoc: arquivos sem contagem de VLF, que exige laco por base
    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            s.database_id
          , s.database_name
          , s.file_id
          , s.logical_name
          , s.physical_name
          , s.type_desc
          , s.size_mb
          , s.max_size_mb
          , s.growth_mb
          , s.is_percent_growth
        FROM tools.vsrc_storage_inventory AS s
        ORDER BY
            s.database_id
          , s.file_id
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica dos arquivos; volume entra como PENDENTE ate a etapa seguinte
    INSERT INTO tools.storage_inventory
    (
        snapshot_set_id
      , database_id
      , database_name
      , file_id
      , logical_name
      , physical_name
      , type_desc
      , size_mb
      , max_size_mb
      , growth_mb
      , is_percent_growth
      , vlf_count
      , volume_id
      , volume_free_mb
      , volume_status
      , status
    )
    SELECT
        @snapshot_set_id
      , s.database_id
      , s.database_name
      , s.file_id
      , s.logical_name
      , s.physical_name
      , s.type_desc
      , s.size_mb
      , s.max_size_mb
      , s.growth_mb
      , s.is_percent_growth
      , NULL
      , NULL
      , NULL
      , 'PENDENTE'
      , 'OK'
    FROM tools.vsrc_storage_inventory AS s

    -- contagem de VLF: por base, isolada, porque uma base inacessivel nao invalida o resto
    IF @major >= 14
    BEGIN
        DECLARE cur_vlf CURSOR LOCAL FAST_FORWARD FOR
        SELECT
            d.database_id
          , d.name
        FROM sys.databases AS d
        WHERE d.state = 0
          AND d.database_id NOT IN (1, 2, 3, 4)
          AND HAS_DBACCESS(d.name) = 1

        OPEN cur_vlf

        FETCH NEXT FROM cur_vlf INTO @database_id, @database_name

        WHILE @@FETCH_STATUS = 0
        BEGIN
            BEGIN TRY
                SET @sql = N'SELECT @vlf = COUNT(*) FROM sys.dm_db_log_info(@dbid)'

                EXEC sys.sp_executesql @sql
                     , N'@dbid int, @vlf int OUTPUT'
                     , @dbid = @database_id
                     , @vlf = @vlf OUTPUT

                UPDATE tools.storage_inventory
                   SET vlf_count = @vlf
                 WHERE snapshot_set_id = @snapshot_set_id
                   AND database_id = @database_id
                   AND type_desc = 'LOG'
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
                  , 'storage-inventory/vlf'
                  , @database_name
                  , ERROR_NUMBER()
                  , LEFT(ERROR_MESSAGE(), 400)
                  , SYSUTCDATETIME()
                )
            END CATCH

            FETCH NEXT FROM cur_vlf INTO @database_id, @database_name
        END

        CLOSE cur_vlf
        DEALLOCATE cur_vlf
    END
END
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_volume_stats
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    -- etapa separada: a DMF de volume pode nao responder no Linux
    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            s.database_name
          , s.logical_name
          , v.volume_id
          , v.available_bytes
        FROM sys.master_files AS f
        INNER JOIN sys.databases AS d
            ON d.database_id = f.database_id
        CROSS APPLY sys.dm_os_volume_stats(f.database_id, f.file_id) AS v
        CROSS APPLY
        (
            SELECT
                database_name = d.name
              , logical_name = f.name
        ) AS s
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    BEGIN TRY
        -- preenchimento do volume para cada arquivo ja persistido
        UPDATE s
           SET volume_id = v.volume_id
             , volume_free_mb = CAST(v.available_bytes AS decimal(18,2)) / 1048576.0
             , volume_status = 'OK'
        FROM tools.storage_inventory AS s
        INNER JOIN sys.master_files AS f
            ON f.database_id = s.database_id
           AND f.file_id = s.file_id
        CROSS APPLY sys.dm_os_volume_stats(f.database_id, f.file_id) AS v
        WHERE s.snapshot_set_id = @snapshot_set_id

        -- arquivos sem volume resolvido ficam marcados, nao ambiguos
        UPDATE tools.storage_inventory
           SET volume_status = 'FALHA'
         WHERE snapshot_set_id = @snapshot_set_id
           AND volume_status = 'PENDENTE'
    END TRY
    BEGIN CATCH
        UPDATE tools.storage_inventory
           SET volume_status = 'FALHA'
         WHERE snapshot_set_id = @snapshot_set_id
           AND volume_status = 'PENDENTE';

        THROW
    END CATCH
END
GO
