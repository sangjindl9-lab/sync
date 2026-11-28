import {readdir,readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {poolFor,tx,type Pool} from './db.js';
import {pathToFileURL} from 'node:url';
export async function migrate(pool:Pool){
 const dir=resolve(import.meta.dirname,'../migrations');
 for(const file of (await readdir(dir)).filter(f=>/^\d+_.*\.sql$/.test(f)).sort()){
  const sql=await readFile(resolve(dir,file),'utf8');
  await tx(pool,async c=>{
   await c.query('SELECT pg_advisory_xact_lock(37221001)');
   await c.query('CREATE TABLE IF NOT EXISTS schema_migrations (name text PRIMARY KEY, applied_at timestamptz DEFAULT now())');
   if((await c.query('SELECT 1 FROM schema_migrations WHERE name=$1',[file])).rowCount)return;
   await c.query(sql);await c.query('INSERT INTO schema_migrations(name) VALUES($1)',[file]);
  });
 }
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 const url=process.env.DATABASE_URL;if(!url)throw new Error('DATABASE_URL required');
 const pool=poolFor(url);try{await migrate(pool)}finally{await pool.end()}
}
