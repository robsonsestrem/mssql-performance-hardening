/*
 *
    OBJETIVO: capturar latencia e volume de I/O por arquivo, contador cumulativo
              inicializado no start do servico, exigindo par de leituras.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-functions/sys-dm-io-virtual-file-stats-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_file_io
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    -- modo ad hoc: leitura direta do acumulado
    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            database_name = DB_NAME(v.database_id)
          , v.database_id
          , v.file_id
          , v.sample_ms
          , v.num_of_reads
          , v.io_stall_read_ms
          , v.num_of_writes
          , v.io_stall_write_ms
        FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS v
        WHERE v.database_id IS NOT NULL
        ORDER BY
            v.io_stall_read_ms + v.io_stall_write_ms DESC
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica de todos os arquivos da instancia
    INSERT INTO tools.file_io_snapshot
    (
        snapshot_set_id
      , database_id
      , file_id
      , sample_ms
      , num_of_reads
      , num_of_bytes_read
      , io_stall_read_ms
      , num_of_writes
      , num_of_bytes_written
      , io_stall_write_ms
    )
    SELECT
        @snapshot_set_id
      , v.database_id
      , v.file_id
      , v.sample_ms
      , v.num_of_reads
      , v.num_of_bytes_read
      , v.io_stall_read_ms
      , v.num_of_writes
      , v.num_of_bytes_written
      , v.io_stall_write_ms
    FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS v
    WHERE v.database_id IS NOT NULL
END
GO
