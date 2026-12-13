/*
 *
    OBJETIVO: consultar planos em cache por consumo, com custo estimado e texto,
              uso interativo e nao persistido.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-query-stats-transact-sql
 *
 */
SET NOCOUNT ON

DECLARE @top int = 50
      , @order varchar(10) = 'cpu'

SELECT TOP (@top)
    database_name = DB_NAME(t.dbid)
  , object_name = OBJECT_NAME(t.objectid, t.dbid)
  , executions = qs.execution_count
  , total_worker_time_ms = qs.total_worker_time / 1000
  , avg_worker_time_ms = qs.total_worker_time / 1000 / NULLIF(qs.execution_count, 0)
  , total_elapsed_time_ms = qs.total_elapsed_time / 1000
  , total_logical_reads = qs.total_logical_reads
  , avg_logical_reads = qs.total_logical_reads / NULLIF(qs.execution_count, 0)
  , statement_cost = c.cost
  , qs.creation_time
  , qs.last_execution_time
  , statement_text = t.text
  , p.query_plan
FROM sys.dm_exec_query_stats AS qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS t
OUTER APPLY sys.dm_exec_query_plan(qs.plan_handle) AS p
CROSS APPLY
(
    SELECT
        cost = TRY_CONVERT(decimal(18,4), p.query_plan.value('(//*:RelOp/@EstimatedTotalSubtreeCost)[1]', 'float'))
) AS c
ORDER BY
    CASE WHEN @order = 'cpu' THEN qs.total_worker_time END DESC
  , CASE WHEN @order = 'reads' THEN qs.total_logical_reads END DESC
  , CASE WHEN @order = 'cost' THEN c.cost END DESC
GO
