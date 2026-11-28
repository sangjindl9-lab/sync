import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHash,generateKeyPairSync,randomUUID,sign} from 'node:crypto';
import {S3Client,CreateBucketCommand} from '@aws-sdk/client-s3';
import {app,clean} from '../src/app.js';
import {config,PART_SIZE} from '../src/config.js';
import {poolFor} from '../src/db.js';
import {migrate} from '../src/migrate.js';
import {storage} from '../src/storage.js';

test('config refuses missing or weak relay credentials',()=>{
 assert.throws(()=>config({}));
 assert.throws(()=>config({DATABASE_URL:'postgres://localhost/db',APP_SECRET:'weak',S3_ENDPOINT:'http://localhost:9000',S3_BUCKET:'test',S3_ACCESS_KEY:'user',S3_SECRET_KEY:'long-local'}));
});
test('HTTP contract: signed pairing, isolated delivery, multipart resume, receipts, expiry', {skip:!process.env.TEST_DATABASE_URL,timeout:120000},async t=>{
 const c=config({...process.env,DATABASE_URL:process.env.TEST_DATABASE_URL,PILOT_ENROLLMENT_CODE:'synthetic-pilot-code-only',READY_TTL_SECONDS:'6',UPLOAD_TTL_SECONDS:'40'});
 const pool=poolFor(c.DATABASE_URL),s=storage(c),api=app(c,pool,s);
 const bootstrap=new S3Client({region:c.S3_REGION,endpoint:c.S3_ENDPOINT,forcePathStyle:true,credentials:{accessKeyId:c.S3_ACCESS_KEY,secretAccessKey:c.S3_SECRET_KEY}});
 t.after(async()=>{bootstrap.destroy();await api.close();s.close();await pool.end()});
 try{await bootstrap.send(new CreateBucketCommand({Bucket:c.S3_BUCKET}))}catch(e){if(!['BucketAlreadyOwnedByYou','BucketAlreadyExists'].includes((e as Error).name))throw e;}
 await migrate(pool);await migrate(pool);
 const address=await api.listen({host:'127.0.0.1',port:0});
 async function req(method:'GET'|'POST'|'PUT'|'DELETE',url:string,payload?:Record<string,unknown>,token?:string,status=200){
  const headers=new Headers();
  if(token)headers.set('authorization','Bearer '+token);
  if(payload)headers.set('content-type','application/json');
  const r=await fetch(address+url,{method,headers,body:payload?JSON.stringify(payload):undefined});
  const body=await r.text();assert.equal(r.status,status,`${method} ${url}: ${body}`);return {data:JSON.parse(body),headers:r.headers};
 }
 const identity=(platform:'android'|'ios'|'windows',label:string)=>{
  const {publicKey,privateKey}=generateKeyPairSync('ed25519');
  return{privateKey,body:{publicKey:publicKey.export({type:'spki',format:'der'}).subarray(-32).toString('base64url'),platform,label}};
 };
 async function login(deviceId:string,i:ReturnType<typeof identity>){
  const {data:c}=await req('POST','/v1/auth/challenge',{deviceId});
  const signature=sign(null,Buffer.from(c.nonce,'base64url'),i.privateKey).toString('base64url');
  const {data:s}=await req('POST','/v1/auth/token',{deviceId,challengeId:c.challengeId,signature});
  return{...s,deviceId,challengeId:c.challengeId,signature};
 }
 const owner=identity('android','폰'), receiver=identity('windows','PC'), stranger=identity('ios','다른 그룹');
 const denied=await req('POST','/v1/groups',owner.body,undefined,403);
 assert.equal(denied.data.code,'PILOT_ENROLLMENT_REQUIRED');
 const enrollmentCode='synthetic-pilot-code-only';
 const {data:oa}=await req('POST','/v1/groups',{...owner.body,enrollmentCode}),{data:sa}=await req('POST','/v1/groups',{...stranger.body,enrollmentCode});
 const A=await login(oa.deviceId,owner),X=await login(sa.deviceId,stranger);
 await req('POST','/v1/auth/token',{deviceId:oa.deviceId,challengeId:A.challengeId,signature:A.signature},undefined,401);
 const {data:invite}=await req('POST','/v1/pairing/invites',{},A.accessToken);
 const {data:pending}=await req('POST','/v1/pairing/requests',{...receiver.body,code:invite.code});
 await req('GET','/v1/pairing/requests/'+pending.id,undefined,X.accessToken,404);
 assert.equal((await req('GET','/v1/pairing/requests/'+pending.id,undefined,pending.pollSecret)).data.status,'PENDING');
 await req('POST','/v1/pairing/requests/'+pending.id+'/approve',{verificationCode:pending.verificationCode},X.accessToken,404);
 await req('POST','/v1/pairing/requests/'+pending.id+'/approve',{verificationCode:pending.verificationCode==='000000'?'999999':'000000'},A.accessToken,400);
 const {data:joined}=await req('POST','/v1/pairing/requests/'+pending.id+'/approve',{verificationCode:pending.verificationCode},A.accessToken);
 assert.equal(joined.groupId,oa.groupId);
 await req('POST','/v1/pairing/requests',{...identity('ios','다른 기기').body,secret:invite.secret},undefined,409);
 const B=await login(joined.deviceId,receiver);
 const list=(await req('GET','/v1/devices',undefined,B.accessToken)).data.devices;
 assert.deepEqual(new Set(list.map((d:{label:string})=>d.label)),new Set(['폰','PC']));
 await req('PUT',`/v1/devices/${joined.deviceId}/shortcuts`,{shortcuts:[{id:'receipts',label:'영수증'}]},A.accessToken,404);
 await req('PUT',`/v1/devices/${joined.deviceId}/shortcuts`,{shortcuts:[{id:'receipts',label:'영수증',localPath:'C:\\secret-folder'}]},B.accessToken);
 assert.deepEqual((await req('GET',`/v1/devices/${joined.deviceId}/shortcuts`,undefined,A.accessToken)).data.shortcuts,[{id:'receipts',label:'영수증'}]);
 await req('GET',`/v1/devices/${joined.deviceId}/shortcuts`,undefined,X.accessToken,404);
 const content=Buffer.concat([Buffer.alloc(PART_SIZE,0xf1),Buffer.from('sample')]),sha256=createHash('sha256').update(content).digest('hex');
 const body={recipientDeviceId:joined.deviceId,clientRequestId:randomUUID(),shortcutId:'receipts',items:[{clientItemId:'a',kind:'FILE',name:'한글 사진.jpg',mediaType:'image/jpeg',sizeBytes:content.length,sha256},{clientItemId:'b',kind:'URL',url:'https://example.org/?src=app'},{clientItemId:'c',kind:'TEXT',text:'원주 테스트'}]};
 await req('POST','/v1/transfers',{...body,items:[{clientItemId:'u',kind:'URL',url:'javascript:alert(1)'}]},A.accessToken,400);
 const {data:tr}=await req('POST','/v1/transfers',body,A.accessToken);
 assert.equal((await req('POST','/v1/transfers',body,A.accessToken)).data.transferId,tr.transferId);
 await req('POST','/v1/transfers',{...body,items:[{clientItemId:'c',kind:'TEXT',text:'다른 값'}]},A.accessToken,409);
 const item=tr.items[0].id;
 const {data:inbox}=await req('GET','/v1/inbox',undefined,B.accessToken);
 assert.deepEqual(new Set(inbox.items.map((i:{kind:string})=>i.kind)),new Set(['URL','TEXT']));
 await req('POST',`/v1/items/${item}/download`,{},B.accessToken,404);
 const {data:up}=await req('POST',`/v1/items/${item}/upload`,{},A.accessToken);
 assert.equal(up.partSize,PART_SIZE);
 async function part(number:number,bytes:Buffer){
  const {data:p}=await req('POST',`/v1/items/${item}/upload/parts`,{number},A.accessToken);
  assert.equal(p.sizeBytes,bytes.length);
  const res=await fetch(p.url,{method:'PUT',body:new Uint8Array(bytes),headers:{'content-length':String(bytes.length)}});
  assert.equal(res.status,200,await res.text());
  assert.ok(res.headers.get('etag'));return{number,etag:res.headers.get('etag')!};
 }
 const p1=await part(1,content.subarray(0,PART_SIZE));
 assert.equal((await req('GET',`/v1/items/${item}/upload`,undefined,A.accessToken)).data.parts[0].etag,p1.etag);
 await req('POST',`/v1/items/${item}/upload/complete`,{parts:[p1]},A.accessToken,409);
 const p2=await part(2,content.subarray(PART_SIZE));
 const done={parts:[p1,p2]};
 assert.equal((await req('POST',`/v1/items/${item}/upload/complete`,done,A.accessToken)).data.state,'READY');
 assert.equal((await req('POST',`/v1/items/${item}/upload/complete`,done,A.accessToken)).data.state,'READY');
 const second=(await req('GET',`/v1/inbox?cursor=${inbox.cursor}`,undefined,B.accessToken)).data;
 assert.equal(second.items.find((i:{id:string})=>i.id===item).name,'한글 사진.jpg');
 await req('GET',`/v1/transfers/${tr.transferId}`,undefined,X.accessToken,404);
 await req('POST',`/v1/items/${item}/download`,{},X.accessToken,404);
 await req('POST',`/v1/items/${item}/download`,{},A.accessToken,404);
 const {data:link}=await req('POST',`/v1/items/${item}/download`,{},B.accessToken);
 assert.equal(link.expiresIn,60);
 const remote=await fetch(link.url);assert.equal(remote.status,200);
 assert.equal(createHash('sha256').update(Buffer.from(await remote.arrayBuffer())).digest('hex'),sha256);
 const receipt=`/v1/items/${item}/receipt`;
 const saved=(await req('PUT',receipt,{status:'SAVED'},B.accessToken)).data;
 assert.equal((await req('PUT',receipt,{status:'SAVED'},B.accessToken)).data.savedAt,saved.savedAt);
 assert.equal((await req('GET',`/v1/transfers/${tr.transferId}`,undefined,A.accessToken)).data.items.find((i:{id:string})=>i.id===item).receiptStatus,'SAVED');
 const renewed=(await req('POST','/v1/auth/refresh',{refreshToken:B.refreshToken})).data;
 await req('POST','/v1/auth/refresh',{refreshToken:B.refreshToken},undefined,401);
 await new Promise(ok=>setTimeout(ok,6200));await clean(pool,s);
 assert.equal((await req('POST',`/v1/items/${item}/download`,{},renewed.accessToken,410)).data.code,'ITEM_EXPIRED');
 await req('DELETE',`/v1/devices/${joined.deviceId}`,undefined,A.accessToken);
 assert.equal((await req('GET','/v1/inbox',undefined,renewed.accessToken,401)).data.code,'DEVICE_REVOKED');
 await req('POST','/v1/auth/refresh',{refreshToken:renewed.refreshToken},undefined,401);
});
