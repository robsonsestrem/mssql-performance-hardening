/*
 *
    OBJETIVO: inventariar bases com estado, modelo de recuperacao, nivel de
              compatibilidade e opcoes que afetam performance, para as fases 05 e 06.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-databases-transact-sql
    https://learn.microsoft.com/sql/relational-databases/performance/monitoring-performance-by-using-the-query-store
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER VIEW tools.vsrc_database_inventory
AS
SELECT
    database_id = d.database_id
  , database_name = d.name
  , state_desc = d.state_desc
  , recovery_model_desc = d.recovery_model_desc
  , compatibility_level = d.compatibility_level
  , collation_name = d.collation_name
  , is_read_committed_snapshot_on = d.is_read_committed_snapshot_on
  , snapshot_isolation_state_desc = d.snapshot_isolation_state_desc
  , page_verify_option_desc = d.page_verify_option_desc
  , is_query_store_on = d.is_query_store_on
  , is_auto_close_on = d.is_auto_close_on
  , is_auto_shrink_on = d.is_auto_shrink_on
  , is_read_only = d.is_read_only
  , log_reuse_wait_desc = d.log_reuse_wait_desc
FROM sys.databases AS d
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_database_inventory
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            d.database_id
          , d.database_name
          , d.state_desc
          , d.recovery_model_desc
          , d.compatibility_level
          , d.collation_name
          , d.is_read_committed_snapshot_on
          , d.snapshot_isolation_state_desc
          , d.page_verify_option_desc
          , d.is_query_store_on
          , d.is_auto_close_on
          , d.is_auto_shrink_on
          , d.is_read_only
          , d.log_reuse_wait_desc
        FROM tools.vsrc_database_inventory AS d
        ORDER BY
            d.database_id
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica: inclui bases offline, porque o estado faz parte do diagnostico
    INSERT INTO tools.database_inventory
    (
        snapshot_set_id
      , database_id
      , database_name
      , state_desc
      , recovery_model_desc
      , compatibility_level
      , collation_name
      , is_read_committed_snapshot_on
      , snapshot_isolation_state_desc
      , page_verify_option_desc
      , is_query_store_on
      , is_auto_close_on
      , is_auto_shrink_on
      , is_read_only
      , log_reuse_wait_desc
      , status
    )
    SELECT
        @snapshot_set_id
      , d.database_id
      , d.database_name
      , d.state_desc
      , d.recovery_model_desc
      , d.compatibility_level
      , d.collation_name
      , d.is_read_committed_snapshot_on
      , d.snapshot_isolation_state_desc
      , d.page_verify_option_desc
      , d.is_query_store_on
      , d.is_auto_close_on
      , d.is_auto_shrink_on
      , d.is_read_only
      , d.log_reuse_wait_desc
      , 'OK'
    FROM tools.vsrc_database_inventory AS d
END
GO
