# B · Literais Unicode em comandos SQL

[Plano e ambiente de validação](../PLANO_ISSUE_22.md#ambiente-sql-para-a-e-b) · [Mapa de consultas](../queries.md)

**Objetivo** — preservar o texto SQL desde o Dart até o SQL Server. Uma
leitura correta da coluna não basta para comprovar o que o servidor recebeu.

Os itens marcados registram código e testes implementados. Consulte a
[evidência por ambiente](../PLANO_ISSUE_22.md#comprovação-por-frente)
antes de considerar o defeito resolvido.

## 1. Separar as causas

- [x] Criar `test/e2e/mssql_unicode_sql_test.dart`. No cliente Linux, com
  `executeQueryParamValues` e lista vazia, repetir a consulta original.

```sql
SELECT N'Ñandú áé' AS s, LEN(N'Ñandú áé') AS len, UNICODE(N'Ñ') AS u
```

- [x] `should_preserve_unicode_when_sql_contains_a_literal` exige
  exatamente `Ñandú áé`, `8` e `209`. O relato informa `12` e `195`.
  Se os números estiverem corretos e o texto divergir, investigar a leitura.
  Se os números divergirem, a alteração já ocorreu antes da leitura.
- [x] `should_preserve_unicode_when_statement_is_prepared` repete a
  verificação com `prepare` e `executePreparedParamValues`. Usar na mesma
  conexão uma consulta ASCII com `?` vinculado ao mesmo texto como controle.
  Comparar execução direta, preparada e com cache.
- [x] Testar ASCII, português com acentos e um literal fora do plano básico
  Unicode. Comparar o texto do último caso sem presumir como a collation
  conta pares substitutos. Registrar o locale efetivo, inclusive com
  `LANG=C.UTF-8`.

## 2. Isolar a conversão antes de escolher a correção

- [x] Conferir [UTF-8 no Dart](../../../lib/infrastructure/native/bindings/sql_pointer_cache.dart),
  [entrada FFI](../../../native/odbc_engine/src/ffi/query/helpers.rs),
  [execução](../../../native/odbc_engine/src/engine/core/execution/mod.rs)
  e [configuração de odbc-api](../../../native/odbc_engine/Cargo.toml).
- [x] Comparar as chamadas estreitas e largas no mesmo driver e locale.
  Verificar a conversão do unixODBC. O teste isolado anterior reproduziu
  os números com uma simulação e não identifica a camada responsável.
- [x] Se a API larga resolver a reprodução, validar `SQLExecDirectW` e
  `SQLPrepareW`, comprimento em unidades UTF-16 e tempo de vida dos buffers.
  Avaliar o alcance da feature `wide` antes de ativá-la globalmente.
  Preservar a entrada UTF-8 pública, SQL parametrizado, diagnósticos e ABI.
  Não alterar o locale global do processo nem reescrever literais.

O [controle SQLite](../../../test/e2e/sqlite_unicode_sql_test.dart) detectou
perda de caracteres no caminho largo para um driver com entrada ANSI.
O unixODBC 2.3.9 escolhe a conversão ao alocar a conexão. O
[escopo de locale da thread](../../../native/odbc_engine/src/handles/connection_locale.rs)
usa UTF-8 durante a conexão direta ou pelo pool e restaura o locale anterior.
O controle passou nos dois modos de cache.

## 3. Evidência e aceite

Adicionar teste unitário junto ao código de conversão alterado para texto
vazio, ASCII, acentos e pares substitutos. Após criar o teste E2E, executar
na raiz.

```sh
cargo tree --locked --manifest-path native/Cargo.toml -p odbc_engine -e features -i odbc-api
dart test test/e2e/mssql_unicode_sql_test.dart --reporter expanded
```

Exigir o resultado esperado nos drivers 17 e 18. Reexecutar a
[matriz de parâmetros](parameters.md) após integrar A. Verificar também
Windows e um driver Linux de outro banco se mudar a configuração global.
Registrar no [guia de capacidades](../../CAPABILITIES_v3.md) apenas as
combinações de driver e plataforma efetivamente comprovadas.
