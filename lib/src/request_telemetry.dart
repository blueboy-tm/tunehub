import 'dart:async';

/// Scoped guard for adapter and SDK transport requests. Hosts can change
/// provider policy without mutating or replacing the library's adapters.
abstract final class ProviderRequestPolicy {
  static final _key = Object();
  static final _budget = Object();

  static Future<T> run<T>(
    bool Function() allowsRequest,
    Future<T> Function() action, {
    int? maxRequests,
  }) {
    var remaining = maxRequests;
    final parentBudget = Zone.current[_budget] as void Function()?;
    final parent = Zone.current[_key] as bool Function()?;
    return runZoned(
      () async {
        check();
        return action();
      },
      zoneValues: {
        _key: () => (parent?.call() ?? true) && allowsRequest(),
        _budget: () {
          if (remaining != null && remaining! <= 0)
            throw StateError('Request budget exhausted');
          parentBudget?.call();
          if (remaining != null) remaining = remaining! - 1;
        },
      },
    );
  }

  static void check() {
    final allowsRequest = Zone.current[_key] as bool Function()?;
    if (allowsRequest != null && !allowsRequest()) {
      throw StateError('Provider request disabled by host policy');
    }
  }
}

/// Counts requests at adapter-owned HTTP call sites. SDK-internal transport
/// activity is outside this counter.
class RequestTelemetry {
  static final _zoneKey = Object();
  int _requests = 0;
  int _retries = 0;
  int _sdkRequests = 0;

  Future<T> measure<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: {_zoneKey: this});

  static void request({bool retry = false}) {
    ProviderRequestPolicy.check();
    (Zone.current[ProviderRequestPolicy._budget] as void Function()?)?.call();
    final metrics = Zone.current[_zoneKey] as RequestTelemetry?;
    if (metrics == null) return;
    metrics._requests++;
    if (retry) metrics._retries++;
  }

  static void sdkRequest() {
    ProviderRequestPolicy.check();
    (Zone.current[ProviderRequestPolicy._budget] as void Function()?)?.call();
    final metrics = Zone.current[_zoneKey] as RequestTelemetry?;
    if (metrics != null) metrics._sdkRequests++;
  }

  Map<String, int> toJson() => {
    'adapter_http_requests': _requests,
    'adapter_http_retries': _retries,
    'sdk_http_requests': _sdkRequests,
  };
}
