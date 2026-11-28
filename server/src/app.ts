import Fastify,{type FastifyRequest} from 'fastify';
import {z} from 'zod';
import {createHash,createHmac,createPublicKey,randomBytes,randomInt,randomUUID,timingSafeEqual,verify} from 'node:crypto';
import type {PoolClient,QueryResultRow} from 'pg';
import {PART_SIZE,type Config} from './config.js';
import {tx,type Pool} from './db.js';
import type {Storage} from './storage.js';

class Fail extends Error{
 constructor(readonly status:number,readonly code:string,message:string,readonly retryable=false){super(message)}
}
const fail=(status:number,code:string,message:string,retryable=false):never=>{throw new Fail(status,code,message,retryable)};
const missing=()=>fail(404,'NOT_FOUND','항목을 찾을 수 없습니다.');
const UUID=z.uuid(), key32=z.string().regex(/^[\w-]{43}$/).refine(v=>Buffer.from(v,'base64url').toString('base64url')===v);
const index=z.number().int().positive().max(10000);
const identity=z.object({publicKey:key32,platform:z.enum(['android','ios','windows']),label:z.string().trim().min(1).max(100),formFactor:z.enum(['phone','tablet','desktop']).optional()});
const item=z.object({
 clientItemId:z.string().min(1).max(128),kind:z.enum(['FILE','URL','TEXT']),
 name:z.string().max(255).optional(),mediaType:z.string().max(120).optional(),sizeBytes:z.number().int().positive().optional(),
 sha256:z.string().regex(/^[0-9a-f]{64}$/i).optional(),text:z.string().max(65536).optional(),url:z.string().max(4096).optional(),
});
const transfer=z.object({recipientDeviceId:UUID,clientRequestId:z.string().min(1).max(128),replyToTransferId:UUID.optional(),shortcutId:z.string().min(1).max(120).optional(),items:z.array(item).min(1).max(100)});
const cutoff=(seconds:number)=>new Date(Date.now()+seconds*1000);
const expired=(x:Date)=>x.getTime()<=Date.now();
const b64=(n:number)=>randomBytes(n).toString('base64url');
const hash=(s:string)=>createHash('sha256').update(s).digest('hex');
const safeEqual=(a:string,b:string)=>a.length===b.length&&timingSafeEqual(Buffer.from(a),Buffer.from(b));
const bearer=(r:FastifyRequest)=>r.headers.authorization?.match(/^Bearer ([A-Za-z0-9_.-]+)$/)?.[1]??'';
const id=(r:FastifyRequest)=>UUID.parse((r.params as {id?:unknown}).id);
const partWire=(r:{number:number;etag:string;size:number})=>({number:r.number,etag:r.etag,size:r.size});
type Actor={id:string;group_id:string;session_id:string;revoked_at:Date|null};
type ItemRow={id:string;transfer_id:string;client_item_id:string;kind:string;name:string|null;media_type:string|null;size_bytes:string;sha256:string|null;object_key:string|null;upload_id:string|null;link_url:string|null;text_content:string|null;state:string;expires_at:Date;created_at:Date;sender_id:string;recipient_id:string;group_id:string;shortcut_id:string|null;reply_to_transfer_id:string|null;receipt_status?:string|null;receipt_saved_at?:Date|null};
const wire=(row:ItemRow)=>({id:row.id,transferId:row.transfer_id,clientItemId:row.client_item_id,kind:row.kind,name:row.name,mediaType:row.media_type,sizeBytes:Number(row.size_bytes),sha256:row.sha256,url:row.link_url,text:row.text_content,state:row.state,expiresAt:row.expires_at,createdAt:row.created_at,senderId:row.sender_id,recipientDeviceId:row.recipient_id,shortcutId:row.shortcut_id,replyToTransferId:row.reply_to_transfer_id,receiptStatus:row.receipt_status??null,savedAt:row.receipt_saved_at??null});
const selectItem=`SELECT i.*,t.sender_id,t.recipient_id,t.group_id,t.shortcut_id,t.reply_to_transfer_id,r.status AS receipt_status,r.saved_at AS receipt_saved_at FROM items i JOIN transfers t ON t.id=i.transfer_id LEFT JOIN receipts r ON r.item_id=i.id AND r.recipient_id=t.recipient_id`;

// Serialize event insertion per recipient until commit, so a cursor never skips
// an uncommitted lower event ID from another sender.
async function emit(q:PoolClient,recipientId:string,transferId:string){
 await q.query('SELECT pg_advisory_xact_lock(37221003,hashtext($1))',[recipientId]);
 await q.query('INSERT INTO outbox_events(recipient_id,transfer_id) VALUES($1,$2)',[recipientId,transferId]);
}
export function app(cfg:Config,pool:Pool,storage:Storage){
 const api=Fastify({logger:false,bodyLimit:8*1024*1024,requestTimeout:120000});
 const hmac=(purpose:string,value:string)=>createHmac('sha256',cfg.APP_SECRET).update(purpose+':'+value).digest('base64url');
 const one=async<T extends QueryResultRow=QueryResultRow>(db:Pool|PoolClient,sql:string,p:unknown[]=[]) => (await db.query<T>(sql,p)).rows[0];
 const caps=(n:number,cap:number)=>n<=cap;
 const event=(q:PoolClient,f:{recipient_id:string;transfer_id:string})=>emit(q,f.recipient_id,f.transfer_id);
 const jwt=(a:{deviceId:string;sessionId:string})=>{
  const body=Buffer.from(JSON.stringify({...a,aud:'baroieum',exp:Math.floor(Date.now()/1000)+900})).toString('base64url');
  return body+'.'+hmac('access',body);
 };
 async function gate(req:FastifyRequest,scope:string,limit:number,installation=''){
  const minute=Math.floor(Date.now()/60000);
  for(const who of [req.ip,...(installation?[installation]:[])]){
   const n=await one(pool,`INSERT INTO rate_limits(key,minute,hits) VALUES($1,$2,1) ON CONFLICT(key,minute) DO UPDATE SET hits=rate_limits.hits+1 RETURNING hits`,[hmac('rate',scope+':'+who),minute]);
   if(n.hits>limit) fail(429,'RATE_LIMIT','요청이 너무 많습니다. 잠시 후 다시 시도하세요.',true);
  }
 }
 async function auth(req:FastifyRequest,db:Pool|PoolClient=pool,lock=false):Promise<Actor>{
  const [part,sig,extra]=bearer(req).split('.');
  if(!part||!sig||extra||!safeEqual(hmac('access',part),sig))return fail(401,'UNAUTHENTICATED','기기 인증이 필요합니다.');
  let claim:{deviceId:string;sessionId:string;aud:string;exp:number};
  try{claim=z.object({deviceId:UUID,sessionId:UUID,aud:z.literal('baroieum'),exp:z.number()}).parse(JSON.parse(Buffer.from(part,'base64url').toString('utf8')))}
  catch{return fail(401,'UNAUTHENTICATED','기기 인증이 필요합니다.')}
  if(claim.exp<=Date.now()/1000)return fail(401,'TOKEN_EXPIRED','기기 인증이 만료되었습니다.');
  const a=await one<Actor&{session_revoked:Date|null;session_expires:Date}>(db,`SELECT d.id,d.group_id,d.revoked_at,s.id AS session_id,s.revoked_at AS session_revoked,s.expires_at AS session_expires FROM devices d JOIN sessions s ON s.device_id=d.id WHERE d.id=$1 AND s.id=$2 ${lock?'FOR UPDATE OF d,s':''}`,[claim.deviceId,claim.sessionId]);
  if(!a)return fail(401,'UNAUTHENTICATED','기기 인증이 필요합니다.');
  if(a.revoked_at)return fail(401,'DEVICE_REVOKED','연결이 해제된 기기입니다.');
  if(a.session_revoked||expired(a.session_expires))return fail(401,'UNAUTHENTICATED','기기 인증이 필요합니다.');
  return a;
 }
 async function createSession(q:PoolClient,deviceId:string){
  const refreshToken=b64(32),sessionId=randomUUID();
  await q.query('INSERT INTO sessions(id,device_id,refresh_digest,expires_at) VALUES($1,$2,$3,$4)',[sessionId,deviceId,hmac('refresh',refreshToken),cutoff(30*86400)]);
  await q.query('UPDATE devices SET last_seen_at=now() WHERE id=$1',[deviceId]);
  return {accessToken:jwt({deviceId,sessionId}),refreshToken};
 }
 async function lookup(q:Pool|PoolClient,itemId:string,a:Actor,role:'sender'|'recipient',lock=false){
  const col=role==='sender'?'sender_id':'recipient_id';
  const r=await one<ItemRow>(q,selectItem+` WHERE i.id=$1 AND t.${col}=$2 AND t.group_id=$3 ${lock?'FOR UPDATE OF i':''}`,[itemId,a.id,a.group_id]);
  if(!r)return missing();return r;
 }
 function checkAlive(i:ItemRow){
  if(expired(i.expires_at)||i.state==='EXPIRED')fail(410,'ITEM_EXPIRED','중계 보관 기간이 지났습니다.');
 }
 function makeUpload(i:ItemRow){return{state:i.state,partSize:PART_SIZE,parts:[] as {number:number;etag:string;size:number}[]}}
 api.setErrorHandler((e,req,reply)=>{
  if(e instanceof Fail){if(e.status===429)reply.header('Retry-After',String(60-Math.floor(Date.now()/1000)%60));return reply.code(e.status).send({code:e.code,message:e.message,requestId:req.id,retryable:e.retryable})}
  if(e instanceof z.ZodError)return reply.code(400).send({code:'INVALID_INPUT',message:'입력값을 확인하세요.',requestId:req.id,retryable:false,fields:e.issues.map(i=>({path:i.path,code:i.code}))});
  if((e as {code?:string}).code==='23505')return reply.code(409).send({code:'CONFLICT',message:'이미 사용된 요청입니다.',requestId:req.id,retryable:false});
  const httpStatus=(e as {statusCode?:number})?.statusCode;
  if(httpStatus&&httpStatus>=400&&httpStatus<500)return reply.code(httpStatus).send({code:'INVALID_REQUEST',message:'요청 형식이 올바르지 않습니다.',requestId:req.id,retryable:false});
  console.error(JSON.stringify({event:'request_failed',requestId:req.id,errorClass:e instanceof Error?e.constructor.name:'Unknown'}));
  return reply.code(503).send({code:'TEMPORARY_ERROR',message:'잠시 후 다시 시도하세요.',requestId:req.id,retryable:true});
 });
 api.setNotFoundHandler((r,p)=>p.status(404).send({code:'NOT_FOUND',message:'항목을 찾을 수 없습니다.',requestId:r.id,retryable:false}));
 api.get('/health',async()=>{await pool.query('SELECT 1');return{ok:true}});
 api.get('/',async (_req,reply)=>reply.type('text/html; charset=utf-8')
  .header('Content-Security-Policy',"default-src 'none'; frame-ancestors 'none'; base-uri 'none'")
  .header('X-Content-Type-Options','nosniff')
  .send('<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>바로동기화 중계 서버</title><main><h1>바로동기화</h1><p>사진, 파일, 링크를 내 다른 기기로 바로.</p><p>이 주소는 앱의 중계 서버입니다. 파일 전송은 바로동기화 앱에서 이루어집니다.</p><p><a href="/health">중계 서버 상태</a></p></main></html>'));


 api.post('/v1/groups',async r=>{
  await gate(r,'groups',8);
  const b=identity.extend({enrollmentCode:z.string().max(128).optional()}).parse(r.body);
  if(cfg.PILOT_ENROLLMENT_CODE&&!safeEqual(hmac('enroll',cfg.PILOT_ENROLLMENT_CODE),hmac('enroll',b.enrollmentCode??'')))return fail(403,'PILOT_ENROLLMENT_REQUIRED','테스트 참가 코드가 필요한 서버입니다.');

  return tx(pool,async q=>{
   if(await one(q,'SELECT 1 FROM devices WHERE public_key=$1',[b.publicKey])) return fail(409,'DEVICE_ALREADY_EXISTS','이미 등록된 기기 키입니다.');
   const groupId=randomUUID(),deviceId=randomUUID();
   await q.query('INSERT INTO groups(id) VALUES($1)',[groupId]);
   await q.query('INSERT INTO devices(id,group_id,public_key,platform,form_factor,label) VALUES($1,$2,$3,$4,$5,$6)',[deviceId,groupId,b.publicKey,b.platform,b.formFactor??null,b.label]);
   return{groupId,deviceId};
  });
 });
 api.post('/v1/auth/challenge',async r=>{
  await gate(r,'challenge',24);const {deviceId}=z.object({deviceId:UUID}).parse(r.body);
  const d=await one(pool,'SELECT revoked_at FROM devices WHERE id=$1',[deviceId]);if(!d)return missing();
  if(d.revoked_at)return fail(401,'DEVICE_REVOKED','연결이 해제된 기기입니다.');
  const challengeId=randomUUID(),nonce=b64(32);
  await pool.query('INSERT INTO auth_challenges(id,device_id,nonce,expires_at) VALUES($1,$2,$3,$4)',[challengeId,deviceId,nonce,cutoff(60)]);
  return{challengeId,nonce};
 });
 api.post('/v1/auth/token',async r=>{
  await gate(r,'token',24);
  const b=z.object({deviceId:UUID,challengeId:UUID,signature:z.string().regex(/^[\w-]{86}$/)}).parse(r.body);
  return tx(pool,async q=>{
   const d=await one(q,'SELECT public_key,revoked_at FROM devices WHERE id=$1 FOR UPDATE',[b.deviceId]);
   if(d?.revoked_at)return fail(401,'DEVICE_REVOKED','연결이 해제된 기기입니다.');
   const c=await one(q,'SELECT nonce,used_at,expires_at FROM auth_challenges WHERE id=$1 AND device_id=$2 FOR UPDATE',[b.challengeId,b.deviceId]);
   if(!d||!c||c.used_at||expired(c.expires_at))return fail(401,'INVALID_CHALLENGE','인증 요청이 유효하지 않습니다.');
   const key=createPublicKey({key:Buffer.concat([Buffer.from('302a300506032b6570032100','hex'),Buffer.from(d.public_key,'base64url')]),format:'der',type:'spki'});
   if(!verify(null,Buffer.from(c.nonce,'base64url'),key,Buffer.from(b.signature,'base64url')))return fail(401,'INVALID_SIGNATURE','기기 서명이 일치하지 않습니다.');
   await q.query('UPDATE auth_challenges SET used_at=now() WHERE id=$1',[b.challengeId]);return createSession(q,b.deviceId);
  });
 });
 api.post('/v1/auth/refresh',async r=>{
  await gate(r,'refresh',30);const {refreshToken}=z.object({refreshToken:key32}).parse(r.body);
  return tx(pool,async q=>{
   const s=await one(q,`SELECT s.id,s.device_id,s.expires_at,s.revoked_at,d.revoked_at AS device_revoked FROM sessions s JOIN devices d ON d.id=s.device_id WHERE s.refresh_digest=$1 FOR UPDATE OF d,s`,[hmac('refresh',refreshToken)]);
   if(s?.device_revoked)return fail(401,'DEVICE_REVOKED','연결이 해제된 기기입니다.');
   if(!s||s.revoked_at||expired(s.expires_at))return fail(401,'INVALID_REFRESH','기기 인증을 다시 시작하세요.');
   const token=b64(32);
   await q.query('UPDATE sessions SET refresh_digest=$2,expires_at=$3 WHERE id=$1',[s.id,hmac('refresh',token),cutoff(30*86400)]);
   await q.query('UPDATE devices SET last_seen_at=now() WHERE id=$1',[s.device_id]);
   return{accessToken:jwt({deviceId:s.device_id,sessionId:s.id}),refreshToken:token};
  });
 });
 api.post('/v1/pairing/invites',async r=>{
  const a=await auth(r);await gate(r,'invite',12,a.id);
  const alphabet='23456789ABCDEFGHJKLMNPQRSTUVWXYZ',code=Array.from({length:8},()=>alphabet[randomInt(alphabet.length)]).join('');
  const inviteId=randomUUID(),secret=b64(24),expiresAt=cutoff(300);
  await tx(pool,async q=>{
   const actor=await auth(r,q,true);
   await q.query('INSERT INTO pairing_invites(id,group_id,issuer_id,secret_digest,code_digest,expires_at) VALUES($1,$2,$3,$4,$5,$6)',[inviteId,actor.group_id,actor.id,hmac('invite',secret),hmac('code',code),expiresAt]);
  });
  return{id:inviteId,code,secret,expiresAt};
 });
 api.post('/v1/pairing/requests',async r=>{
  const b=identity.extend({code:z.string().trim().toUpperCase().regex(/^[2-9A-HJ-NP-Z]{8}$/).optional(),secret:z.string().regex(/^[\w-]{32}$/).optional(),installationId:z.string().max(128).optional()}).refine(x=>Boolean(x.code)!==Boolean(x.secret)).parse(r.body);
  await gate(r,b.code?'manual':'qr',b.code?5:12,b.installationId??b.publicKey);
  return tx(pool,async q=>{
   const inv=await one(q,`SELECT * FROM pairing_invites WHERE ${b.code?'code_digest':'secret_digest'}=$1 FOR UPDATE`,[b.code?hmac('code',b.code):hmac('invite',b.secret!)]);
   if(!inv||expired(inv.expires_at))return fail(410,'PAIRING_EXPIRED','연결 코드가 유효하지 않거나 만료되었습니다.');
   if(inv.consumed_at)return fail(409,'PAIRING_ALREADY_USED','이미 사용된 연결 코드입니다.');
   if(await one(q,'SELECT 1 FROM devices WHERE public_key=$1',[b.publicKey]))return fail(409,'DEVICE_ALREADY_EXISTS','이미 등록된 기기 키입니다.');
   const id=randomUUID(),pollSecret=b64(32),verificationCode=String(randomInt(1000000)).padStart(6,'0');
   if(await one(q,'SELECT 1 FROM pairing_requests WHERE invite_id=$1 AND public_key=$2',[inv.id,b.publicKey]))return fail(409,'PAIRING_ALREADY_PENDING','같은 기기의 요청이 이미 있습니다. 새 초대로 다시 연결하세요.');
   await q.query('INSERT INTO pairing_requests(id,invite_id,public_key,platform,form_factor,label,poll_digest,verification_code) VALUES($1,$2,$3,$4,$5,$6,$7,$8)',[id,inv.id,b.publicKey,b.platform,b.formFactor??null,b.label,hmac('poll',pollSecret),verificationCode]);
   return{id,pollSecret,verificationCode,expiresAt:inv.expires_at};
  });
 });
 api.get('/v1/pairing/requests',async r=>{
  const a=await auth(r);
  const p=await pool.query(`SELECT p.id,p.label,p.platform,p.form_factor,p.verification_code,i.expires_at FROM pairing_requests p JOIN pairing_invites i ON i.id=p.invite_id WHERE i.group_id=$1 AND i.issuer_id=$2 AND p.status='PENDING' AND i.expires_at>now() AND i.consumed_at IS NULL ORDER BY i.expires_at DESC LIMIT 100`,[a.group_id,a.id]);
  return{requests:p.rows.map(x=>({id:x.id,label:x.label,platform:x.platform,formFactor:x.form_factor,verificationCode:x.verification_code,expiresAt:x.expires_at}))};
 });
 api.get('/v1/pairing/requests/:id',async r=>{
  await gate(r,'poll-pair',90);const p=await one(pool,`SELECT p.*,i.expires_at,i.group_id,i.consumed_at FROM pairing_requests p JOIN pairing_invites i ON i.id=p.invite_id WHERE p.id=$1`,[id(r)]);
  if(!p||!safeEqual(p.poll_digest,hmac('poll',bearer(r))))return missing();
  if(p.status==='APPROVED'&&expired(new Date(p.expires_at.getTime()+86400000)))return missing();
  if(p.status!=='APPROVED'&&expired(p.expires_at))return fail(410,'PAIRING_EXPIRED','연결 요청이 만료되었습니다.');
  if(p.status!=='APPROVED'&&p.consumed_at)return fail(409,'PAIRING_ALREADY_USED','이미 사용된 연결 코드입니다.');
  return{status:p.status,deviceId:p.device_id,groupId:p.status==='APPROVED'?p.group_id:null,expiresAt:p.expires_at};
 });
 api.post('/v1/pairing/requests/:id/approve',async r=>{
  const {verificationCode}=z.object({verificationCode:z.string().regex(/^\d{6}$/)}).parse(r.body);
  return tx(pool,async q=>{
   const a=await auth(r,q,true);const p=await one(q,`SELECT p.*,i.expires_at,i.group_id,i.consumed_at FROM pairing_requests p JOIN pairing_invites i ON i.id=p.invite_id WHERE p.id=$1 AND i.group_id=$2 AND i.issuer_id=$3 FOR UPDATE OF p,i`,[id(r),a.group_id,a.id]);
   if(!p)return missing();if(!safeEqual(p.verification_code,verificationCode))return fail(400,'PAIRING_MISMATCH','확인 숫자가 일치하지 않습니다.');
   if(p.status==='APPROVED')return{status:p.status,deviceId:p.device_id,groupId:a.group_id};
   if(expired(p.expires_at))return fail(410,'PAIRING_EXPIRED','연결 요청이 만료되었습니다.');
   if(p.consumed_at)return fail(409,'PAIRING_ALREADY_USED','이미 사용된 연결 코드입니다.');
   const deviceId=randomUUID();
   await q.query('INSERT INTO devices(id,group_id,public_key,platform,form_factor,label) VALUES($1,$2,$3,$4,$5,$6)',[deviceId,a.group_id,p.public_key,p.platform,p.form_factor,p.label]);
   await q.query(`UPDATE pairing_requests SET status='APPROVED',device_id=$2 WHERE id=$1`,[p.id,deviceId]);
   await q.query('UPDATE pairing_invites SET consumed_at=now() WHERE id=$1',[p.invite_id]);
   return{status:'APPROVED',deviceId,groupId:a.group_id};
  });
 });
 api.get('/v1/devices',async r=>{
  const a=await auth(r);await pool.query('UPDATE devices SET last_seen_at=now() WHERE id=$1',[a.id]);
  const rows=await pool.query('SELECT id,label,platform,form_factor,last_seen_at,revoked_at FROM devices WHERE group_id=$1 ORDER BY last_seen_at DESC',[a.group_id]);
  return{devices:rows.rows.map(x=>({id:x.id,label:x.label,platform:x.platform,formFactor:x.form_factor,lastSeenAt:x.last_seen_at,revokedAt:x.revoked_at}))};
 });
 api.patch('/v1/devices/:id',async r=>{
  const {label}=z.object({label:identity.shape.label}).parse(r.body);
  return tx(pool,async q=>{const a=await auth(r,q,true);
   const x=await one(q,'UPDATE devices SET label=$3 WHERE id=$1 AND group_id=$2 AND revoked_at IS NULL RETURNING id,label',[id(r),a.group_id,label]);if(!x)return missing();return x;});
 });
 api.delete('/v1/devices/:id',async r=>tx(pool,async q=>{
  const a=await auth(r,q,true);
  const x=await one(q,'UPDATE devices SET revoked_at=COALESCE(revoked_at,now()) WHERE id=$1 AND group_id=$2 RETURNING id',[id(r),a.group_id]);
  if(!x)return missing();
  await q.query('UPDATE sessions SET revoked_at=COALESCE(revoked_at,now()) WHERE device_id=$1',[x.id]);
  await q.query('UPDATE pairing_invites SET consumed_at=COALESCE(consumed_at,now()) WHERE issuer_id=$1',[x.id]);
  return{id:x.id,revoked:true};
 }));

 api.get('/v1/devices/:id/shortcuts',async r=>{
  const a=await auth(r),k=id(r);
  if(!await one(pool,"SELECT 1 FROM devices WHERE id=$1 AND group_id=$2 AND platform='windows' AND revoked_at IS NULL",[k,a.group_id]))return missing();
  const rows=await pool.query('SELECT id,label FROM shortcuts WHERE device_id=$1 ORDER BY position',[k]);return{shortcuts:rows.rows};
 });
 api.put('/v1/devices/:id/shortcuts',async r=>{
  const b=z.object({shortcuts:z.array(z.object({id:z.string().regex(/^[A-Za-z0-9_-]{1,120}$/),label:z.string().trim().min(1).max(80)})).max(50)}).parse(r.body);
  if(new Set(b.shortcuts.map(v=>v.id)).size!==b.shortcuts.length)return fail(400,'INVALID_INPUT','바로가기 ID가 중복되었습니다.');
  return tx(pool,async q=>{
   const a=await auth(r,q,true);
   if(id(r)!==a.id||!await one(q,"SELECT 1 FROM devices WHERE id=$1 AND platform='windows'",[a.id]))return missing();
   await q.query('DELETE FROM shortcuts WHERE device_id=$1',[a.id]);
   for(const [position,v] of b.shortcuts.entries())await q.query('INSERT INTO shortcuts(device_id,id,label,position) VALUES($1,$2,$3,$4)',[a.id,v.id,v.label,position]);
   return b;
  });
 });
 api.post('/v1/transfers',async r=>{
  const sender=await auth(r);
  await gate(r,'transfer',60,sender.id);
  const b=transfer.parse(r.body);
  if(new Set(b.items.map(i=>i.clientItemId)).size!==b.items.length) return fail(400,'INVALID_INPUT','같은 항목 ID가 중복되었습니다.');
  let total=0;
  const parts=b.items.map(i=>{
   if(i.kind==='FILE'){
    if(!i.name||!i.sha256||!i.sizeBytes||i.url!==undefined||i.text!==undefined)return fail(400,'INVALID_INPUT','파일 이름, 크기 및 SHA-256 값이 필요합니다.');
    if(!caps(i.sizeBytes,cfg.MAX_FILE_BYTES))return fail(413,'QUOTA_EXCEEDED','파일 크기 제한을 초과했습니다.');
    const name=i.name.normalize('NFC');if(/[\x00-\x1f\x7f/\\]/.test(name)||name==='.'||name==='..')return fail(400,'INVALID_FILENAME','파일 이름이 올바르지 않습니다.');
    total+=i.sizeBytes;return {...i,name,sha256:i.sha256.toLowerCase(),sizeBytes:i.sizeBytes};
   }
   if(i.sha256!==undefined||i.sizeBytes!==undefined||(i.kind==='TEXT'&&i.url!==undefined)||(i.kind==='URL'&&i.text!==undefined))return fail(400,'INVALID_INPUT','항목 유형과 입력이 일치하지 않습니다.');
   if(i.kind==='URL'){
    let u:URL;try{u=new URL(i.url??'')}catch{return fail(400,'INVALID_LINK','웹 주소가 올바르지 않습니다.')}
    if(!['http:','https:'].includes(u.protocol)||!u.hostname||u.username||u.password||!(i.url??'').match(/^https?:\/\//i))return fail(400,'INVALID_LINK','HTTP 또는 HTTPS 주소만 보낼 수 있습니다.');
   }else if(!i.text||Buffer.byteLength(i.text)>65536)return fail(400,'INVALID_INPUT','텍스트는 UTF-8 기준 64KiB까지 보낼 수 있습니다.');
   return{...i,sizeBytes:0};
  });
  if(!caps(total,cfg.MAX_TRANSFER_BYTES))return fail(413,'QUOTA_EXCEEDED','전체 전송 크기 제한을 초과했습니다.');
  const digest=hash(JSON.stringify(b));
  return tx(pool,async q=>{
   const a=await auth(r,q,true);
   await q.query('SELECT id FROM groups WHERE id=$1 FOR UPDATE',[a.group_id]);
   const prior=await one(q,'SELECT id,request_hash FROM transfers WHERE sender_id=$1 AND client_request_id=$2',[a.id,b.clientRequestId]);
   if(prior){
    if(prior.request_hash!==digest)return fail(409,'REQUEST_CONFLICT','같은 요청 번호로 다른 내용이 보내졌습니다.');
    const xs=await q.query<ItemRow>(selectItem+' WHERE t.id=$1 ORDER BY i.created_at,i.id',[prior.id]);const ordered=new Map(xs.rows.map(i=>[i.client_item_id,i]));return{transferId:prior.id,items:parts.map(i=>wire(ordered.get(i.clientItemId)!))};
   }
   if(!await one(q,'SELECT 1 FROM devices WHERE id=$1 AND group_id=$2 AND revoked_at IS NULL',[b.recipientDeviceId,a.group_id])||b.recipientDeviceId===a.id)return missing();
   if(b.shortcutId&&!await one(q,'SELECT 1 FROM shortcuts WHERE device_id=$1 AND id=$2',[b.recipientDeviceId,b.shortcutId]))return fail(409,'SHORTCUT_UNAVAILABLE','대상 PC에서 바로가기를 확인하세요.');
   if(b.replyToTransferId&&!await one(q,'SELECT 1 FROM transfers WHERE id=$1 AND group_id=$2 AND recipient_id=$3',[b.replyToTransferId,a.group_id,a.id]))return missing();
   const quota=await one(q,`SELECT COALESCE(SUM(i.size_bytes),0) AS total FROM items i JOIN transfers t ON t.id=i.transfer_id WHERE t.group_id=$1 AND (i.state IN ('RESERVED','UPLOADING','VERIFYING','READY') OR i.cleanup_pending)`,[a.group_id]);
   if(!caps(Number(quota.total)+total,cfg.GROUP_QUOTA_BYTES))return fail(413,'QUOTA_EXCEEDED','기기 그룹의 중계 저장 공간이 부족합니다.');
   const transferId=randomUUID();
   await q.query(`INSERT INTO transfers(id,group_id,sender_id,recipient_id,client_request_id,request_hash,reply_to_transfer_id,shortcut_id,expires_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9)`,[transferId,a.group_id,a.id,b.recipientDeviceId,b.clientRequestId,digest,b.replyToTransferId??null,b.shortcutId??null,cutoff(cfg.READY_TTL_SECONDS+cfg.UPLOAD_TTL_SECONDS)]);
   const ids=[];
   for(const i of parts){
    const itemId=randomUUID();ids.push(itemId);
    await q.query(`INSERT INTO items(id,transfer_id,client_item_id,kind,name,media_type,size_bytes,sha256,object_key,link_url,text_content,state,expires_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)`,[itemId,transferId,i.clientItemId,i.kind,i.name??null,i.mediaType??null,i.sizeBytes,i.sha256??null,i.kind==='FILE'?`relay/${a.group_id}/${itemId}`:null,i.url??null,i.text??null,i.kind==='FILE'?'RESERVED':'READY',cutoff(i.kind==='FILE'?cfg.UPLOAD_TTL_SECONDS:cfg.READY_TTL_SECONDS)]);
   }
   if(parts.some(i=>i.kind!=='FILE'))await event(q,{recipient_id:b.recipientDeviceId,transfer_id:transferId});
   const xs=await q.query<ItemRow>(selectItem+' WHERE t.id=$1',[transferId]);const keyed=new Map(xs.rows.map(i=>[i.id,i]));
   return{transferId,items:ids.map(k=>wire(keyed.get(k)!))};
  });
 });

 api.post('/v1/items/:id/upload',async r=>tx(pool,async q=>{
  const a=await auth(r,q,true),i=await lookup(q,id(r),a,'sender',true);checkAlive(i);
  if(!i.object_key)return fail(409,'INVALID_ITEM','파일이 아닌 항목입니다.');
  if(i.state==='RESERVED'){
   const uploadId=await storage.begin(i.object_key);
   await q.query(`UPDATE items SET upload_id=$2,state='UPLOADING' WHERE id=$1`,[i.id,uploadId]);i.state='UPLOADING';i.upload_id=uploadId;
  }
  const out=makeUpload(i);
  if(i.state==='UPLOADING'&&i.upload_id)out.parts=(await storage.parts(i.object_key,i.upload_id)).map(partWire);
  return out;
 }));
 api.get('/v1/items/:id/upload',async r=>{
  const a=await auth(r),i=await lookup(pool,id(r),a,'sender');checkAlive(i);const out=makeUpload(i);
  if(i.state==='UPLOADING'&&i.object_key&&i.upload_id)out.parts=(await storage.parts(i.object_key,i.upload_id)).map(partWire);
  return out;
 });
 api.post('/v1/items/:id/upload/parts',async r=>{
  const {number}=z.object({number:index}).parse(r.body);
  return tx(pool,async q=>{
   const a=await auth(r,q,true),i=await lookup(q,id(r),a,'sender',true);checkAlive(i);
   if(i.state!=='UPLOADING'||!i.upload_id||!i.object_key)return fail(409,'UPLOAD_INCOMPLETE','파일 전송을 먼저 시작하세요.',true);
   const start=(number-1)*PART_SIZE,size=Math.min(PART_SIZE,Number(i.size_bytes)-start);
   if(size<=0)return fail(400,'INVALID_INPUT','청크 번호가 범위를 벗어났습니다.');
   return{url:await storage.signPart(i.object_key,i.upload_id,number,size),sizeBytes:size,expiresIn:60};
  });
 });
 api.post('/v1/items/:id/upload/complete',async r=>{
  const b=z.object({parts:z.array(z.object({number:index,etag:z.string().min(1).max(128)})).max(10000)}).parse(r.body);
  const first=await tx(pool,async q=>{
   const a=await auth(r,q,true),i=await lookup(q,id(r),a,'sender',true);checkAlive(i);
   if(i.state==='READY'||i.state==='FAILED')return i;
   if(!i.object_key||!i.upload_id||!['UPLOADING','VERIFYING'].includes(i.state))return fail(409,'UPLOAD_INCOMPLETE','업로드가 완료되지 않았습니다.',true);
   if(i.state==='UPLOADING'){
    const p=(await storage.parts(i.object_key,i.upload_id)).sort((a,b)=>a.number-b.number),n=Math.ceil(Number(i.size_bytes)/PART_SIZE);
    const byNo=new Map(b.parts.map(x=>[x.number,x.etag.replace(/^"|"$/g,'')]));
    if(p.length!==n||byNo.size!==n||b.parts.length!==n||p.some((x,j)=>x.number!==j+1||x.size!==Math.min(PART_SIZE,Number(i.size_bytes)-j*PART_SIZE)||x.etag.replace(/^"|"$/g,'')!==byNo.get(x.number)))return fail(409,'UPLOAD_INCOMPLETE','누락되거나 올바르지 않은 청크가 있습니다.',true);
    await q.query(`UPDATE items SET state='VERIFYING' WHERE id=$1`,[i.id]);i.state='VERIFYING';
   }
   return i;
  });
  if(first.state==='READY')return wire(first);
  if(first.state==='FAILED')return fail(422,'HASH_MISMATCH','파일 무결성 검증에 실패했습니다.');
  const outcome=await tx(pool,async q=>{
   const a=await auth(r,q,true),i=await lookup(q,id(r),a,'sender',true);checkAlive(i);
   if(i.state==='READY'||i.state==='FAILED')return i;
   if(i.state!=='VERIFYING'||!i.object_key||!i.upload_id)return fail(409,'UPLOAD_INCOMPLETE','전송 상태를 다시 확인하세요.',true);
   if(!await storage.exists(i.object_key)){
    const p=(await storage.parts(i.object_key,i.upload_id)).sort((x,y)=>x.number-y.number);
    if(p.length!==Math.ceil(Number(i.size_bytes)/PART_SIZE)||p.some((x,j)=>x.number!==j+1||x.size!==Math.min(PART_SIZE,Number(i.size_bytes)-j*PART_SIZE)))return fail(409,'UPLOAD_INCOMPLETE','누락되거나 올바르지 않은 청크가 있습니다.',true);
    await storage.complete(i.object_key,i.upload_id,p);
   }
   const check=await storage.verify(i.object_key,Number(i.size_bytes));
   if(check.bytes!==Number(i.size_bytes)||!check.hash||check.hash!==i.sha256){
    await q.query(`UPDATE items SET state='FAILED',cleanup_pending=true WHERE id=$1`,[i.id]);i.state='FAILED';return i;
   }
   i.expires_at=cutoff(cfg.READY_TTL_SECONDS);
   await q.query(`UPDATE items SET state='READY',expires_at=$2,upload_id=NULL WHERE id=$1`,[i.id,i.expires_at]);
   i.state='READY';await event(q,i);return i;
  });
  if(outcome.state==='FAILED')return fail(422,'HASH_MISMATCH','파일 무결성 검증에 실패했습니다.');
  return wire(outcome);
 });
 api.delete('/v1/items/:id/upload',async r=>tx(pool,async q=>{
  const a=await auth(r,q,true),i=await lookup(q,id(r),a,'sender',true);checkAlive(i);
  if(i.state==='CANCELED')return{state:i.state};
  if(!['RESERVED','UPLOADING','VERIFYING'].includes(i.state))return fail(409,'INVALID_STATE','이미 완료된 전송입니다.');
  await q.query(`UPDATE items SET state='CANCELED',cleanup_pending=$2 WHERE id=$1`,[i.id,Boolean(i.upload_id)]);
  return{state:'CANCELED'};
 }));
 api.get('/v1/inbox',async r=>{
  const a=await auth(r);
  const {cursor}=z.object({cursor:z.string().regex(/^\d{1,18}$/).optional()}).parse(r.query);
  // An event is a hint; return current state, not an implicitly acknowledged download.
  if(cursor===undefined){
   return tx(pool,async q=>{
    await q.query('SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY');
    const head=await one(q,'SELECT COALESCE(MAX(id),0) AS cursor FROM outbox_events WHERE recipient_id=$1',[a.id]);
    const xs=await q.query<ItemRow>(selectItem+" WHERE t.recipient_id=$1 AND t.group_id=$2 AND i.state IN ('READY','EXPIRED') ORDER BY i.created_at DESC,i.id DESC LIMIT 500",[a.id,a.group_id]);
    return{items:xs.rows.map(wire),cursor:head.cursor,hasMore:false};
   });
  }
  const events=await pool.query<{id:string;transfer_id:string}>('SELECT id,transfer_id FROM outbox_events WHERE recipient_id=$1 AND id>$2 ORDER BY id LIMIT 101',[a.id,cursor]);
  const page=events.rows.slice(0,100),ids=[...new Set(page.map(e=>e.transfer_id))];
  const xs=await pool.query<ItemRow>(selectItem+" WHERE t.recipient_id=$1 AND t.group_id=$2 AND t.id=ANY($3::uuid[]) AND i.state IN ('READY','EXPIRED') ORDER BY i.created_at DESC,i.id DESC",[a.id,a.group_id,ids]);
  return{items:xs.rows.map(wire),cursor:page.at(-1)?.id??cursor,hasMore:events.rows.length>100};
 });
 api.get('/v1/transfers/:id',async r=>{
  const a=await auth(r),t=await one(pool,'SELECT * FROM transfers WHERE id=$1 AND group_id=$2 AND (sender_id=$3 OR recipient_id=$3)',[id(r),a.group_id,a.id]);
  if(!t)return missing();const xs=await pool.query<ItemRow>(selectItem+" WHERE t.id=$1 AND (t.sender_id=$2 OR i.state IN ('READY','EXPIRED')) ORDER BY i.created_at,i.id",[t.id,a.id]);
  if(t.recipient_id===a.id&&xs.rows.length===0)return missing();
  return{transferId:t.id,senderId:t.sender_id,recipientDeviceId:t.recipient_id,items:xs.rows.map(wire)};
 });
 api.post('/v1/items/:id/download',async r=>tx(pool,async q=>{
  const a=await auth(r,q,true),i=await lookup(q,id(r),a,'recipient',true);
  if(i.state!=='READY'&&i.state!=='EXPIRED')return missing();
  checkAlive(i);
  if(!i.object_key||!await storage.exists(i.object_key))return missing();
  return{url:await storage.download(i.object_key),expiresIn:60};
 }));
 api.put('/v1/items/:id/receipt',async r=>{
  const b=z.object({status:z.enum(['SAVED','OPENED','COPIED'])}).parse(r.body);
  return tx(pool,async q=>{
   const a=await auth(r,q,true),i=await lookup(q,id(r),a,'recipient',true);
   if(!['READY','EXPIRED'].includes(i.state))return missing();
   const allowed={FILE:'SAVED',URL:'OPENED',TEXT:'COPIED'}[i.kind];if(b.status!==allowed)return fail(400,'INVALID_INPUT','항목에 맞는 수신 상태를 선택하세요.');
   const p=await one(q,`INSERT INTO receipts(item_id,recipient_id,status) VALUES($1,$2,$3) ON CONFLICT(item_id,recipient_id) DO UPDATE SET status=receipts.status RETURNING status,saved_at`,[i.id,a.id,b.status]);
   return{itemId:i.id,status:p.status,savedAt:p.saved_at};
  });
 });
 return api;
}

export async function clean(pool:Pool,s:Storage){
 await tx(pool,async q=>{
  if(!(await q.query('SELECT pg_try_advisory_xact_lock(37221002) AS locked')).rows[0].locked)return;
  const xs=await q.query<{id:string;transfer_id:string;object_key:string|null;upload_id:string|null;state:string;recipient_id:string}>(`SELECT i.id,i.transfer_id,i.object_key,i.upload_id,i.state,t.recipient_id FROM items i JOIN transfers t ON t.id=i.transfer_id WHERE i.cleanup_pending OR (i.expires_at<=now() AND i.state IN ('RESERVED','UPLOADING','VERIFYING','READY')) ORDER BY i.expires_at LIMIT 100 FOR UPDATE OF i SKIP LOCKED`);
  for(const i of xs.rows){
   if(i.object_key)try{await s.remove(i.object_key,i.upload_id??undefined)}catch{
    await q.query('UPDATE items SET cleanup_pending=true WHERE id=$1',[i.id]);continue;
   }
   if(i.state==='READY')await emit(q,i.recipient_id,i.transfer_id);
   await q.query(`UPDATE items SET state=CASE WHEN state IN ('FAILED','CANCELED') THEN state ELSE 'EXPIRED' END,cleanup_pending=false,upload_id=NULL,link_url=NULL,text_content=NULL WHERE id=$1`,[i.id]);
  }
  await q.query("DELETE FROM rate_limits WHERE minute < EXTRACT(epoch FROM now())/60-120");
  await q.query("DELETE FROM auth_challenges WHERE expires_at < now()-interval '1 day'");
  await q.query("DELETE FROM pairing_invites WHERE expires_at < now()-interval '2 days'");
 });
}
