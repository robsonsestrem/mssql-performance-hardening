# Matriz de conexao - sqlcmd

## Por que isso existe

O ODBC Driver 18 mudou o padrao de `Encrypt` de `no` para `yes`.
Com criptografia ligada e validacao de certificado ativa, o nome usado em
`-S` precisa constar no CN ou no SAN do certificado do servidor.

O SQL Server instala com certificado autoassinado cujo CN e apenas o nome
da maquina. Conectar por `localhost` ou IP falha com:

    SSL Provider: The target principal name is incorrect.

## Matriz

| Cenario | `-S` correto | Auth | `-C` | Motivo |
|---|---|---|---|---|
| Container Docker local | `localhost,1433` | `-U sa` | Obrigatorio | Certificado autoassinado, CN != localhost |
| Instancia Windows default | `.` ou `localhost` | `-E` | Obrigatorio | Mesmo motivo |
| Host cujo nome bate com o CN | `OSIRIS-DATABASE` | `-U sa` | Desnecessario | Nome presente no certificado |
| Producao com cert de CA + FQDN | `sql01.dominio.local` | `-E` ou `-U` | Nunca | Validacao real, sem risco de interceptacao |
| Azure SQL Database | `srv.database.windows.net` | `-U` | Nunca | Certificado publico confiavel |
| Azure SQL Managed Instance | `mi.nome.database.windows.net` | `-U` | Nunca | Idem |

## Como descobrir o nome correto

    sqlcmd -S localhost -U sa -C -Q "SET NOCOUNT ON; SELECT SERVERPROPERTY('ServerName');"

Use o valor retornado em `-S`. Ele e o CN do certificado autoassinado.

Para inspecionar o certificado real:

    sqlcmd -S <host> -E -Q "SELECT * FROM sys.dm_server_certificates"

## Senha

Nunca use `-P`. Dois motivos:

1. Fica gravada no historico do PSReadLine e no `.bash_history`
2. Fica visivel no `Get-Process` para qualquer usuario da maquina

Use uma destas vias:

| Via | Como |
|---|---|
| Prompt interativo | omita `-P`; o sqlcmd pede a senha |
| Variavel de ambiente | `SQLCMDPASSWORD` (preferida em automacao) |

    $env:SQLCMDPASSWORD = 'senha'
    sqlcmd -S OSIRIS-DATABASE -U sa -Q "SELECT @@VERSION"
    Remove-Item Env:\SQLCMDPASSWORD

`-E` ignora `SQLCMDPASSWORD`. Nao combine `-E` com `-U` ou `-P`.

## Variantes do sqlcmd

Existem duas, com flags diferentes em alguns pontos:

| | sqlcmd (ODBC) | sqlcmd (Go) |
|---|---|---|
| Origem | mssql-tools / SSMS | download avulso |
| Trust cert | `-C` | `-C` / `--trust-server-certificate` |
| Encrypt optional | `-No` | `--encrypt optional` |

Confirme a variante instalada:

    sqlcmd -?

## Riscos de `-C`

`-C` desliga a validacao do certificado. Isso anula o proposito do TLS:
o cliente aceita qualquer certificado apresentado, o que abre espaco para
interceptacao em rede. Aceitavel em laboratorio e container local.
Inaceitavel em producao com dado sensivel.

Se o ambiente de producao usa `-C`, o caminho correto e emitir certificado
de CA interna e distribuir a cadeia para os clientes.

## Parametros recomendados nos scripts

| Flag | Efeito |
|---|---|
| `-b` | encerra com codigo de erro em caso de falha; sem ele o script "passa" mesmo falhando |
| `-I` | liga QUOTED_IDENTIFIER; sem isso procedures nascem com a opcao OFF gravada |
| `-l 30` | timeout de login de 30s, evita espera longa em host errado |
| `-C` | trust server certificate; ver matriz acima |
