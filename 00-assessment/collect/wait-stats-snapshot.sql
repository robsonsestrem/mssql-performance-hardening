/*
 *
    OBJETIVO: capturar o acumulado de waits por tipo, mantendo signal wait separado,
              porque wait_time_ms inclui espera de CPU e mascara I/O como fila.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-wait-stats-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-sys-info-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_wait_stats
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    -- modo ad hoc: leitura com espera de recurso ja calculada
    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            w.wait_type
          , w.waiting_tasks_count
          , w.wait_time_ms
          , w.signal_wait_time_ms
          , resource_wait_ms = w.wait_time_ms - w.signal_wait_time_ms
          , w.max_wait_time_ms
        FROM sys.dm_os_wait_stats AS w
        WHERE w.waiting_tasks_count > 0
        ORDER BY
            w.wait_time_ms DESC
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica: cumulativo desde o restart, sem reset nesta etapa
    INSERT INTO tools.wait_stats_snapshot
    (
        snapshot_set_id
      , wait_type
      , waiting_tasks_count
      , wait_time_ms
      , signal_wait_time_ms
      , max_wait_time_ms
    )
    SELECT
        @snapshot_set_id
      , w.wait_type
      , w.waiting_tasks_count
      , w.wait_time_ms
      , w.signal_wait_time_ms
      , w.max_wait_time_ms
    FROM sys.dm_os_wait_stats AS w
    WHERE w.waiting_tasks_count > 0
END
GO
