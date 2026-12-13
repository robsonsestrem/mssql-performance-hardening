/*
 *
    OBJETIVO: congelar os parametros de configuracao da instancia com valor em uso,
              valor configurado e faixa, insumo direto das fases 02, 03, 04 e 07.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-configurations-transact-sql
    https://learn.microsoft.com/sql/database-engine/configure-windows/server-memory-server-configuration-options
 *
 */
USE DBA_PerformanceHub
GO

CREATE OR ALTER VIEW tools.vsrc_instance_parameters
AS
SELECT
    parameter_name = c.name
  , value_in_use = CONVERT(nvarchar(256), c.value_in_use)
  , value_num = TRY_CONVERT(decimal(38,4), c.value_in_use)
  , value_configured = CONVERT(nvarchar(256), c.value)
  , minimum = CONVERT(nvarchar(64), c.minimum)
  , maximum = CONVERT(nvarchar(64), c.maximum)
  , is_dynamic = c.is_dynamic
  , is_advanced = c.is_advanced
FROM sys.configurations AS c
GO

CREATE OR ALTER PROCEDURE tools.usp_collect_instance_parameters
    @snapshot_set_id int = NULL
AS
BEGIN
    SET NOCOUNT ON

    IF @snapshot_set_id IS NULL
    BEGIN
        SELECT
            p.parameter_name
          , p.value_in_use
          , p.value_num
          , p.value_configured
          , p.minimum
          , p.maximum
          , p.is_dynamic
          , p.is_advanced
        FROM tools.vsrc_instance_parameters AS p
        ORDER BY
            p.parameter_name
        RETURN
    END

    IF NOT EXISTS (SELECT 1 FROM tools.snapshot_set WHERE snapshot_set_id = @snapshot_set_id)
    BEGIN
        ;THROW 51020, N'snapshot_set_id inexistente em tools.snapshot_set.', 1
    END

    -- carga atomica de todos os parametros, inclusive os avancados
    INSERT INTO tools.instance_parameter_snapshot
    (
        snapshot_set_id
      , parameter_name
      , value_in_use
      , value_num
      , value_configured
      , minimum
      , maximum
      , is_dynamic
      , is_advanced
      , status
    )
    SELECT
        @snapshot_set_id
      , p.parameter_name
      , p.value_in_use
      , p.value_num
      , p.value_configured
      , p.minimum
      , p.maximum
      , p.is_dynamic
      , p.is_advanced
      , 'OK'
    FROM tools.vsrc_instance_parameters AS p
END
GO
