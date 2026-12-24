# Convenções da FFI

Consulte o [índice de símbolos](../../doc/API_SURFACE.md#1-ffi--superfície-c-abi)
para localizar a função e o [guia de chamadas](ffi_api.md) para a sequência de uso.
Cada operação define o significado do retorno.

## Códigos de retorno

| Operação | Como interpretar |
| --- | --- |
| Criação de um handle | Um ID positivo identifica o recurso. Zero indica falha de criação. |
| Cópia via `write_ffi_output_buffer` | `0` indica sucesso, `-1` indica erro e `-2` indica capacidade insuficiente. |
| Leitura de diagnóstico estruturado | `1` pode indicar ausência de diagnóstico. |
| `odbc_async_poll` | `0` confirma a consulta de estado. Leia `out_status` para saber se a operação terminou, falhou ou foi cancelada. |
| Commit ou rollback local | `0` consome o handle com sucesso. `1` indica falha terminal. `2` mantém o handle ocupado. [Contrato de conclusão](ffi_api.md#odbc_transaction_committxn_id---int). |

## Contrato de `out_written`

No [escritor de saída compartilhado](../odbc_engine/src/ffi/global_state.rs),
o sucesso informa quantos bytes foram copiados. Com capacidade insuficiente,
`set_out_written_needed` informa o tamanho necessário. Um ponteiro inválido
pode encerrar a chamada antes da escrita. Inicialize o campo a cada chamada
e use o comprimento conforme o status da função.

Antes de repetir uma operação após `-2`, confirme se a função permite reler
o resultado. Um buffer pequeno não comprova que o banco deixou de executar
o SQL.

## Geração de IDs

Trate cada ID como opaco e vinculado ao recurso de origem. Os
[registros de estado](../odbc_engine/src/ffi/state/) gerenciam a alocação
e a validade dos handles. Consulte o [registro de pools](../odbc_engine/src/ffi/state/pools.rs)
para a reserva de conexões e a verificação de colisões.

## Validação de ponteiros

As responsabilidades do chamador e os limites das verificações de ponteiros
estão nas [regras de FFI](../../.cursor/rules/rust_ffi.mdc). Para liberação,
distinga [buffers de resultados](zero_copy_ffi_evaluation.md) de
[buffers descomprimidos pelo Rust](../odbc_engine/src/ffi/columnar_decompress.rs).
