import pg from 'pg';

// bigint(int8)는 크기 값(최대 수 GiB)이라 number로 안전하게 읽는다.
pg.types.setTypeParser(20, (v) => Number(v));

export type Db = pg.Pool;
export type Tx = pg.PoolClient;

export function createPool(databaseUrl: string): Db {
  const pool = new pg.Pool({ connectionString: databaseUrl, max: 10 });
  // 유휴 연결이 끊겨도(DB 재시작·관리자 종료) 프로세스가 죽지 않게 한다. 다음 요청 때 새 연결을 연다.
  pool.on('error', (err) => {
    console.error(JSON.stringify({ level: 'warn', msg: 'db idle connection error', code: (err as { code?: string }).code ?? null }));
  });
  return pool;
}

export async function withTx<T>(db: Db, fn: (tx: Tx) => Promise<T>): Promise<T> {
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (err) {
    await client.query('ROLLBACK').catch(() => undefined);
    throw err;
  } finally {
    client.release();
  }
}

export const iso = (d: Date | null | undefined): string | null => (d ? d.toISOString() : null);
