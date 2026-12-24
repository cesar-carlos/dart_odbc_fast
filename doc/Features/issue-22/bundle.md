# C · Carregamento da biblioteca no executável Dart

[Plano e critérios de aceite](../PLANO_ISSUE_22.md#comprovação-por-frente) · [Mapa de build](../maintenance.md)

**Objetivo** — executar o pacote completo gerado por `dart build cli` em
Linux e Windows sem exigir uma variável de ambiente nem conexão com banco.

Os itens marcados registram código e testes implementados. Consulte a
[evidência por ambiente](../PLANO_ISSUE_22.md#comprovação-por-frente)
antes de considerar o defeito resolvido.

## 1. Reproduzir a falha em um consumidor independente

- [x] Criar `test/integration/cli_bundle_test.dart`. Usar um projeto mínimo
  temporário que dependa da cópia em teste de `odbc_fast` e chame o
  carregador. Usar a biblioteca produzida para essa revisão durante o build.
- [x] No consumidor, executar `dart pub get` e
  `dart build cli --target=bin/demo.dart`. Verificar que o pacote inclui o
  executável e `libodbc_engine.so` ou `odbc_engine.dll`. Copiar **todo** o
  pacote para outra pasta, de preferência com espaços.
- [x] Executar em novo processo com diretório de trabalho fora do projeto.
  Isolar o cache do usuário e remover do processo filho os atalhos de
  descoberta, inclusive `ODBC_FAST_NATIVE_LIBRARY`, caminhos adicionais de
  `PATH` e `LD_LIBRARY_PATH` que poderiam fornecer outra cópia do motor.
  Não alterar as configurações globais da máquina.
- [x] Verificar saída zero e resolução do símbolo `odbc_init` sem inicializar
  banco. Se falhar, repetir com o caminho absoluto do arquivo empacotado.
  Se ambas as tentativas falharem, investigar arquitetura e dependências da
  biblioteca antes de atribuir a causa à busca de caminhos.

## 2. Corrigir a descoberta e preservar a precedência

- [x] Confrontar o [registro do asset](../../../hook/build.dart) com
  [loadOdbcLibrary](../../../lib/infrastructure/native/bindings/library_loader.dart)
  e a [configuração explícita](../../../lib/src/native_assets/native_library_override.dart).
  Verificar se a API de carregamento escolhida resolve o identificador
  registrado pelo hook.
- [x] Priorizar o mecanismo suportado de assets do SDK. Se necessário,
  resolver a biblioteca distribuída em relação ao executável real,
  antes da busca genérica pelo nome. Evitar depender do diretório atual
  ou adicionar caminhos de busca arbitrários. Preservar o caminho explícito,
  o modo de desenvolvimento e o diagnóstico para arquivo ausente.
- [x] Atualizar o [README](../../../README.md) e o [guia de build](../../BUILD.md)
  com `dart build cli`, distribuição do pacote inteiro e uso opcional de
  `ODBC_FAST_NATIVE_LIBRARY`. A restrição de `dart compile exe` com hooks é
  do SDK. Não remover o hook para contorná-la.

## Verificação adicional no Dart 3.11.5

Em 24/12/2026, dois consumidores independentes no Ubuntu 22.04.5 x64
resolveram a 5.0.7 local por `path`, sem usar o lockfile de desenvolvimento.
O hook recebeu a biblioteca Linux revisada via `native_library_directory`.
`dart compile exe` retornou 255 com e sem importação do pacote.
`dart build cli --target=bin/main.dart` gerou os dois bundles.

Após mover o bundle, o consumidor que carregava o motor encontrou
`odbc_init` a partir de outro diretório, sem cache nem variáveis de busca.
O SHA-256 da biblioteca empacotada coincidiu com o da biblioteca revisada.
Ao retirar a biblioteca, a execução falhou como esperado. Tanto o caminho
do arquivo em `ODBC_FAST_NATIVE_LIBRARY` quanto o diretório em
`LD_LIBRARY_PATH` funcionaram separadamente. Um caminho explícito inválido
falhou. A verificação cobriu implantação e carregamento, sem conectar ao banco.

## Regressão no Windows na 5.0.8

Na [CI da 5.0.7](https://github.com/cesar-carlos/dart_odbc_fast/actions/runs/51616212264/job/159540433511),
o executável movido retornou 255 ao procurar a DLL. O caminho explícito
funcionou. O log remoto não registrou a grafia dos caminhos. No Windows
com Dart 3.14.3 e 3.14.5, iniciar o programa por `MOVED BUNDLE/BIN/DEMO.EXE`
reproduziu o erro. A URI de `Platform.script` preservou a grafia usada no
lançamento e `Platform.resolvedExecutable` refletiu a grafia em disco.

Na 5.0.8, quando as URIs divergem no Windows, o carregador verifica a
identidade dos arquivos antes de procurar a DLL na pasta `lib` do bundle.
Outro executável com o mesmo nome continua excluído. O teste do bundle
também roda no [workflow de release](../../../.github/workflows/release.yml)
com a DLL compilada para distribuição, antes da publicação no GitHub.

## 3. Regressões permanentes

| Teste | Resultado exigido |
| --- | --- |
| `should_load_bundled_engine_when_working_directory_changes` | O pacote movido resolve `odbc_init` fora do projeto, sem configuração adicional. |
| `should_load_bundled_dll_when_launch_path_case_differs` | No Windows, o mesmo executável iniciado com outra capitalização encontra a DLL e retorna 0. |
| `should_honor_explicit_library_when_bundle_is_available` | Um caminho explícito válido funciona. Um caminho explícito inexistente falha sem fallback silencioso. |
| `should_report_missing_engine_when_bundle_is_incomplete` | Em ambiente isolado, retirar apenas a biblioteca da cópia de teste produz erro de carregamento identificável. |

Cobrir a decisão de caminho nos [testes do loader](../../../test/infrastructure/native/bindings/library_loader_test.dart)
e a inclusão no pacote pelo teste de integração. Após criá-lo, executar na raiz.

```sh
dart test test/hook test/infrastructure/native/bindings/library_loader_test.dart
ODBC_TEST_CLI_BUNDLE=1 dart test test/integration/cli_bundle_test.dart --reporter expanded
```

Executar os controles positivo e negativo em Linux e Windows na CI.
Registrar versões do SDK, sistema, artefato e código de saída antes e
depois. Remover apenas os arquivos temporários criados pelo teste.
