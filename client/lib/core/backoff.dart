import 'dart:math';

/// 지수 백오프 + 지터. 연결 끊김과 5xx 재시도 간격을 정한다.
class Backoff {
  Backoff({this.base = const Duration(seconds: 2), this.max = const Duration(minutes: 5), Random? random})
      : _random = random ?? Random();

  final Duration base;
  final Duration max;
  final Random _random;

  /// [attempt] 는 1부터. 2s, 4s, 8s … 최대 [max], 여기에 0~50% 지터를 더한다.
  Duration delayFor(int attempt) {
    final exp = attempt <= 1 ? 0 : (attempt - 1).clamp(0, 20);
    final raw = base.inMilliseconds * pow(2, exp);
    final capped = min(raw.toDouble(), max.inMilliseconds.toDouble());
    final jitter = capped * 0.5 * _random.nextDouble();
    return Duration(milliseconds: (capped + jitter).round());
  }
}
