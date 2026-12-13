/*
 *
    OBJETIVO: coletar identidade, versao, hardware e capacidade da instancia para
              o baseline da fase 00, servindo de ancoragem para as fases 02 e 03.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-os-sys-info-transact-sql
    https://learn.microsoft.com/sql/relational-databases/system-dynamic-management-views/sys-dm-server-services-transact-sql
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER VIEW tools.vsrc_instance_inventory
AS
SELECT
    server_name = CONVERT(sysname, SERVERPROPERTY('ServerName'))
  , machine_name = CONVERT(sysname, SERVERPROPERTY('MachineName'))
  , is_clustered = CONVERT(bit, SERVERPROPERTY('IsClustered'))
  , is_hadr_enabled = CONVERT(bit, SERVERPROPERTY('IsHadrEnabled'))
  , hadr_role = r.role_desc
  , product_version = CONVERT(varchar(64), SERVERPROPERTY('ProductVersion'))
  , product_level = CONVERT(varchar(64), SERVERPROPERTY('ProductLevel'))
  , product_major = CONVERT(tinyint, SERVERPROPERTY('ProductMajorVersion'))
  , engine_edition = CONVERT(tinyint, SERVERPROPERTY('EngineEdition'))
  , edition = CONVERT(varchar(128), SERVERPROPERTY('Edition'))
  , collation_name = CONVERT(varchar(128), SERVERPROPERTY('Collation'))
  , cpu_count = si.cpu_count
  , scheduler_count = si.scheduler_count
  , hyperthread_ratio = si.hyperthread_ratio
  , physical_memory_mb = CONVERT(int, si.physical_memory_kb / 1024)
  , committed_target_mb = si.committed_target_kb / 1024
  , virtual_machine_type = si.virtual_machine_type_desc
  , instant_file_init = LEFT(ISNULL(sv.instant_file_initialization_enabled, N'NAO'), 3)
  , uptime_minutes = CONVERT(int, (si.ms_ticks - si.sqlserver_start_time_ms_ticks) / 60000)
FROM sys.dm_os_sys_info AS si
OUTER APPLY
(
    -- papel local do replica: identifica primario, secundario ou standalone
    SELECT TOP (1)
        hrs.role_desc
    FROM sys.dm_hadr_availability_replica_states AS hrs
    WHERE hrs.is_local = 1
) AS r
OUTER APPLY
(
    -- IFI e por servico: no Linux a coluna existe, mas o valor deve ser conferido
    SELECT TOP (1)
        ss.instant_file_initialization_enabled
    FROM sys.dm_server_services AS ss
    WHERE ss.servicename LIKE N'SQL Server (%'
       OR ss.servicename LIKE N'MSSQL%'
) AS sv
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_instance_inventory
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    -- modo ad hoc: mesma consulta canonica, sem persistencia
    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            i.server_name
          , i.machine_name
          , i.is_clustered
          , i.is_hadr_enabled
          , i.hadr_role
          , i.product_version
          , i.product_level
          , i.product_major
          , i.engine_edition
          , i.edition
          , i.collation_name
          , i.cpu_count
          , i.scheduler_count
          , i.hyperthread_ratio
          , i.physical_memory_mb
          , i.committed_target_mb
          , i.virtual_machine_type
          , i.instant_file_init
          , i.uptime_minutes
        FROM tools.vsrc_instance_inventory AS i
        RETURN
    END

    -- validacao do conjunto alvo
    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica: um unico INSERT, sem transacao explicita
    INSERT INTO tools.instance_inventory
    (
        snapshot_set_id
      , server_name
      , machine_name
      , is_clustered
      , is_hadr_enabled
      , hadr_role
      , product_version
      , product_level
      , product_major
      , engine_edition
      , edition
      , collation_name
      , cpu_count
      , scheduler_count
      , hyperthread_ratio
      , physical_memory_mb
      , committed_target_mb
      , virtual_machine_type
      , instant_file_init
      , uptime_minutes
      , status
    )
    SELECT
        @snapshot_set_id
      , i.server_name
      , i.machine_name
      , i.is_clustered
      , i.is_hadr_enabled
      , i.hadr_role
      , i.product_version
      , i.product_level
      , i.product_major
      , i.engine_edition
      , i.edition
      , i.collation_name
      , i.cpu_count
      , i.scheduler_count
      , i.hyperthread_ratio
      , i.physical_memory_mb
      , i.committed_target_mb
      , i.virtual_machine_type
      , i.instant_file_init
      , i.uptime_minutes
      , 'OK'
    FROM tools.vsrc_instance_inventory AS i
END
GO
