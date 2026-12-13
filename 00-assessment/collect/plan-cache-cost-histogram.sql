/*
 *
    OBJETIVO: montar histograma de custo estimado das consultas em cache, metrica de
              ENTRADA da decisao de cost threshold e MAXDOP, aplicada na fase 02 antes
              de a fase 06 produzir evidencia de CXPACKET.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-query-stats-transact-sql
    https://learn.microsoft.com/sql/database-engine/configure-windows/configure-the-cost-threshold-for-parallelism-server-configuration-option
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_plan_cache_cost
    @snapshot_set_id int = NULL
  , @sample_limit    int = 5000
AS
BEGIN
    SET NOCOUNT ON

    DECLARE @sampled int

    -- amostra: custo estimado exige leitura do XML do plano, entao a coleta e limitada
    CREATE TABLE #cost
    (
        statement_cost  decimal(18,4)   NULL
      , total_elapsed_ms bigint         NULL
    )

    INSERT INTO #cost
    (
        statement_cost
      , total_elapsed_ms
    )
    SELECT TOP (@sample_limit)
        statement_cost = c.cost
      , total_elapsed_ms = qs.total_elapsed_time / 1000
    FROM sys.dm_exec_query_stats AS qs
    CROSS APPLY sys.dm_exec_query_plan(qs.plan_handle) AS qp
    CROSS APPLY
    (
        -- custo do no raiz do plano, unico valor comparavel ao CTFP
        SELECT
            cost = TRY_CONVERT(decimal(18,4), qp.query_plan.value('(//*:RelOp/@EstimatedTotalSubtreeCost)[1]', 'float'))
    ) AS c
    WHERE qp.query_plan IS NOT NULL
      AND qs.total_elapsed_time > 0
    ORDER BY
        qs.total_elapsed_time DESC

    SET @sampled = @@ROWCOUNT

    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            bucket_order
          , bucket_label
          , cost_from
          , cost_to
          , statements
          , total_elapsed_ms
          , max_cost
          , sampled_statements = @sampled
        FROM
        (
            SELECT
                bucket_order = b.bucket_order
              , bucket_label = b.bucket_label
              , cost_from = b.cost_from
              , cost_to = b.cost_to
              , statements = COUNT(c.statement_cost)
              , total_elapsed_ms = SUM(c.total_elapsed_ms)
              , max_cost = MAX(c.statement_cost)
            FROM
            (
                VALUES
                    (1, '0 a 1', CAST(0.0000 AS decimal(18,4)), CAST(1.0000 AS decimal(18,4)))
                  , (2, '1 a 5', CAST(1.0000 AS decimal(18,4)), CAST(5.0000 AS decimal(18,4)))
                  , (3, '5 a 10', CAST(5.0000 AS decimal(18,4)), CAST(10.0000 AS decimal(18,4)))
                  , (4, '10 a 20', CAST(10.0000 AS decimal(18,4)), CAST(20.0000 AS decimal(18,4)))
                  , (5, '20 a 50', CAST(20.0000 AS decimal(18,4)), CAST(50.0000 AS decimal(18,4)))
                  , (6, '50 a 100', CAST(50.0000 AS decimal(18,4)), CAST(100.0000 AS decimal(18,4)))
                  , (7, '100 a 500', CAST(100.0000 AS decimal(18,4)), CAST(500.0000 AS decimal(18,4)))
                  , (8, '500 ou mais', CAST(500.0000 AS decimal(18,4)), CAST(NULL AS decimal(18,4)))
            ) AS b (bucket_order, bucket_label, cost_from, cost_to)
            LEFT JOIN #cost AS c
                ON c.statement_cost >= b.cost_from
               AND
               (
                   b.cost_to IS NULL
                   OR c.statement_cost < b.cost_to
               )
            GROUP BY
                b.bucket_order
              , b.bucket_label
              , b.cost_from
              , b.cost_to
        ) AS h
        ORDER BY
            bucket_order
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica do histograma
    INSERT INTO tools.plan_cache_cost_histogram
    (
        snapshot_set_id
      , bucket_order
      , bucket_label
      , cost_from
      , cost_to
      , statements
      , total_elapsed_ms
      , max_cost
      , sampled_statements
      , is_sampled
    )
    SELECT
        @snapshot_set_id
      , h.bucket_order
      , h.bucket_label
      , h.cost_from
      , h.cost_to
      , h.statements
      , h.total_elapsed_ms
      , h.max_cost
      , @sampled
      , CASE WHEN @sampled >= @sample_limit THEN 1 ELSE 0 END
    FROM
    (
        SELECT
            bucket_order = b.bucket_order
          , bucket_label = b.bucket_label
          , cost_from = b.cost_from
          , cost_to = b.cost_to
          , statements = COUNT(c.statement_cost)
          , total_elapsed_ms = SUM(c.total_elapsed_ms)
          , max_cost = MAX(c.statement_cost)
        FROM
        (
            VALUES
                (1, '0 a 1', CAST(0.0000 AS decimal(18,4)), CAST(1.0000 AS decimal(18,4)))
              , (2, '1 a 5', CAST(1.0000 AS decimal(18,4)), CAST(5.0000 AS decimal(18,4)))
              , (3, '5 a 10', CAST(5.0000 AS decimal(18,4)), CAST(10.0000 AS decimal(18,4)))
              , (4, '10 a 20', CAST(10.0000 AS decimal(18,4)), CAST(20.0000 AS decimal(18,4)))
              , (5, '20 a 50', CAST(20.0000 AS decimal(18,4)), CAST(50.0000 AS decimal(18,4)))
              , (6, '50 a 100', CAST(50.0000 AS decimal(18,4)), CAST(100.0000 AS decimal(18,4)))
              , (7, '100 a 500', CAST(100.0000 AS decimal(18,4)), CAST(500.0000 AS decimal(18,4)))
              , (8, '500 ou mais', CAST(500.0000 AS decimal(18,4)), CAST(NULL AS decimal(18,4)))
        ) AS b (bucket_order, bucket_label, cost_from, cost_to)
        LEFT JOIN #cost AS c
            ON c.statement_cost >= b.cost_from
           AND
           (
               b.cost_to IS NULL
               OR c.statement_cost < b.cost_to
           )
        GROUP BY
            b.bucket_order
          , b.bucket_label
          , b.cost_from
          , b.cost_to
    ) AS h
END
GO
