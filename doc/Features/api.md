# API and services

Start at the public contract for a signature change. For behavior inside an existing method, start at its service or runner.

| Change | Start here | Focused checks |
| --- | --- | --- |
| Consumer import or native export | [public barrel](../../lib/odbc_fast.dart), [native barrel](../../lib/odbc_fast_native.dart) | [public exports](../../test/public_api_exports_test.dart) |
| IOdbcService delegation and narrow interfaces | [aggregate](../../lib/application/services/i_odbc_service.dart), [implementation](../../lib/application/services/odbc_service.dart) | [orchestration](../../test/application/services/odbc_service_orchestration_test.dart), [forwarding](../../test/application/services/odbc_service_passthrough_test.dart) |
| ServiceLocator, sync or async selection | [wiring](../../lib/core/di/service_locator.dart), [backend](../../lib/infrastructure/native/odbc_backend.dart) | [DI](../../test/core/di/service_locator_test.dart), [dispatch](../../test/infrastructure/native/odbc_backend_test.dart) |
| OdbcUsageProfile defaults | [presets](../../lib/domain/entities/odbc_usage_profile_preset.dart), [resolution](../../lib/core/di/resolved_odbc_usage_profile.dart) | [profile](../../test/core/di/resolved_odbc_usage_profile_test.dart), [encoding](../../test/core/di/repository_profile_encoding_test.dart) |
| Result, OdbcError or userMessage | [error boundary](../../lib/domain/errors/odbc_error_boundary.dart), [errors](../../lib/domain/errors/odbc_error.dart) | [boundary failures](../../test/domain/errors/odbc_error_boundary_test.dart), [messages](../../test/domain/errors/odbc_error_test.dart) |
| OdbcEvent subscription and shutdown | [event types](../../lib/domain/entities/odbc_event.dart), [admin service](../../lib/application/services/odbc_admin_service.dart) | [event bus](../../test/application/services/odbc_service_event_bus_test.dart) |
| Telemetry decorators and exporter failures | [decorators](../../lib/application/telemetry/telemetry_odbc_service_decorator.dart), [telemetry](../../lib/domain/services/simple_telemetry_service.dart) | [decorators](../../test/application/telemetry/telemetry_odbc_decorators_test.dart), [isolation](../../test/domain/services/telemetry_failure_isolation_test.dart) |

For layer boundaries see [Dart architecture](../ARCHITECTURE.md#high-level-layering). For a failed worker request, trace [diagnostics](runtime.md) before changing error presentation.
