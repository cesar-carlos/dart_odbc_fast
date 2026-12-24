# Implementações pendentes

Use o [índice de implementação](README.md) para localizar código e testes.
Este arquivo registra o que depende de uma decisão ou de validação externa.
A [matriz de capacidades](../CAPABILITIES_v3.md) descreve o suporte por driver.

| Assunto | Estado | Próximo passo |
| --- | --- | --- |
| [Issue #22](PLANO_ISSUE_22.md) | Drivers 17 e 18 aprovados na CI da 5.0.7. Correção da DLL validada localmente na 5.0.8 | Confirmar o CLI no Windows no GitHub Actions |
| [SQL Server e MSDTC](#21-recuperação-de-transações-com-msdtc) | Ciclo básico implementado | Definir se o processo deve recuperar transações em dúvida |
| [Oracle REF CURSOR](#22-certificação-de-ref-cursor-no-oracle) | Protocolo implementado | Certificar versões do driver e casos PL/SQL |
| [Columnar v2](#23-desempenho-e-padrões-de-uso-do-formato-colunar) | Padrão depende do perfil | Medir antes de mudar outros perfis |
| [OUT e MULT](#24-testes-com-drivers-locais) | Testes disponíveis | Validar no driver alvo com adesão explícita |
| [Oracle OCI XA](#31-oci-xa-integrado-ao-fluxo-principal) | Adiado | Resolver o compartilhamento da sessão física |
| [TVP e direções](#32-tvp-e-direções-de-parâmetros) | Decisão de produto | Definir contrato e critérios de aceitação |

## 1. Recursos implementados

### 1.1 Certificação com drivers reais

Os [testes de transações](transactions.md), de [parâmetros](queries.md) e de
[resultados](results.md) cobrem contratos locais. Para certificar um driver,
registre a versão, o ambiente, o cenário e o resultado da execução real.
Consulte a [matriz por direção](../notes/TYPE_MAPPING.md#312-directional-capability-matrix-canonical)
e as variáveis de ambiente em [doc/TESTING.md](../TESTING.md#canonical-opt-in-environment-variables).

## 2. Validação operacional e testes opcionais

### 2.1 Recuperação de transações com MSDTC

O adaptador Windows `xa-dtc` permite enlistment, encerramento, prepare
coordenado pelo DTC, commit e rollback. A [CI do Windows](../../.github/workflows/windows_xa_dtc_build.yml)
executa Clippy e testes de biblioteca e compila os testes de integração.
A comunicação com SQL Server e MSDTC exige um ambiente configurado.

Para transações em dúvida, siga o [procedimento operacional](../development/msdtc-recovery.md).
Antes de implementar `Reenlist`, defina a relação entre a UoW do DTC e o
`Xid`, o contrato de `xa_recover` e os testes de reinício entre prepare e commit.

### 2.2 Certificação de REF CURSOR no Oracle

O caminho Oracle usa `ParamValueRefCursorOut`, tag 6 e trailer `RC1\0`.
Registre os resultados por versão do driver na [tabela de certificação](../notes/TYPE_MAPPING.md).
Amplie o [teste Oracle](../../native/odbc_engine/tests/e2e_oracle_ref_cursor_test.rs)
para contagens intermediárias, cursores vazios e múltiplos cursores fora da ordem usual.

### 2.3 Desempenho e padrões de uso do formato colunar

Os [perfis](../../lib/domain/entities/odbc_usage_profile_preset.dart)
`balancedServer` e `highThroughput` recomendam `ResultEncoding.columnar`.
`legacy`, `balanced` e `balancedFlutter` mantêm `rowMajor`. As consultas que retornam
`QueryResult` [usam row-major](../../lib/domain/entities/result_encoding.dart) em todos os perfis. Para alterar
outro perfil, compare o [benchmark v1/v2](../../native/odbc_engine/benches/columnar_v1_v2_encode.rs)
e consultas largas no driver alvo com e sem compressão. Preserve o
[golden de referência](../../test/fixtures/columnar_v2_int32_zstd.golden)
e os diagnósticos de descompressão.

### 2.4 Testes com drivers locais

Use os [pré-requisitos por ambiente](../TESTING.md#canonical-opt-in-environment-variables)
para selecionar apenas o cenário necessário em uma base de teste autorizada.

- [PostgreSQL OUT](../../test/e2e/postgres_directed_out_test.dart)
- [SQL Server OUT](../../test/e2e/mssql_directed_out_test.dart)
- [SQL Server MULT com OUT](../../test/e2e/mssql_directed_out_multi_rset_test.dart)
- [Oracle REF CURSOR](../../native/odbc_engine/tests/e2e_oracle_ref_cursor_test.rs)

## 3. Itens adiados por decisão de produto

### 3.1 OCI XA integrado ao fluxo principal

O fluxo suportado usa [SYS.DBMS_XA](../../native/odbc_engine/src/engine/xa/oracle.rs).
O [adaptador OCI](../../native/odbc_engine/src/engine/xa_oci.rs) é experimental.
Para integrá-lo, primeiro demonstre como compartilhar com segurança a sessão
física usada pelo driver ODBC.

### 3.2 TVP e direções de parâmetros

O [documento de decisão de TVP](../notes/TVP_DESIGN_GATE.md) lista as escolhas
pendentes. DRT1 suporta escalares e texto. Binários em `OUT` ou `INOUT`
retornam `DIRECTED_PARAM|binary_out_inout_not_implemented`. O marcador de
cursor depende de Oracle. A API pública ainda não inclui TVP nem `request.output`.

## 4. Critérios de encerramento

Quando a dependência externa for resolvida, atualize o contrato afetado,
os exemplos, os testes e os comandos de validação. Registre a entrega no
[changelog](../../CHANGELOG.md) e remova ou encurte a pendência.
