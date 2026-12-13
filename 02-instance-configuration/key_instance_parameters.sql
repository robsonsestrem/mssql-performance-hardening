/*
 *
    OBJETIVO: Verificar os principais parâmetros de configuração da instância SQL Server (paralelismo, memória,
              CLR, xp_cmdshell, Database Mail, conexões remotas, entre outros), listando nome, valor configurado
              e descrição a partir de sys.configurations.

    PROJETO: mssql-performance-hardening

    AUTHOR: Robson Sestrem

    REFERÊNCIAS DE URL:
    https://learn.microsoft.com/sql/relational-databases/system-catalog-views/sys-configurations-transact-sql
 *
 */
--=================================================================================================
-- Lista os parâmetros de instância mais relevantes para auditoria e tuning, ordenados pelo nome
--=================================================================================================
SELECT
    [name]
    , [value]
    , [description]
FROM
    sys.configurations
WHERE
    [name] IN (
        'max degree of parallelism'
        , 'cost threshold for parallelism'
        , 'min server memory (MB)'
        , 'max server memory (MB)'
        , 'clr enabled'
        , 'xp_cmdshell'
        , 'Ole Automation Procedures'
        , 'user connections'
        , 'fill factor (%)'
        , 'cross db ownership chaining'
        , 'remote access'
        , 'default trace enabled'
        , 'external scripts enabled'
        , 'Database Mail XPs'
        , 'Ad Hoc Distributed Queries'
        , 'SMO and DMO XPs'
        , 'clr strict security'
        , 'remote admin connections'
    )
ORDER BY
    [name]
