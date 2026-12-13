/*
 *
    OBJETIVO: padronizar a chamada do sp_WhoIsActive com os parametros usados no
              diagnostico. Nao versiona o codigo de terceiro, apenas a invocacao.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://whoisactive.com/docs/
 *
 */
SET NOCOUNT ON

-- dependencia externa: sp_WhoIsActive instalado na instancia, nao versionado aqui
IF OBJECT_ID(N'dbo.sp_WhoIsActive', N'P') IS NULL
BEGIN
    ;THROW 51040, N'sp_WhoIsActive ausente: instale a ferramenta ou use live/running-plans.sql.', 1
END

EXEC dbo.sp_WhoIsActive
     @get_plans = 1
   , @get_locks = 1
   , @get_task_info = 2
   , @get_additional_info = 1
   , @show_sleeping_spids = 0
   , @output_column_list = '[dd hh:mm:ss.mss][session_id][login_name][wait_info][tasks][sql_text][sql_command][blocking_session_id][blocked_session_count][CPU][reads][writes][physical_reads][tempdb_allocations][tempdb_current][used_memory][locks][%]'
GO
