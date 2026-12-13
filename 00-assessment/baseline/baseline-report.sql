/*
 *
    OBJETIVO: renderizar a comparacao como evidencia legivel, com contexto da
              instancia, resumo por veredito, regressoes e proximo passo.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/performance/monitor-and-tune-for-performance
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER PROCEDURE tools.usp_baseline_report
    @comparison_run_id uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON

    IF NOT EXISTS (SELECT 1 FROM tools.baseline_comparison WHERE comparison_run_id = @comparison_run_id)
    BEGIN
        THROW 51050, N'comparison_run_id inexistente em tools.baseline_comparison.', 1
    END

    -- cabecalho: contexto sem o qual o numero nao e interpretavel
    SELECT
        contexto = N'COMPARACAO DE BASELINE'
      , phase = b.phase
      , instance_name = s.instance_name
      , produto = s.product_version
      , antes = b.before_captured_utc
      , depois = b.after_captured_utc
      , uptime_antes_min = sb.uptime_minutes
      , uptime_depois_min = sa.uptime_minutes
      , restart_detectado = b.restart_detected
      , metricas = COUNT(*)
    FROM tools.baseline_comparison AS b
    INNER JOIN tools.snapshot_set AS sb
        ON sb.snapshot_set_id = b.before_set_id
    INNER JOIN tools.snapshot_set AS sa
        ON sa.snapshot_set_id = b.after_set_id
    INNER JOIN tools.snapshot_set AS s
        ON s.snapshot_set_id = b.after_set_id
    WHERE b.comparison_run_id = @comparison_run_id
    GROUP BY
        b.phase
      , s.instance_name
      , s.product_version
      , b.before_captured_utc
      , b.after_captured_utc
      , sb.uptime_minutes
      , sa.uptime_minutes
      , b.restart_detected

    -- resumo: quantas metricas em cada veredito
    SELECT
        b.verdict
      , metricas = COUNT(*)
      , participacao_pct = CAST(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER () AS decimal(5,2))
    FROM tools.baseline_comparison AS b
    WHERE b.comparison_run_id = @comparison_run_id
    GROUP BY
        b.verdict
    ORDER BY
        metricas DESC

    -- regressoes: o que exige acao antes de seguir para a proxima fase
    SELECT
        b.metric_key
      , b.entity_name
      , b.unit
      , b.before_value
      , b.after_value
      , b.delta_pct
      , b.verdict
      , b.reason
    FROM tools.baseline_comparison AS b
    WHERE b.comparison_run_id = @comparison_run_id
      AND b.verdict IN ('PIOROU', 'INCONCLUSIVO')
    ORDER BY
        CASE b.verdict WHEN 'PIOROU' THEN 1 ELSE 2 END
      , ABS(b.delta_pct) DESC

    -- integridade da coleta: resultado sem etapa conferida nao e evidencia
    SELECT
        st.step_name
      , st.status
      , st.rows_affected
      , st.error_message
      , erros_por_base = (SELECT COUNT(*)
                          FROM tools.snapshot_collection_error AS e
                          WHERE e.snapshot_set_id = st.snapshot_set_id
                            AND e.step_name LIKE st.step_name + '%')
    FROM tools.snapshot_load_step AS st
    INNER JOIN tools.baseline_comparison AS b
        ON b.after_set_id = st.snapshot_set_id
    WHERE b.comparison_run_id = @comparison_run_id
      AND st.status <> 'OK'
    ORDER BY
        st.step_order

    -- proximo passo: decisao explicita, nao sugestao vaga
    SELECT
        proximo_passo = CASE
                             WHEN EXISTS (SELECT 1 FROM tools.baseline_comparison AS b
                                          WHERE b.comparison_run_id = @comparison_run_id
                                            AND b.verdict = 'INCONCLUSIVO'
                                            AND b.comparison_basis = 'RATE')
                                 THEN N'Contadores inconclusivos: repetir a captura com janela sem restart antes de concluir efeito.'
                             WHEN EXISTS (SELECT 1 FROM tools.baseline_comparison AS b
                                          WHERE b.comparison_run_id = @comparison_run_id
                                            AND b.verdict = 'PIOROU')
                                 THEN N'Existe regressao medida: avaliar rollback da mudanca antes de avancar de fase.'
                             WHEN EXISTS (SELECT 1 FROM tools.baseline_comparison AS b
                                          WHERE b.comparison_run_id = @comparison_run_id
                                            AND b.verdict = 'MELHOROU')
                                 THEN N'Ganho medido: registrar em docs/evidence e seguir para a proxima fase.'
                             ELSE N'Sem mudanca relevante: a mudanca desta fase nao produziu efeito mensuravel.'
                        END
END
GO
