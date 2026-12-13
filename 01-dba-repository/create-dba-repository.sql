/* ============================================================================
   01-dba-repository / create-dba-repository.sql
   ----------------------------------------------------------------------------
   Cria (ou corrige) a base de objetos do DBA.

   CARACTERISTICAS
   - Idempotente: pode ser reexecutado. Se a base existir, apenas reaplica as
     opcoes de configuracao, sem recriar nada.
   - Nao abre transacao explicita (ALTER DATABASE nao permite).
   - Cada opcao e aplicada isoladamente com TRY/CATCH, para que uma falha
     (ex.: READ_COMMITTED_SNAPSHOT com base em uso) nao interrompa o restante.
   - Version-aware: recursos ausentes na versao da instancia sao ignorados
     com aviso, nao com erro.

   REQUISITOS
   - Membro de dbcreator ou sysadmin (CREATE ANY DATABASE / ALTER ANY DATABASE).
   - Para READ_COMMITTED_SNAPSHOT, a base nao pode ter conexoes ativas.

   REFERENCIAS
   - ALTER DATABASE SET options
     https://learn.microsoft.com/sql/t-sql/statements/alter-database-transact-sql-set-options
   - TRUSTWORTHY database property
     https://learn.microsoft.com/sql/relational-databases/security/trustworthy-database-property
   - Query Store (habilitado por padrao em novas bases desde o SQL Server 2022)
     https://learn.microsoft.com/sql/relational-databases/performance/monitoring-performance-by-using-the-query-store
   ============================================================================ */

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

/* ---------------------------------------------------------------------------
   1. Parametros
   --------------------------------------------------------------------------- */

DECLARE @DatabaseName  sysname        = N'DBA_PerformanceHub';
DECLARE @Collation     sysname        = N'SQL_Latin1_General_CP1_CI_AS';

DECLARE @DataSizeMB    int            = 512;      -- pre-alocacao inicial
DECLARE @LogSizeMB     int            = 256;
DECLARE @DataGrowthMB  int            = 256;      -- crescimento fixo
DECLARE @LogGrowthMB   int            = 128;
DECLARE @DataMaxSizeMB int            = 102400;   -- 100 GB 
DECLARE @LogMaxSizeMB  int            = 51200;    -- 50 GB

DECLARE @DataPath      nvarchar(4000);
DECLARE @LogPath       nvarchar(4000);
DECLARE @DataFile      nvarchar(4000);
DECLARE @LogFile       nvarchar(4000);
DECLARE @Stmt          nvarchar(max);
DECLARE @StmtOption    nvarchar(max);
DECLARE @MajorVersion  int;
DECLARE @Created       bit = 0;

/* ---------------------------------------------------------------------------
   2. Resolucao de caminhos
   Usa o diretorio padrao da instancia, que funciona tanto em Windows quanto
   em Linux. Em ambiente com volume dedicado, sobrescreva aqui.
   --------------------------------------------------------------------------- */

SET @DataPath = ISNULL(CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(4000)), N'');       -- 'G:\MSSQL-SERVER\'
SET @LogPath  = ISNULL(CAST(SERVERPROPERTY('InstanceDefaultLogPath')  AS nvarchar(4000)), @DataPath); -- 'G:\MSSQL-SERVER\'

IF @DataPath = N'' SET @DataPath = N'/var/opt/mssql/data';
IF @LogPath  = N'' SET @LogPath  = @DataPath;

IF RIGHT(@DataPath, 1) NOT IN (N'\', N'/')
    SET @DataPath = @DataPath + CASE WHEN CHARINDEX(N'/', @DataPath) > 0 THEN N'/' ELSE N'\' END;

IF RIGHT(@LogPath, 1) NOT IN (N'\', N'/')
    SET @LogPath = @LogPath + CASE WHEN CHARINDEX(N'/', @LogPath) > 0 THEN N'/' ELSE N'\' END;

SET @DataFile = @DataPath + @DatabaseName + N'.mdf';
SET @LogFile  = @LogPath  + @DatabaseName + N'_log.ldf';

/* ---------------------------------------------------------------------------
   3. Criacao da base
   --------------------------------------------------------------------------- */

IF DB_ID(@DatabaseName) IS NULL
BEGIN
    SET @Stmt = N'
CREATE DATABASE ' + QUOTENAME(@DatabaseName) + N'
ON PRIMARY
(   NAME        = N''' + @DatabaseName + N''',
    FILENAME    = N''' + @DataFile + N''',
    SIZE        = ' + CAST(@DataSizeMB    AS nvarchar(10)) + N'MB,
    MAXSIZE     = ' + CAST(@DataMaxSizeMB AS nvarchar(10)) + N'MB,
    FILEGROWTH  = ' + CAST(@DataGrowthMB  AS nvarchar(10)) + N'MB )
LOG ON
(   NAME        = N''' + @DatabaseName + N'_log'',
    FILENAME    = N''' + @LogFile + N''',
    SIZE        = ' + CAST(@LogSizeMB     AS nvarchar(10)) + N'MB,
    MAXSIZE     = ' + CAST(@LogMaxSizeMB  AS nvarchar(10)) + N'MB,
    FILEGROWTH  = ' + CAST(@LogGrowthMB   AS nvarchar(10)) + N'MB )
COLLATE ' + @Collation + N';';

    BEGIN TRY
        EXEC sys.sp_executesql @Stmt;
        SET @Created = 1;
        PRINT N'Base ' + @DatabaseName + N' criada.';
    END TRY
    BEGIN CATCH
        PRINT N'FALHA ao criar a base: ' + ERROR_MESSAGE();
        RETURN;
    END CATCH;
END
ELSE
BEGIN
    PRINT N'Base ' + @DatabaseName + N' ja existe. Reaplicando configuracao.';
END

/* ---------------------------------------------------------------------------
   4. Opcoes de banco
   Todas as opcoes ANSI ficam ON. O script antigo as mantinha OFF, heranca do
   template do SSMS, o que impede indice filtrado, coluna computada indexada,
   view indexada e indice sobre XML - alem de poluir o cache de planos por
   divergencia de SET entre SSMS e aplicacao.
   NUMERIC_ROUNDABORT permanece OFF: e pre-requisito para view/indice indexado.
   --------------------------------------------------------------------------- */

DECLARE @Options TABLE
(
    Ordinal     int IDENTITY(1,1) PRIMARY KEY,
    OptionName  sysname,
    OptionValue nvarchar(20)
);

INSERT INTO @Options (OptionName, OptionValue) VALUES
    (N'ANSI_NULL_DEFAULT',             N'ON'),
    (N'ANSI_NULLS',                    N'ON'),
    (N'ANSI_PADDING',                  N'ON'),
    (N'ANSI_WARNINGS',                 N'ON'),
    (N'ARITHABORT',                    N'ON'),
    (N'CONCAT_NULL_YIELDS_NULL',       N'ON'),
    (N'QUOTED_IDENTIFIER',             N'ON'),
    (N'NUMERIC_ROUNDABORT',            N'OFF'),
    (N'RECURSIVE_TRIGGERS',            N'OFF'),
    (N'DATE_CORRELATION_OPTIMIZATION', N'OFF'),
    (N'AUTO_CLOSE',                    N'OFF'),
    (N'AUTO_SHRINK',                   N'OFF'),
    (N'AUTO_CREATE_STATISTICS',        N'ON'),
    (N'AUTO_UPDATE_STATISTICS',        N'ON'),
    (N'AUTO_UPDATE_STATISTICS_ASYNC',  N'OFF'),
    (N'ALLOW_SNAPSHOT_ISOLATION',      N'OFF'),
    (N'READ_COMMITTED_SNAPSHOT',       N'ON'),
    (N'PARAMETERIZATION',              N'SIMPLE'),
    (N'RECOVERY',                      N'SIMPLE'),
    (N'PAGE_VERIFY',                   N'CHECKSUM'),
    (N'DB_CHAINING',                   N'OFF'),
    (N'TRUSTWORTHY',                   N'OFF'),
    (N'HONOR_BROKER_PRIORITY',         N'OFF');

DECLARE @Applied TABLE
(
    Ordinal     int IDENTITY(1,1),
    OptionName  sysname,
    Outcome     varchar(10),
    Detail      nvarchar(400)
);

DECLARE @OptionName sysname;
DECLARE @OptionValue nvarchar(20);

DECLARE curOptions CURSOR LOCAL FAST_FORWARD FOR
    SELECT OptionName, OptionValue FROM @Options ORDER BY Ordinal;

OPEN curOptions;
FETCH NEXT FROM curOptions INTO @OptionName, @OptionValue;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @StmtOption = N'ALTER DATABASE ' + QUOTENAME(@DatabaseName)
                    + N' SET ' + @OptionName + N' ' + @OptionValue + N';';

    BEGIN TRY
        EXEC sys.sp_executesql @StmtOption;
        INSERT INTO @Applied (OptionName, Outcome, Detail)
        VALUES (@OptionName, 'OK', @OptionValue);
    END TRY
    BEGIN CATCH
        INSERT INTO @Applied (OptionName, Outcome, Detail)
        VALUES (@OptionName, 'ERRO', ERROR_MESSAGE());
    END CATCH;

    FETCH NEXT FROM curOptions INTO @OptionName, @OptionValue;
END

CLOSE curOptions;
DEALLOCATE curOptions;

/* FILESTREAM: desabilitado, sintaxe propria. */
BEGIN TRY
    SET @StmtOption = N'ALTER DATABASE ' + QUOTENAME(@DatabaseName)
                    + N' SET FILESTREAM ( NON_TRANSACTED_ACCESS = OFF );';
    EXEC sys.sp_executesql @StmtOption;
    INSERT INTO @Applied (OptionName, Outcome, Detail)
    VALUES (N'FILESTREAM', 'OK', N'NON_TRANSACTED_ACCESS = OFF');
END TRY
BEGIN CATCH
    INSERT INTO @Applied (OptionName, Outcome, Detail)
    VALUES (N'FILESTREAM', 'ERRO', ERROR_MESSAGE());
END CATCH;

/* Service Broker: desabilitado. Nao ha fila nem contrato nesta base. */
BEGIN TRY
    SET @StmtOption = N'ALTER DATABASE ' + QUOTENAME(@DatabaseName) + N' SET DISABLE_BROKER;';
    EXEC sys.sp_executesql @StmtOption;
    INSERT INTO @Applied (OptionName, Outcome, Detail)
    VALUES (N'BROKER', 'OK', N'DISABLED');
END TRY
BEGIN CATCH
    INSERT INTO @Applied (OptionName, Outcome, Detail)
    VALUES (N'BROKER', 'ERRO', ERROR_MESSAGE());
END CATCH;

/* ---------------------------------------------------------------------------
   5. Query Store
   ON com limites explicitos. A partir do SQL Server 2022 ele ja vem ligado
   em novas bases; explicitar evita divergencia entre ambientes.

   Opcoes usadas aqui e versao minima:
     OPERATION_MODE, CLEANUP_POLICY, DATA_FLUSH_INTERVAL_SECONDS,
     INTERVAL_LENGTH_MINUTES, MAX_STORAGE_SIZE_MB, QUERY_CAPTURE_MODE,
     SIZE_BASED_CLEANUP_MODE ......................... 2016 (13.x)+
     MAX_PLANS_PER_QUERY ............................. 2017 (14.x)+  (bloco 5b)
     WAIT_STATS_CAPTURE_MODE ......................... 2019 (15.x)+  (default ON)
   --------------------------------------------------------------------------- */

SET @MajorVersion = ISNULL(CAST(SERVERPROPERTY('ProductMajorVersion') AS int), 0);

IF @MajorVersion >= 13
BEGIN
    /* 5a - bloco base, compativel com 2016+ */
    BEGIN TRY
        SET @StmtOption = N'
ALTER DATABASE ' + QUOTENAME(@DatabaseName) + N' SET QUERY_STORE = ON
(
    OPERATION_MODE              = READ_WRITE,
    CLEANUP_POLICY              = ( STALE_QUERY_THRESHOLD_DAYS = 30 ),
    DATA_FLUSH_INTERVAL_SECONDS = 900,
    INTERVAL_LENGTH_MINUTES     = 60,
    MAX_STORAGE_SIZE_MB         = 512,
    QUERY_CAPTURE_MODE          = AUTO,
    SIZE_BASED_CLEANUP_MODE     = AUTO
);';
        EXEC sys.sp_executesql @StmtOption;
        INSERT INTO @Applied (OptionName, Outcome, Detail)
        VALUES (N'QUERY_STORE', 'OK', N'READ_WRITE, 512 MB, AUTO, 30 dias');
    END TRY
    BEGIN CATCH
        INSERT INTO @Applied (OptionName, Outcome, Detail)
        VALUES (N'QUERY_STORE', 'ERRO', ERROR_MESSAGE());
    END CATCH;

    /* 5b - MAX_PLANS_PER_QUERY: 2017+. Evita explosao de planos por query
       em ambiente com muita variacao de parametro. */
    IF @MajorVersion >= 14
    BEGIN
        BEGIN TRY
            SET @StmtOption = N'ALTER DATABASE ' + QUOTENAME(@DatabaseName)
                            + N' SET QUERY_STORE ( MAX_PLANS_PER_QUERY = 200 );';
            EXEC sys.sp_executesql @StmtOption;
            INSERT INTO @Applied (OptionName, Outcome, Detail)
            VALUES (N'QUERY_STORE / MAX_PLANS_PER_QUERY', 'OK', N'200');
        END TRY
        BEGIN CATCH
            INSERT INTO @Applied (OptionName, Outcome, Detail)
            VALUES (N'QUERY_STORE / MAX_PLANS_PER_QUERY', 'ERRO', ERROR_MESSAGE());
        END CATCH;
    END
    ELSE
    BEGIN
        INSERT INTO @Applied (OptionName, Outcome, Detail)
        VALUES (N'QUERY_STORE / MAX_PLANS_PER_QUERY', 'IGNORADO', N'Requer SQL Server 2017 (14.x) ou superior.');
    END
END
ELSE
BEGIN
    INSERT INTO @Applied (OptionName, Outcome, Detail)
    VALUES (N'QUERY_STORE', 'IGNORADO', N'Requer SQL Server 2016 (13.x) ou superior.');
END

/* ---------------------------------------------------------------------------
   6. Verificacao
   Saida pensada como evidencia da fase: o que foi aplicado, o que falhou e
   o estado efetivo da base e dos arquivos.
   --------------------------------------------------------------------------- */

PRINT N'';
PRINT N'--- Resultado da aplicacao ---';

SELECT Ordinal, OptionName, Outcome, Detail
FROM @Applied
ORDER BY CASE Outcome WHEN 'ERRO' THEN 0 WHEN 'IGNORADO' THEN 1 ELSE 2 END, Ordinal;

IF NOT EXISTS (SELECT 1 FROM @Applied WHERE Outcome = 'ERRO')
    PRINT N'Todas as opcoes foram aplicadas sem erro.';
ELSE
    PRINT N'Atencao: ha opcoes com erro. Ver lista acima.';

PRINT N'';
PRINT N'--- Estado efetivo da base ---';

SET @Stmt = N'
SELECT name,
       collation_name,
       recovery_model_desc,
       page_verify_option_desc,
       is_auto_close_on,
       is_auto_shrink_on,
       is_trustworthy_on,
       is_broker_enabled,
       is_read_committed_snapshot_on,
       is_arithabort_on,
       is_quoted_identifier_on,
       is_ansi_nulls_on,
       is_fulltext_enabled
FROM sys.databases
WHERE name = N''' + @DatabaseName + N''';';

EXEC sys.sp_executesql @Stmt;

PRINT N'';
PRINT N'--- Arquivos ---';

SET @Stmt = N'
SELECT file_id,
       type_desc,
       name,
       physical_name,
       size / 128 AS size_mb,
       CASE WHEN max_size = -1 THEN NULL ELSE max_size / 128 END AS max_size_mb,
       growth,
       is_percent_growth
FROM ' + QUOTENAME(@DatabaseName) + N'.sys.database_files
ORDER BY file_id;';

EXEC sys.sp_executesql @Stmt;

IF @MajorVersion >= 13
BEGIN
    PRINT N'';
    PRINT N'--- Query Store ---';

    SET @Stmt = N'
SELECT actual_state_desc,
       readonly_reason,
       desired_state_desc,
       query_capture_mode_desc,
       size_based_cleanup_mode_desc,
       stale_query_threshold_days,
       max_storage_size_mb,
       current_storage_size_mb
FROM ' + QUOTENAME(@DatabaseName) + N'.sys.database_query_store_options;';

    EXEC sys.sp_executesql @Stmt;
END

PRINT N'';
PRINT N'Proximo passo: schemas-and-conventions.sql (schemas dbo/tools/logs/audit).';
GO
