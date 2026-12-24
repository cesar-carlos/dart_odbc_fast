# A · Parâmetros grandes no SQL Server

[Plano e ambiente de validação](../PLANO_ISSUE_22.md#ambiente-sql-para-a-e-b) · [Mapa de consultas](../queries.md)

**Objetivo** — recuperar o valor integral em ambos os lados do limite de
8.000 bytes, sem `HY104`, truncamento ou mudança de tipo para o consumidor.

Os itens marcados registram código e testes implementados. Consulte a
[evidência por ambiente](../PLANO_ISSUE_22.md#comprovação-por-frente)
antes de considerar o defeito resolvido.

## 1. Reproduzir antes da mudança

- [x] Criar `test/e2e/mssql_large_parameters_test.dart`. Usar
  `executeQueryParamValues` em `SELECT CAST(? AS NVARCHAR(MAX)) AS v` e
  `SELECT CAST(? AS VARBINARY(MAX)) AS v`. Conferir uma linha, valor exato,
  tamanho e, para binário, igualdade byte a byte.
- [x] Repetir por `prepare` e `executePreparedParamValues`, alternando
  pequeno, grande e pequeno no mesmo statement. Fechar o statement em
  `finally` e liberar a conexão. Registrar o SQLSTATE estruturado na falha.

| Caso permanente | Entradas determinísticas |
| --- | --- |
| `should_preserve_text_when_input_crosses_8000_bytes` | ASCII com 7.999, 8.000 e 8.001 bytes. Repetir com `ParamValueString` e `typedParam(SqlDataType.text, valor)` via `paramValuesFromObjects`. |
| `should_preserve_utf8_when_byte_count_exceeds_character_count` | Ciclar `ñáéíóú€` por 3.733 e 3.734 caracteres, verificando 7.999 e 8.001 bytes UTF-8. Repetir `ñ` 4.000 e 4.001 vezes. |
| `should_preserve_binary_when_input_exceeds_8000_bytes` | `Uint8List` com `i % 251` em 7.999, 8.000, 8.001 e 1.048.576 bytes, incluindo zeros internos. |
| `should_rebind_when_prepared_parameter_size_changes` | Reutilizar o handle e intercalar tamanhos. Cobrir também vazio e `NULL` como estados distintos. |
| `should_store_full_values_when_inserting_into_max_columns` | Inserir em variável de tabela, validar `OUTPUT inserted` e `DATALENGTH` até 200.000 caracteres e 1 MiB. |
| `should_preserve_max_inputs_when_using_directed_params` | Enviar texto e binário a `sys.sp_executesql` e conferir a saída inteira e os valores devolvidos. |
| `should_preserve_max_inputs_when_streaming_multiple_results` | Alternar entradas pequenas e grandes em dois resultados por streaming. |
| `should_read_large_binary_after_a_block_fetched_result` | Ler inteiros e `NULL`, depois 8.001 bytes por `SQLGetData`, com e sem streaming. |

O [teste nativo de lotes](../../../native/odbc_engine/tests/e2e_statement_reuse_test.rs)
confere 4.001 caracteres com e sem parâmetros adicionais, inclusive `NULL`.
Os [comandos da matriz](../../TESTING.md#issue-22-regressions) exigem uma base descartável.

## 2. Corrigir no ponto de vinculação

- [x] Seguir a [conversão Dart](../../../lib/infrastructure/native/protocol/param_value_conversion.dart)
  até [param_value_to_input_parameter](../../../native/odbc_engine/src/protocol/param_value/mod.rs).
  Verificar [execução direta](../../../native/odbc_engine/src/engine/core/execution/mod.rs)
  e [cache de statements](../../../native/odbc_engine/src/handles/cached_connection.rs).
- [x] Selecionar o tipo de valor grande para SQL Server na fronteira que
  conhece o driver. Validar `SQL_SS_LENGTH_UNLIMITED` ou o mapeamento
  equivalente de `odbc-api`. Diferenciar `ColumnSize`, comprimento real em
  bytes e unidades UTF-16. Preservar o tamanho real do buffer, tipos
  descritos de `NULL` e o limite do protocolo.
- [x] Evitar mudanças globais nos plugins e no formato de `ParamValue`.
  Cobrir binário também no Windows. Uma alteração para Unicode sozinha
  não resolve o caminho binário.

## 3. Evidência e aceite

Adicionar [testes Rust de parâmetros](../../../native/odbc_engine/src/protocol/param_value/tests.rs)
para a seleção de tipo e tamanho, incluindo um driver de controle. Ampliar os
[testes Dart](../../../test/infrastructure/native/protocol/param_value_test.dart)
para comparar os bytes serializados das formas tipada e comum.

Após criar os testes, executar a partir da raiz.

```sh
cargo test --manifest-path native/Cargo.toml -p odbc_engine --lib protocol::param_value
dart test test/infrastructure/native/protocol/param_value_test.dart
dart test test/e2e/mssql_large_parameters_test.dart --reporter expanded
```

Aceitar quando os valores voltarem íntegros nos drivers 17 e 18, inclusive
para statements reutilizados. Verificar o comportamento com e sem
`statement-handle-reuse` e manter a compatibilidade com outros drivers.
Atualizar [o contrato de parâmetros](../../notes/TYPE_MAPPING.md).
