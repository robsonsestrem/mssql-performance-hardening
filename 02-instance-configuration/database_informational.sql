/*
 *
    OBJETIVO: Listar informativos das databases da instância: estado, recovery model, tamanho total, de dados
              e de log (alocado e utilizado), data e tamanho do último backup FULL e de LOG, e a localização
              física dos arquivos de cada database.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://stackoverflow.com/questions/18014392/select-sql-server-database-size
 *
 */
--==========================================================================================================
-- Recria a tabela temporária que guarda o espaço utilizado (dados e log) de cada database
--==========================================================================================================
IF OBJECT_ID('tempdb.dbo.#space') IS NOT NULL
    DROP TABLE #space

CREATE TABLE #space
(
    database_id INT PRIMARY KEY
    , data_used_size DECIMAL(18,2)
    , log_used_size DECIMAL(18,2)
)

DECLARE @SQL NVARCHAR(MAX)

--==========================================================================================================
-- Monta o SQL dinâmico que, para cada database online, calcula o espaço utilizado em MB (dados e log)
--==========================================================================================================
SELECT @SQL = STUFF(
    (
        SELECT '
    USE [' + d.name + ']
    INSERT INTO #space (database_id, data_used_size, log_used_size)
    SELECT
        DB_ID()
        , SUM(CASE WHEN [type] = 0 THEN space_used END)
        , SUM(CASE WHEN [type] = 1 THEN space_used END)
    FROM (
        SELECT
            s.[type]
            , SUM(FILEPROPERTY(s.name, ''SpaceUsed'') * 8. / 1024) AS space_used
        FROM sys.database_files AS s
        GROUP BY s.[type]
    ) AS t;'
        FROM sys.databases AS d
        WHERE d.[state] = 0
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 2, '')

EXEC sys.sp_executesql @SQL

--==========================================================================================================
-- Consulta final: tamanhos alocados e utilizados, últimos backups e localização dos arquivos por database
--==========================================================================================================
SELECT
    d.database_id
    , d.name
    , d.state_desc
    , d.recovery_model_desc
    , t.total_size
    , t.data_size
    , s.data_used_size
    , t.log_size
    , s.log_used_size
    , bu.full_last_date
    , bu.full_size
    , bu.log_last_date
    , bu.log_size_bkp
    , file_location.[Database_File_Location]
FROM
(
    -- Tamanho alocado (MB) de log, dados e total por database
    SELECT
        database_id
        , CAST(SUM(CASE WHEN [type] = 1 THEN size END) * 8. / 1024 AS DECIMAL(18,2)) AS log_size
        , CAST(SUM(CASE WHEN [type] = 0 THEN size END) * 8. / 1024 AS DECIMAL(18,2)) AS data_size
        , CAST(SUM(size) * 8. / 1024 AS DECIMAL(18,2)) AS total_size
    FROM sys.master_files
    GROUP BY database_id
) AS t
INNER JOIN sys.databases AS d
    ON d.database_id = t.database_id
-- Concatena o caminho físico de todos os arquivos da database
OUTER APPLY (
    SELECT
        (
            SELECT ISNULL(m.physical_name, '') + '; '
            FROM sys.master_files AS m
            WHERE m.database_id = d.database_id
            FOR XML PATH('')
        ) AS [Database_File_Location]
) AS file_location
LEFT JOIN #space AS s
    ON d.database_id = s.database_id
-- Último backup FULL (D) e de LOG (L) de cada database
LEFT JOIN
(
    SELECT
        database_name
        , MAX(CASE WHEN [type] = 'D' THEN backup_finish_date END) AS full_last_date
        , MAX(CASE WHEN [type] = 'D' THEN backup_size END) AS full_size
        , MAX(CASE WHEN [type] = 'L' THEN backup_finish_date END) AS log_last_date
        , MAX(CASE WHEN [type] = 'L' THEN backup_size END) AS log_size_bkp
    FROM
    (
        -- Backups numerados do mais recente para o mais antigo, por database e tipo (RowNum = 1 é o último)
        SELECT
            s.database_name
            , s.[type]
            , s.backup_finish_date
            , CAST(
                CASE
                    WHEN s.backup_size = s.compressed_backup_size THEN s.backup_size
                    ELSE s.compressed_backup_size
                END / 1048576.0 AS DECIMAL(18,2)
            ) AS backup_size
            , ROW_NUMBER() OVER (PARTITION BY s.database_name, s.[type] ORDER BY s.backup_finish_date DESC) AS RowNum
        FROM msdb.dbo.backupset AS s
        WHERE s.[type] IN ('D', 'L')
    ) AS f
    WHERE f.RowNum = 1
    GROUP BY f.database_name
) AS bu
    ON d.name = bu.database_name
ORDER BY t.database_id ASC
