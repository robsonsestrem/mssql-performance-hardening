/*
 *
    OBJETIVO: criar os jobs de captura e de retencao do baseline, com agenda propria,
              para que a coleta nao dependa de sessao humana e a janela seja medida
              em regime real de carga.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-stored-procedures/sql-server-agent-stored-procedures-transact-sql
    https://learn.microsoft.com/sql/ssms/agent/create-a-job
    https://learn.microsoft.com/sql/ssms/agent/create-and-attach-schedules-to-jobs
 *
 */
USE msdb
GO

SET NOCOUNT ON

DECLARE @job_capture sysname = N'DBA - Baseline - Captura'
      , @job_purge   sysname = N'DBA - Baseline - Retencao'
      , @sch_daily   sysname = N'DBA - Baseline - Diaria 02:00'
      , @sch_weekly  sysname = N'DBA - Baseline - Semanal domingo 03:00'
      , @owner       sysname = SUSER_SNAME()

-- ========================================================
-- Idempotencia: job em execucao nao pode ser recriado
-- ========================================================
IF EXISTS (SELECT 1 FROM dbo.sysjobactivity AS a
           INNER JOIN dbo.sysjobs AS j
               ON j.job_id = a.job_id
           WHERE j.name IN (@job_capture, @job_purge)
             AND a.stop_execution_date IS NULL)
BEGIN
    ;THROW 51060, N'Job de baseline em execucao: aguarde o termino antes de recriar.', 1
END

IF EXISTS (SELECT 1 FROM dbo.sysjobs WHERE name = @job_capture)
BEGIN
    EXEC dbo.sp_delete_job @job_name = @job_capture, @delete_history = 1
END

IF EXISTS (SELECT 1 FROM dbo.sysjobs WHERE name = @job_purge)
BEGIN
    EXEC dbo.sp_delete_job @job_name = @job_purge, @delete_history = 1
END

IF EXISTS (SELECT 1 FROM dbo.sysschedules WHERE name = @sch_daily)
BEGIN
    EXEC dbo.sp_delete_schedule @schedule_name = @sch_daily
END

IF EXISTS (SELECT 1 FROM dbo.sysschedules WHERE name = @sch_weekly)
BEGIN
    EXEC dbo.sp_delete_schedule @schedule_name = @sch_weekly
END

-- ========================================================
-- Job de captura: step unico, parametros vem da tabela de configuracao
-- ========================================================
EXEC dbo.sp_add_job
     @job_name = @job_capture
   , @enabled = 1
   , @description = N'Captura o baseline da fase 00 em janela pareada. Parametros em tools.baseline_job_config.'
   , @start_step_id = 1
   , @owner_login_name = @owner
   , @notify_level_eventlog = 2

EXEC dbo.sp_add_jobstep
     @job_name = @job_capture
   , @step_id = 1
   , @step_name = N'1 - Captura de janela'
   , @subsystem = N'TSQL'
   , @command = N'EXEC tools.usp_baseline_job_capture'
   , @database_name = N'DBA_PerformanceHub'
   , @on_success_action = 1
   , @on_fail_action = 2
   , @retry_attempts = 1
   , @retry_interval = 5
   , @flags = 0

-- ========================================================
-- Job de retencao: aplica a politica sem simular
-- ========================================================
EXEC dbo.sp_add_job
     @job_name = @job_purge
   , @enabled = 1
   , @description = N'Aplica a politica de retencao de tools.baseline_job_config.'
   , @start_step_id = 1
   , @owner_login_name = @owner
   , @notify_level_eventlog = 2

EXEC dbo.sp_add_jobstep
     @job_name = @job_purge
   , @step_id = 1
   , @step_name = N'1 - Purga por retencao'
   , @subsystem = N'TSQL'
   , @command = N'EXEC tools.usp_purge_baseline @dry_run = 0'
   , @database_name = N'DBA_PerformanceHub'
   , @on_success_action = 1
   , @on_fail_action = 2
   , @retry_attempts = 0
   , @flags = 0

-- ========================================================
-- Agendas
-- ========================================================
EXEC dbo.sp_add_schedule
     @schedule_name = @sch_daily
   , @freq_type = 4
   , @freq_interval = 1
   , @freq_subday_type = 1
   , @active_start_time = 20000
   , @enabled = 1

EXEC dbo.sp_attach_schedule
     @job_name = @job_capture
   , @schedule_name = @sch_daily

EXEC dbo.sp_add_schedule
     @schedule_name = @sch_weekly
   , @freq_type = 8
   , @freq_interval = 1
   , @freq_subday_type = 1
   , @freq_recurrence_factor = 1
   , @active_start_time = 30000
   , @enabled = 1

EXEC dbo.sp_attach_schedule
     @job_name = @job_purge
   , @schedule_name = @sch_weekly

-- ========================================================
-- Registro no servidor local
-- ========================================================
EXEC dbo.sp_add_jobserver
     @job_name = @job_capture
   , @server_name = N'(LOCAL)'

EXEC dbo.sp_add_jobserver
     @job_name = @job_purge
   , @server_name = N'(LOCAL)'

-- verificacao: evidencia do que foi criado
SELECT
    j.name AS job_name
  , j.enabled
  , s.name AS schedule_name
  , s.freq_type
  , s.active_start_time
FROM dbo.sysjobs AS j
LEFT JOIN dbo.sysjobschedules AS js
    ON js.job_id = j.job_id
LEFT JOIN dbo.sysschedules AS s
    ON s.schedule_id = js.schedule_id
WHERE j.name IN (@job_capture, @job_purge)
ORDER BY
    j.name
GO
