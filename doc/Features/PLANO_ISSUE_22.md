# Plano de correção da issue #22

**24/12/2026 — revisão da 5.0.8.** A comparação inicial da
[issue #22](https://github.com/cesar-carlos/dart_odbc_fast/issues/22)
usou a 5.0.6 (`7fc5c88`) e a árvore corrigida sobre a mesma base.
Na [CI da 5.0.7](https://github.com/cesar-carlos/dart_odbc_fast/actions/runs/51616212264),
os testes com os drivers 17 e 18 passaram. A descoberta automática da
DLL falhou no Windows. A [correção da 5.0.8](issue-22/bundle.md#regressão-no-windows-na-508)
passou localmente e aguarda confirmação no GitHub Actions.

| Frente | 5.0.6 | Código corrigido |
| --- | --- | --- |
| [A - Parâmetros](issue-22/parameters.md) | Os quatro casos falharam com `HY104`. | Texto e binário voltaram íntegros, inclusive com parâmetros reutilizados, texto de 200.000 caracteres e binário de 1 MiB. |
| [B - Unicode](issue-22/unicode.md) | O servidor retornou `LEN=12` e `UNICODE=195`. | O literal retornou `Ñandú áé`, `8` e `209` em execução direta e preparada. A verificação com emoji também passou. |
| [C - CLI](issue-22/bundle.md) | O executável movido retornou 255 nos dois sistemas. O caminho explícito funcionou. | Saída 0 e símbolo `odbc_init` no Linux e no Windows. Os três testes passaram em cada sistema, incluindo os controles de override inválido e biblioteca ausente. |

## Comprovação por frente

Cliente e servidor em contêineres separados no Docker Desktop com WSL 2.
Cliente Ubuntu 22.04.5 x64, unixODBC 2.3.9, `LANG=C.UTF-8`, Rust 1.93.0,
`odbc-api 20.2.0` e Dart 3.14.3. O relato usava Dart 3.11.5. O lockfile do
repositório requer Dart 3.12 ou superior. `dart pub get --enforce-lockfile`
passou nos dois sistemas sem substituir dependências. Servidor descartável
SQL Server 2022 CU27 Developer 16.0.4295.3, base `OdbcRegression` com
`SQL_Latin1_General_CP1_CI_AS`. Nenhuma porta publicada no host.

| Driver | Cache de statements | 5.0.6 | Primeira correção |
| --- | --- | --- | --- |
| Microsoft 17.12.1.1 | Ligado | 0/7 | 7/7 |
| Microsoft 17.12.1.1 | Desligado | 0/7 | 7/7 |
| Microsoft 18.7.2.1 | Ligado | 0/7 | 7/7 |
| Microsoft 18.7.2.1 | Desligado | 0/7 | 7/7 |
| SQLite3 ODBC 0.9998 em memória | Ligado e desligado | 2/2 | 2/2 |

Os mesmos testes e asserções rodaram com os quatro binários. O controle
SQLite detectou uma regressão intermediária após a ativação de `wide`.
O ajuste do locale da thread durante a conexão corrigiu a conversão
do unixODBC para o driver ANSI. Com `LC_ALL=C` e cache ligado, os 15 casos
adicionais passaram. `nm -D` confirmou a troca de `SQLExecDirect` e
`SQLPrepare` pelas variantes `W`. No Dart 3.14.3, o CLI Linux expõe o
objeto AOT em `Platform.script` e o executável em `Platform.resolvedExecutable`.
No [teste adicional com Dart 3.11.5](issue-22/bundle.md#verificação-adicional-no-dart-3115),
ambos apontaram para o executável.

### Revisão após o primeiro aceite

A ampliação dos testes revelou `HY104` nas chamadas com parâmetros de saída
e falha no streaming com entradas grandes. A vinculação de entradas MAX
agora é compartilhada com esses caminhos e com o executor nativo de lotes.
O teste de inserção em variável de tabela e o de lotes já passavam antes
dessa revisão.

Outro caso reproduziu `HY109` ao ler um binário após um resultado de
inteiros em blocos. A desvinculação dos buffers agora restaura
`SQL_ATTR_ROW_ARRAY_SIZE=1`, permitindo usar `SQLGetData` no resultado
seguinte. A regressão cobre leitura completa e streaming com o lote padrão.

Nos drivers 17 e 18, com e sem cache, cada combinação passou em 11 testes
Dart de SQL Server, 1 teste Rust de lotes e 1 controle SQLite. As quatro
combinações passaram com `LANG=C.UTF-8` e novamente com `LC_ALL=C`.
A comparação histórica com 5.0.6 acima cobre apenas os sete casos iniciais.

### SHA-256 dos artefatos testados

| Sistema e build | SHA-256 |
| --- | --- |
| Linux 5.0.6, cache ligado | `ff61c98566d257dfd897592906de9e74006e91361f966efa3dee5b1f50c3e871` |
| Linux 5.0.6, cache desligado | `2c03cdde56ad7107d57f5431f3aa82403237398dc5457a68e281cf425f5eb911` |
| Linux inicial, cache ligado | `923fc0895e566df43f75692ff54bf0d2ac30e521d3619ff75e4eb08a1efbdfe0` |
| Linux inicial, cache desligado | `ad3d592d4e2cbc9e35ed72df19e85b8c25f1275fa6baee5e93a39f64f8172821` |
| Windows x64 inicial, cache ligado | `65df6c4688a344756b00fa64441d0e6796e51f5417e955a42d3f88b728ad4ec7` |
| Linux revisado, cache ligado | `ef12f420e3ac7381e087ebcc27cdebbdf514498c8727fed333404ccccb93af90` |
| Linux revisado, cache desligado | `f9931c7671b51a7c49f46237081957cb829c12ffc06284346e7ff2d64c78b0d5` |
| Windows x64 revisado, cache ligado | `5a6acedd1bfd8189005e341e5a5d7c8746e6212178d543014562272cdbdba48c` |

### Verificações locais

Linux, a partir de `native/`, com os dois perfis descritos no
[guia](../TESTING.md#issue-22-regressions). A suíte Rust teve 2.081 aprovações
e cinco testes já marcados como ignorados. A suíte Rust de biblioteca sem
cache no Linux e a padrão no Windows tiveram 1.910 aprovações e um teste
ignorado cada. A suíte Dart de unidades passou com 1.778 testes no Linux
após isolar o diagnóstico simulado de `OdbcAdminRunner` dos erros nativos
de outros testes. No Windows passaram 187 testes
de hooks, parâmetros, loader, CLI e documentação.

```sh
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace -- --test-threads=1
cargo test --locked -p odbc_engine --no-default-features --features observability,block-cursor-fetch --lib -- --test-threads=1
```

Na raiz, `dart tool/check_ffi_exports.dart` conferiu 113 símbolos.
`dart analyze` passou nos arquivos Dart da correção. Na árvore completa
há dois avisos informativos de vírgula em `docs_contract_test.dart` e um
de `dart:mirrors` em `worker_metrics_fixture.dart`. A CI foi verificada
com `actionlint 1.7.12`. Para repetir sem banco, definir
`ODBC_EXAMPLE_DISABLE_DSN=1` e `ODBC_TEST_CLI_BUNDLE=1`.

```sh
dart test test/application test/domain test/infrastructure test/hook test/helpers/database_detection_test.dart
dart test -r expanded test/integration/cli_bundle_test.dart
dart test -r expanded test/documentation test/example
```


## Ambiente SQL para A e B

1. Usar uma instância descartável de SQL Server 2022 e uma base de teste
   dedicada. Reproduzir primeiro com cliente Ubuntu 22.04 x64, unixODBC 2.3.9,
   Driver 17.12.1.1, Dart 3.11.5 e, quando disponível, CU27 com a collation
   `SQL_Latin1_General_CP1_CI_AS`. Registrar desvios. Repetir com Driver 18.
2. Executar **Dart e Rust no Linux**. No Windows, conferir `wsl --status`,
   `wsl -l -v` e `docker version`. Se necessário, habilitar o mecanismo WSL 2
   do Docker Desktop e a integração com a distribuição de teste. Sem acesso
   local, usar um executor Linux. O SQL Server sozinho no Docker não testa
   o cliente Linux.
3. Para cada revisão, usar `cargo build --locked --release --manifest-path native/Cargo.toml`
   e apontar `ODBC_FAST_NATIVE_LIBRARY` para o artefato dessa revisão.
   **Remover essa variável no teste C.** Registrar versão do SDK, driver,
   locale, SO e checksum do binário. Comparar também o artefato publicado
   5.0.6 se o defeito não aparecer na compilação local.
4. Usar [os helpers existentes](../../test/helpers/load_env.dart),
   `ENABLE_E2E_TESTS=1` e `ODBC_TEST_DSN` protegido. Validar o destino e
   priorizar `SELECT` conforme as [regras de banco](../../.cursor/rules/sql_odbc_safety.mdc#live-database-tests).
   Na execução obrigatória, ausência de driver, DSN ou testes executados
   bloqueia a validação. Fora desse ambiente, informar o motivo do salto.

## Integração e encerramento

- [x] Configurar a [CI](../../.github/workflows/ci.yml) para hooks e CLI
  nos dois sistemas. A matriz SQL usa uma instância descartável por driver,
  valida os 11 casos Dart e o lote nativo com e sem cache e inclui um
  controle SQLite por perfil.
- [x] Atualizar os [comandos](../TESTING.md), o [contrato](../notes/TYPE_MAPPING.md),
  o [build](../BUILD.md) e o [changelog](../../CHANGELOG.md).
- [ ] Confirmar na CI da 5.0.8 o carregamento automático da DLL no
  Windows e repetir a validação do pacote no Linux e dos drivers 17 e 18.
- [ ] Remover a [pendência](PENDING_IMPLEMENTATIONS.md) somente após o aceite.
