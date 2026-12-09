# external

Dependencias de terceiros. Nenhum codigo de terceiro e versionado.

## Versionado

| Arquivo | Papel |
|---|---|
| manifest.json | Declarativo: origem, licenca, assets, destino. Editado a mao. |
| manifest.lock.json | Resolvido: branch e commit por dependencia. Gerado. |
| fetch-external.ps1 | Resolve pins e baixa para .cache |
| verify-integrity.ps1 | Confere SHA-256 contra SHA256SUMS.txt |
| deploy-external.ps1 | Aplica na base correta, na ordem de deploy.order |

.cache/ nao e versionado. Ver .gitignore na raiz.

## Execucao

    cd 01-dba-repository\external
    .\fetch-external.ps1 -ResolvePins
    .\fetch-external.ps1
    .\verify-integrity.ps1
    .\deploy-external.ps1

## Destino dos objetos

| Dependencia | Base |
|---|---|
| Ola Hallengren (4 scripts) | DBA_PerformanceHub |
| sp_WhoIsActive | master |

## Atualizar uma dependencia

1. `.\fetch-external.ps1 -ResolvePins`
2. `.\fetch-external.ps1 -Force`
3. `.\verify-integrity.ps1`
4. Commit de manifest.lock.json

## Instalacao manual

Licenca impede download automatico. Abra o link, baixe, e execute no SSMS
com DBA_PerformanceHub selecionado.

| Script | Autor | Motivo | Link |
|---|---|---|---|
| sp_IndexAnalysis | Jason Strate | Redistribuicao proibida | https://github.com/wgbartley/sqlserver_indexanalysis |
| sp_SQLskills_CheckPlanCache | SQLskills | Uso nao comercial | https://www.sqlskills.com/blogs/kimberly/plan-cache-adhoc-workloads-and-clearing-the-single-use-plan-cache-bloat/ |

## Fornecidos por outros projetos

| Objeto | Origem | Motivo |
|---|---|---|
| sp_blocked_process_report_viewer | https://github.com/robsonsestrem/mssql-xe-observability | Mesmo objeto em DBA_PerformanceHub. Um dono por objeto: evita last-deploy-wins. |

## Referencia bibliografica

| Material | Autor | Link |
|---|---|---|
| Compression savings | Eitan Blumin | https://eitanblumin.com/ |
| Fill factor por page split | Tracy Boggiano | https://tracyboggiano.com/ |
| Acervo pessoal T-SQL | Robson Sestrem | https://github.com/robsonsestrem/mssqlserver-solution-explorer |
