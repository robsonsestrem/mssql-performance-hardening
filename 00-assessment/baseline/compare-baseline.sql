/*
 *
    OBJETIVO: comparar dois conjuntos do baseline aplicando regra propria a medidor
              (valor contra valor) e a contador (taxa contra taxa, cada uma calculada
              dentro da sua janela) e persistir o veredito como evidencia.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-wait-stats-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-performance-counters-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_compare_baseline
    @phase               varchar(2)
  , @before_set_id       int
  , @after_set_id        int
  , @tolerance_pct       decimal(5,2) = NULL
  , @allow_since_restart bit = 0
AS
BEGIN
    SET NOCOUNT ON

    SET XACT_ABORT OFF

    DECLARE @b_instance   uniqueidentifier
          , @a_instance   uniqueidentifier
          , @b_captured   datetime2(3)
          , @a_captured   datetime2(3)
          , @b_start      datetime2(3)
          , @a_start      datetime2(3)
          , @b_uptime     int
          , @a_uptime     int
          , @b_sealed     datetime2(3)
          , @a_sealed     datetime2(3)
          , @b_valid      bit
          , @a_valid      bit
          , @b_window     int
          , @a_window     int
          , @b_start_set  int
          , @a_start_set  int
          , @b_end_set    int = @before_set_id
          , @a_end_set    int = @after_set_id
          , @b_obs        int
          , @a_obs        int
          , @restart      bit
          , @mode         varchar(12) = 'WINDOW'
          , @run_id       uniqueidentifier = NEWID()

    -- metadados do conjunto de referencia
    SELECT
        @b_instance = s.instance_uid
      , @b_captured = s.captured_at_utc
      , @b_start = s.sqlserver_start_time_utc
      , @b_uptime = s.uptime_minutes
      , @b_sealed = s.sealed_at_utc
      , @b_valid = s.is_valid
      , @b_window = s.window_id
    FROM tools.snapshot_set AS s
    WHERE s.snapshot_set_id = @before_set_id

    IF @@ROWCOUNT = 0
    BEGIN
        ;THROW 51010, N'Conjunto "antes" inexistente em tools.snapshot_set.', 1
    END

    -- metadados do conjunto posterior
    SELECT
        @a_instance = s.instance_uid
      , @a_captured = s.captured_at_utc
      , @a_start = s.sqlserver_start_time_utc
      , @a_uptime = s.uptime_minutes
      , @a_sealed = s.sealed_at_utc
      , @a_valid = s.is_valid
      , @a_window = s.window_id
    FROM tools.snapshot_set AS s
    WHERE s.snapshot_set_id = @after_set_id

    IF @@ROWCOUNT = 0
    BEGIN
        ;THROW 51011, N'Conjunto "depois" inexistente em tools.snapshot_set.', 1
    END

    -- guardas de comparabilidade: instancia, selo, validade e ordem temporal
    IF @b_instance <> @a_instance
    BEGIN
        ;THROW 51012, N'Os conjuntos pertencem a instancias diferentes.', 1
    END

    IF @b_sealed IS NULL OR @a_sealed IS NULL
    BEGIN
        ;THROW 51013, N'Conjunto nao selado: carga incompleta nao entra em comparacao.', 1
    END

    IF @b_valid = 0 OR @a_valid = 0
    BEGIN
        ;THROW 51014, N'Conjunto marcado invalido: verifique invalid_reason.', 1
    END

    IF @a_captured <= @b_captured
    BEGIN
        ;THROW 51015, N'O conjunto posterior e anterior ou igual ao de referencia.', 1
    END

    SET @restart = CASE WHEN ISNULL(@b_start, '19000101') <> ISNULL(@a_start, '19000101') THEN 1 ELSE 0 END

    -- intervalo de medicao vem da janela; sem janela nao existe taxa legitima
    IF @b_window IS NOT NULL
    BEGIN
        SELECT
            @b_start_set = w.start_set_id
          , @b_obs = w.observed_seconds
        FROM tools.snapshot_window AS w
        WHERE w.window_id = @b_window
    END

    IF @a_window IS NOT NULL
    BEGIN
        SELECT
            @a_start_set = w.start_set_id
          , @a_obs = w.observed_seconds
        FROM tools.snapshot_window AS w
        WHERE w.window_id = @a_window
    END

    IF @b_obs IS NULL OR @a_obs IS NULL
    BEGIN
        IF @allow_since_restart = 0
        BEGIN
            ;THROW 51016, N'Contador exige janela pareada: use @allow_since_restart = 1 para aceitar media desde o restart, que embute o intervalo da mudanca.', 1
        END

        SET @mode = 'SINCE_RESTART'
        SET @b_obs = @b_uptime * 60
        SET @a_obs = @a_uptime * 60
        SET @b_start_set = NULL
        SET @a_start_set = NULL
    END

    IF ISNULL(@b_obs, 0) <= 0 OR ISNULL(@a_obs, 0) <= 0
    BEGIN
        ;THROW 51017, N'Intervalo de medicao invalido: zero ou negativo.', 1
    END

    CREATE TABLE #delta
    (
        metric_key    varchar(40)     NOT NULL
      , entity_name   varchar(300)    NOT NULL
      , source_kind   varchar(8)      NOT NULL
      , before_value  decimal(38,4)   NULL
      , after_value   decimal(38,4)   NULL
      , basis         varchar(6)      NOT NULL
    )

    ;WITH cb AS
    (
        -- acumulado da janela de referencia: inicio e fim do mesmo regime
        SELECT
            c.metric_key
          , c.entity_name
          , start_v = SUM(CASE WHEN c.snapshot_set_id = @b_start_set THEN c.value ELSE 0 END)
          , end_v = SUM(CASE WHEN c.snapshot_set_id = @b_end_set THEN c.value ELSE 0 END)
        FROM tools.v_snapshot_counter AS c
        WHERE c.snapshot_set_id IN (@b_start_set, @b_end_set)
        GROUP BY
            c.metric_key
          , c.entity_name
    ),
    ca AS
    (
        -- acumulado da janela posterior
        SELECT
            c.metric_key
          , c.entity_name
          , start_v = SUM(CASE WHEN c.snapshot_set_id = @a_start_set THEN c.value ELSE 0 END)
          , end_v = SUM(CASE WHEN c.snapshot_set_id = @a_end_set THEN c.value ELSE 0 END)
        FROM tools.v_snapshot_counter AS c
        WHERE c.snapshot_set_id IN (@a_start_set, @a_end_set)
        GROUP BY
            c.metric_key
          , c.entity_name
    )
    INSERT INTO #delta
    (
        metric_key
      , entity_name
      , source_kind
      , before_value
      , after_value
      , basis
    )
    SELECT
        COALESCE(a.metric_key, b.metric_key)
      , COALESCE(a.entity_name, b.entity_name)
      , 'COUNTER'
      , CASE WHEN b.metric_key IS NULL THEN NULL ELSE ISNULL(b.end_v - b.start_v, 0) / @b_obs END
      , CASE WHEN a.metric_key IS NULL THEN NULL ELSE ISNULL(a.end_v - a.start_v, 0) / @a_obs END
      , 'RATE'
    FROM ca AS a
    FULL JOIN cb AS b
        ON b.metric_key = a.metric_key
       AND b.entity_name = a.entity_name

    -- segunda parte: medidores comparados por valor
    ;WITH gb AS
    (
        SELECT
            g.metric_key
          , g.entity_name
          , v = SUM(g.value)
        FROM tools.v_snapshot_gauge AS g
        WHERE g.snapshot_set_id = @before_set_id
        GROUP BY
            g.metric_key
          , g.entity_name
    ),
    ga AS
    (
        SELECT
            g.metric_key
          , g.entity_name
          , v = SUM(g.value)
        FROM tools.v_snapshot_gauge AS g
        WHERE g.snapshot_set_id = @after_set_id
        GROUP BY
            g.metric_key
          , g.entity_name
    )
    INSERT INTO #delta
    (
        metric_key
      , entity_name
      , source_kind
      , before_value
      , after_value
      , basis
    )
    SELECT
        COALESCE(a.metric_key, b.metric_key)
      , COALESCE(a.entity_name, b.entity_name)
      , 'GAUGE'
      , b.v
      , a.v
      , 'VALUE'
    FROM ga AS a
    FULL JOIN gb AS b
        ON b.metric_key = a.metric_key
       AND b.entity_name = a.entity_name

    -- classificacao: direcao, tolerancia, restart e ausencia de dado
    INSERT INTO tools.baseline_comparison
    (
        comparison_run_id
      , instance_uid
      , phase
      , before_set_id
      , after_set_id
      , before_captured_utc
      , after_captured_utc
      , restart_detected
      , metric_key
      , entity_name
      , unit
      , comparison_basis
      , before_value
      , after_value
      , delta
      , delta_pct
      , elapsed_seconds
      , verdict
      , reason
      , computed_at_utc
    )
    SELECT
        @run_id
      , @a_instance
      , @phase
      , @before_set_id
      , @after_set_id
      , @b_captured
      , @a_captured
      , @restart
      , d.metric_key
      , d.entity_name
      , c.unit
      , d.basis
      , d.before_value
      , d.after_value
      , x.delta
      , x.pct
      , CASE WHEN d.basis = 'RATE' THEN @a_obs ELSE NULL END
      , v.verdict
      , v.reason
      , SYSUTCDATETIME()
    FROM #delta AS d
    INNER JOIN tools.metric_catalog AS c
        ON c.metric_key = d.metric_key
       AND c.is_active = 1
       AND c.relevant_phases LIKE '%,' + @phase + ',%'
    CROSS APPLY
    (
        SELECT
            delta = d.after_value - d.before_value
          , pct = CASE WHEN d.before_value IS NULL OR d.before_value = 0 THEN NULL
                       ELSE (d.after_value - d.before_value) * 100.0 / ABS(d.before_value)
                  END
    ) AS x
    CROSS APPLY
    (
        SELECT
            verdict = CASE
                          WHEN d.basis = 'COUNTER' AND @restart = 1 THEN 'INCONCLUSIVO'
                          WHEN d.basis = 'COUNTER' AND x.delta < 0 THEN 'INCONCLUSIVO'
                          WHEN d.before_value IS NULL OR d.after_value IS NULL THEN 'INCONCLUSIVO'
                          WHEN x.delta = 0 THEN 'SEM_MUDANCA'
                          WHEN x.pct IS NULL THEN 'ALTERADO'
                          WHEN ABS(x.pct) <= ISNULL(@tolerance_pct, c.tolerance_pct) THEN 'SEM_MUDANCA'
                          WHEN c.better_when = 'NEUTRAL' THEN 'ALTERADO'
                          WHEN c.better_when = 'LOWER' THEN CASE WHEN x.pct < 0 THEN 'MELHOROU' ELSE 'PIOROU' END
                          ELSE CASE WHEN x.pct > 0 THEN 'MELHOROU' ELSE 'PIOROU' END
                      END
          , reason = CASE
                         WHEN d.basis = 'COUNTER' AND @restart = 1 THEN 'instancia reiniciada entre as capturas'
                         WHEN d.basis = 'COUNTER' AND x.delta < 0 THEN 'contador reiniciado no intervalo'
                         WHEN d.before_value IS NULL THEN 'metrica ausente no conjunto de referencia'
                         WHEN d.after_value IS NULL THEN 'metrica ausente no conjunto posterior'
                         WHEN @mode = 'SINCE_RESTART' THEN 'taxa media desde o restart: inclui o intervalo da mudanca'
                         ELSE NULL
                     END
    ) AS v

    -- evidencia ordenada por gravidade
    SELECT
        b.metric_key
      , b.entity_name
      , b.unit
      , b.comparison_basis
      , b.before_value
      , b.after_value
      , b.delta
      , b.delta_pct
      , b.elapsed_seconds
      , b.verdict
      , b.reason
    FROM tools.baseline_comparison AS b
    WHERE b.comparison_run_id = @run_id
    ORDER BY
        CASE b.verdict
            WHEN 'PIOROU' THEN 1
            WHEN 'INCONCLUSIVO' THEN 2
            WHEN 'ALTERADO' THEN 3
            WHEN 'MELHOROU' THEN 4
            ELSE 5
        END
      , b.metric_key
      , ABS(ISNULL(b.delta, 0)) DESC

    -- consolidado por veredito
    SELECT
        b.verdict
      , metricas = COUNT(*)
    FROM tools.baseline_comparison AS b
    WHERE b.comparison_run_id = @run_id
    GROUP BY
        b.verdict
    ORDER BY
        metricas DESC
END
GO
