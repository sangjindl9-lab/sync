// 메모리 기반 요청 제한(단일 서버 프로세스 기준). 여러 대로 늘리면 공유 저장소로 바꿔야 한다.
export class RateLimiter {
  private hits = new Map<string, number[]>();
  private failures = new Map<string, { count: number; lockedUntil: number }>();

  constructor(private now: () => number = Date.now) {}

  /** 허용되면 0, 아니면 다시 시도할 수 있을 때까지의 초 */
  take(key: string, limit: number, windowMs: number): number {
    const t = this.now();
    const list = (this.hits.get(key) ?? []).filter((x) => x > t - windowMs);
    if (list.length >= limit) {
      this.hits.set(key, list);
      return Math.max(1, Math.ceil((list[0]! + windowMs - t) / 1000));
    }
    list.push(t);
    this.hits.set(key, list);
    return 0;
  }

  lockedFor(key: string): number {
    const f = this.failures.get(key);
    if (!f || f.lockedUntil <= this.now()) return 0;
    return Math.max(1, Math.ceil((f.lockedUntil - this.now()) / 1000));
  }

  recordFailure(key: string, lockAfter: number, lockMs: number): void {
    const f = this.failures.get(key) ?? { count: 0, lockedUntil: 0 };
    f.count += 1;
    if (f.count >= lockAfter) {
      f.lockedUntil = this.now() + lockMs;
      f.count = 0;
    }
    this.failures.set(key, f);
  }

  recordSuccess(key: string): void {
    this.failures.delete(key);
  }

  /** 오래된 기록을 버린다(주기적으로 호출). */
  prune(maxAgeMs = 3600_000): void {
    const t = this.now();
    for (const [k, v] of this.hits) {
      const kept = v.filter((x) => x > t - maxAgeMs);
      if (kept.length) this.hits.set(k, kept);
      else this.hits.delete(k);
    }
    for (const [k, f] of this.failures) if (f.lockedUntil < t - maxAgeMs && f.count === 0) this.failures.delete(k);
  }
}
