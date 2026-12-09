/* ============================================================================
   01-dba-repository / schemas-and-conventions.sql
   ----------------------------------------------------------------------------
   Cria a separacao de schemas. Idempotente.

   dbo   - compatibilidade e procedures de terceiros
   tools - utilitarios proprios
   logs  - historico de execucao
   audit - mudanca de configuracao
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

USE [DBA_PerformanceHub];
GO

DECLARE @Schemas TABLE (SchemaName sysname PRIMARY KEY);

INSERT INTO @Schemas (SchemaName)
VALUES (N'tools'), (N'logs'), (N'audit');

DECLARE @Name sysname, @Sql nvarchar(max);

DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT SchemaName FROM @Schemas;
OPEN cur;
FETCH NEXT FROM cur INTO @Name;

WHILE @@FETCH_STATUS = 0
BEGIN
    IF SCHEMA_ID(@Name) IS NULL
    BEGIN
        SET @Sql = N'CREATE SCHEMA ' + QUOTENAME(@Name) + N';';
        EXEC sys.sp_executesql @Sql;
        PRINT N'Schema criado: ' + @Name;
    END
    ELSE
        PRINT N'Schema ja existente: ' + @Name;

    FETCH NEXT FROM cur INTO @Name;
END

CLOSE cur;
DEALLOCATE cur;
GO
