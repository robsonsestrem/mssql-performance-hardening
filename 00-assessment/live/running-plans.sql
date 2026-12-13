/*
 *
    OBJETIVO: mostrar o que esta executando agora, com plano, espera e bloqueio.
              Leitura de momento, sem persistencia e sem valor como evidencia.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-requests-transact-sql
 *
 */
SET NOCOUNT ON
GO

SELECT
    r.session_id
  , r.request_id
  , database_name = DB_NAME(r.database_id)
  , r.status
  , r.command
  , r.start_time
  , r.total_elapsed_time
  , cpu_time_ms = r.cpu_time
  , r.logical_reads
  , r.reads
  , r.writes
  , wait_type = r.wait_type
  , wait_time_ms = r.wait_time
  , r.last_wait_type
  , r.wait_resource
  , r.blocking_session_id
  , r.open_transaction_count
  , r.percent_complete
  , t.text AS query_text
  , p.query_plan
FROM sys.dm_exec_requests AS r
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) AS t
OUTER APPLY sys.dm_exec_query_plan(r.plan_handle) AS p
WHERE r.session_id <> @@SPID
  AND r.session_id > 50
ORDER BY
    r.total_elapsed_time DESC
GO
