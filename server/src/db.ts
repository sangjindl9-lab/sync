import pg, {type PoolClient} from 'pg';
export const poolFor=(connectionString:string)=>new pg.Pool({connectionString,max:12});
export type Pool=ReturnType<typeof poolFor>;
export async function tx<T>(pool:Pool, f:(c:PoolClient)=>Promise<T>){
 const c=await pool.connect();
 try{await c.query('BEGIN');const v=await f(c);await c.query('COMMIT');return v}
 catch(e){await c.query('ROLLBACK');throw e} finally {c.release()}
}
