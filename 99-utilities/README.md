# 99-utilities

Índice de utilitários transversais deste projeto.

Esta pasta não contém código próprio. As ferramentas aqui indexadas vivem no
acervo pessoal, versionadas em repositório separado, com histórico e evolução
próprios.

## Acervo de origem

| Campo | Valor |
|---|---|
| Repositório | https://github.com/robsonsestrem/mssqlserver-solution-explorer |
| Autor | Robson Sestrem |
| Licença | MIT |
| Papel | Biblioteca de consulta T-SQL |
| Base do acervo | `SQL-EXPERIENCE/`, aberta como solution no SSMS |

## Referência fixada

Link para `main` é alvo móvel: se uma pasta for renomeada ou um script
removido, o link quebra sem aviso. Para referência estável, use o commit.

    git ls-remote https://github.com/robsonsestrem/mssqlserver-solution-explorer HEAD

O SHA retornado entra no lugar de `<commit>` nos links abaixo. Ao atualizar a
referência, troque o SHA e a data nesta seção.

    commit : <commit>
    data   : <AAAA-MM-DD>

No GitHub, abrir um arquivo e pressionar `y` converte a URL atual em permalink
do commit exibido, sem copiar o SHA manualmente.

## Mapa de consulta

Caminhos de pasta, não de arquivo. Consulte o conteúdo para localizar o script.

| Tema no acervo | Utilidade para este projeto | Fases |
|---|---|---|
| `TROUBLESHOOTING-SETTINGS` | Parâmetros de instância e configuração de banco | 02, 03 |
| `TROUBLESHOOTING-CPU` | Consumo de CPU e pressão de scheduler | 02, 06 |
| `TROUBLESHOOTING-MEMORY` | Buffer pool, PLE, memory grants | 02, 06 |
| `TROUBLESHOOTING-IO` | Latência de leitura e escrita, arquivos | 03, 04 |
| `TROUBLESHOOTING-LOGS` | Log de transação, VLF, crescimento | 04 |
| `TROUBLESHOOTING-OBJECTS` | Índices, estatísticas, fragmentação | 05 |
| `TROUBLESHOOTING-EVENTS` | Extended Events e auditoria | 09 |
| `BEST-PRACTICE-PERFORMANCE` | Padrões de query e reescrita | 05, 06 |
| `SECURITY` | Logins, roles, permissões | 07 |
| `TROUBLESHOOTING-BACKUP-RESTORE` | Consulta apenas. Backup está fora do escopo | — |

## Regra desta pasta

Só entra aqui arquivo usado por três ou mais fases.

Script usado por uma fase mora naquela fase. Usado por duas, é promovido a
`01-dba-repository/objects/own/` e chamado por ambas, não copiado. Se não
atende à regra, fica no acervo e é referenciado por link, sem cópia local.

## Aviso sobre o acervo

O acervo é biblioteca, não fonte de deploy. Contém material histórico,
versões diferentes do mesmo script e scripts de origem externa com licença não
verificada.

Nenhum script do acervo deve ser executado em produção sem revisão. O que este
projeto executa está em `02-` a `09-`, versionado aqui, com README próprio.

## Licença

MIT, do mesmo mantenedor deste repositório. Sem restrição de redistribuição,
mas a prática adotada é referenciar por link em vez de copiar, para que a
evolução do acervo não exija sincronização manual entre os dois repositórios.
