import { buildApp } from './app.js';
import { loadConfig } from './config.js';
import { migrate } from './migrate.js';
import { startSweeper } from './sweeper.js';

const cfg = loadConfig();
const { app, ctx, close } = await buildApp(cfg);

if (process.env.AUTO_MIGRATE !== 'false') {
  const applied = await migrate(ctx.db);
  if (applied.length) app.log.info({ applied }, '마이그레이션 적용');
}
if (process.env.S3_AUTO_CREATE_BUCKET === 'true') await ctx.store.ensureBucket();

const stopSweeper = startSweeper(ctx, app.log);
await app.listen({ port: cfg.port, host: cfg.host });
app.log.info({ push: cfg.fcm ? 'fcm' : 'off' }, '바로이음 서버 시작');

for (const signal of ['SIGINT', 'SIGTERM'] as const) {
  process.once(signal, () => {
    stopSweeper();
    void close().then(() => process.exit(0));
  });
}
