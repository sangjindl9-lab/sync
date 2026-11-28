import assert from 'node:assert/strict';
import {createHash,generateKeyPairSync,randomUUID,sign} from 'node:crypto';
const base=new URL(process.env.PILOT_BASE_URL??'');
const enrollmentCode=process.env.PILOT_ENROLLMENT_CODE;
if(base.protocol!=='https:'||base.username||base.password||!enrollmentCode||process.env.ALLOW_SYNTHETIC_WRITES!=='true')throw Error('Explicit pilot URL, code and synthetic-write confirmation required');
const sha=b=>createHash('sha256').update(b).digest('hex');
async function api(path,{method='GET',body,token,status=200}={}){
 const headers=new Headers();
 if(token)headers.set('authorization','Bearer '+token);
 if(body)headers.set('content-type','application/json');
 let r;
 try{r=await fetch(new URL('/v1'+path,base),{method,headers,redirect:'error',body:body?JSON.stringify(body):undefined,signal:AbortSignal.timeout(45000)})}
 catch(e){throw Error(method+' '+path+' connection error: '+(e.cause?.code??e.name))}
 const j=await r.json().catch(()=>({}));
 assert.equal(r.status,status,`${method} ${path}: ${j.code??'no JSON code'}`);
 return j;
}
const req=(method,path,body,token,status)=>api(path,{method,body,token,status});
const actor=(platform,label)=>{
 const {publicKey,privateKey}=generateKeyPairSync('ed25519');
 return{privateKey,body:{publicKey:publicKey.export({type:'spki',format:'der'}).subarray(-32).toString('base64url'),platform,label}};
};
async function login(deviceId,a){
 const c=await req('POST','/auth/challenge',{deviceId});
 const signature=sign(null,Buffer.from(c.nonce,'base64url'),a.privateKey).toString('base64url');
 return req('POST','/auth/token',{deviceId,challengeId:c.challengeId,signature});
}
const status=await fetch(new URL('/health',base),{signal:AbortSignal.timeout(20000)});
assert.equal(status.status,200);assert.equal((await status.json()).ok,true);
const a=actor('android','합성 QA 송신'),b=actor('windows','합성 QA 수신'),x=actor('ios','합성 QA 별도 그룹');
const cleanup=[];
try{
 const blocked=await req('POST','/groups',a.body,undefined,403);
 assert.equal(blocked.code,'PILOT_ENROLLMENT_REQUIRED');
 const A=await req('POST','/groups',{...a.body,enrollmentCode});
 const {accessToken:at}=await login(A.deviceId,a);
 cleanup.push({id:A.deviceId,t:at});
 const invite=await req('POST','/pairing/invites',{},at);
 const pending=await req('POST','/pairing/requests',{...b.body,code:invite.code});
 const B=await req('POST','/pairing/requests/'+pending.id+'/approve',{verificationCode:pending.verificationCode},at);
 assert.equal(B.groupId,A.groupId);
 cleanup.unshift({id:B.deviceId,t:at});
 assert.equal((await req('GET','/pairing/requests/'+pending.id,undefined,pending.pollSecret)).status,'APPROVED');
 const {accessToken:bt}=await login(B.deviceId,b);
 const X=await req('POST','/groups',{...x.body,enrollmentCode});
 const {accessToken:xt}=await login(X.deviceId,x);
 cleanup.push({id:X.deviceId,t:xt});
 const bytes=Buffer.concat([Buffer.alloc(8*1024*1024,0x42),Buffer.from('Baro Sync test data only')]);
 const checksum=sha(bytes);
 const body={recipientDeviceId:B.deviceId,clientRequestId:randomUUID(),items:[{clientItemId:'synthetic-data',kind:'FILE',name:'바로동기화-합성검수.bin',mediaType:'application/octet-stream',sizeBytes:bytes.length,sha256:checksum},{clientItemId:'synthetic-link',kind:'URL',url:'https://example.org/'}]};
 const tx=await req('POST','/transfers',body,at);const id=tx.items[0].id;
 const ink=await req('GET','/inbox',undefined,bt);
 assert.equal(ink.items.length,1);assert.equal(ink.items[0].kind,'URL');
 const begin=await req('POST',`/items/${id}/upload`,{},at);
 assert.equal(begin.partSize,8*1024*1024);
 const parts=[];
 for(const n of [1,2]){
  const source=bytes.subarray((n-1)*begin.partSize,n*begin.partSize);
  const ticket=await req('POST',`/items/${id}/upload/parts`,{number:n},at);
  const result=await fetch(ticket.url,{method:'PUT',body:new Uint8Array(source),headers:{'content-length':String(source.length)},redirect:'error',signal:AbortSignal.timeout(45000)});
  const err=result.ok?'':(await result.text()).match(/<Code>([A-Za-z0-9_]+)<\/Code>/)?.[1];
  assert.equal(result.status,200,'storage part operation: '+(err??'HTTP error'));
  const etag=result.headers.get('etag');assert.ok(etag);parts.push({number:n,etag});
  if(n===1){
   const resume=await req('GET',`/items/${id}/upload`,undefined,at);
   assert.equal(resume.parts.length,1);
   assert.equal(resume.parts[0].etag,etag);
  }
 }
 const ready=await req('POST',`/items/${id}/upload/complete`,{parts},at);
 assert.equal(ready.state,'READY');
 const next=await req('GET','/inbox?cursor='+ink.cursor,undefined,bt);
 assert.equal(next.items.find(i=>i.id===id).name,body.items[0].name);
 assert.equal((await req('POST',`/items/${id}/download`,{},xt,404)).code,'NOT_FOUND');
 const down=await req('POST',`/items/${id}/download`,{},bt);
 assert.equal(down.expiresIn,60);
 const result=await fetch(down.url,{redirect:'error',signal:AbortSignal.timeout(45000)});
 assert.equal(result.status,200);
 assert.equal(sha(Buffer.from(await result.arrayBuffer())),checksum);
 const receipt=await req('PUT',`/items/${id}/receipt`,{status:'SAVED'},bt);
 assert.equal(receipt.status,'SAVED');
 console.log(JSON.stringify({health:true,pilotGate:true,paired:true,multipartResume:true,objectByteCount:bytes.length,sha256Match:true,otherGroupDenied:true,receiptConfirmed:true}));
}finally{
 for(const row of cleanup){
  try{await req('DELETE','/devices/'+row.id,undefined,row.t)}catch{console.error('Synthetic QA device revocation could not be confirmed')}
 }
}
