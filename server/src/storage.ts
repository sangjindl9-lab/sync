import {S3Client,CreateMultipartUploadCommand,ListPartsCommand,UploadPartCommand,CompleteMultipartUploadCommand,AbortMultipartUploadCommand,GetObjectCommand,DeleteObjectCommand,HeadObjectCommand} from '@aws-sdk/client-s3';
import {getSignedUrl} from '@aws-sdk/s3-request-presigner';
import {createHash} from 'node:crypto';
import type {Config} from './config.js';
export function storage(c:Config){
 const credentials={accessKeyId:c.S3_ACCESS_KEY,secretAccessKey:c.S3_SECRET_KEY};
 const common={credentials,region:c.S3_REGION,forcePathStyle:c.S3_FORCE_PATH_STYLE,requestChecksumCalculation:'WHEN_REQUIRED' as const,responseChecksumValidation:'WHEN_REQUIRED' as const};
 const internal=new S3Client({...common,endpoint:c.S3_ENDPOINT});
 const publicClient=new S3Client({...common,endpoint:c.S3_PUBLIC_ENDPOINT??c.S3_ENDPOINT});
 const key=(key:string)=>({Bucket:c.S3_BUCKET,Key:key});
 const missing=(e:unknown)=>['NotFound','NoSuchKey','NoSuchUpload'].includes((e as Error)?.name);
 return {
  async begin(k:string){const r=await internal.send(new CreateMultipartUploadCommand({...key(k),ContentType:'application/octet-stream'}));if(!r.UploadId)throw Error('missing upload id');return r.UploadId},
  async parts(k:string,id:string){const list:{number:number;etag:string;size:number}[]=[];let marker:string|undefined;
   do{const r=await internal.send(new ListPartsCommand({...key(k),UploadId:id,PartNumberMarker:marker}));
    for(const p of r.Parts??[]){if(p.PartNumber&&p.ETag&&p.Size!==undefined)list.push({number:p.PartNumber,etag:p.ETag,size:p.Size})}
    marker=r.IsTruncated?r.NextPartNumberMarker:undefined;
   }while(marker);return list},
  signPart(k:string,id:string,n:number,size:number){return getSignedUrl(publicClient,new UploadPartCommand({...key(k),UploadId:id,PartNumber:n,ContentLength:size}),{expiresIn:60,signableHeaders:new Set(['content-length'])})},
  async complete(k:string,id:string,parts:{number:number;etag:string}[]){await internal.send(new CompleteMultipartUploadCommand({...key(k),UploadId:id,MultipartUpload:{Parts:parts.map(p=>({PartNumber:p.number,ETag:p.etag}))}}))},
  async exists(k:string){try{await internal.send(new HeadObjectCommand(key(k)));return true}catch(e){if(missing(e))return false;throw e}},
  async verify(k:string,limit:number){const r=await internal.send(new GetObjectCommand(key(k)));if(!r.Body)throw Error('missing body');const hash=createHash('sha256');let bytes=0;
   for await(const chunk of r.Body as AsyncIterable<Uint8Array>){bytes+=chunk.byteLength;if(bytes>limit)return {bytes,hash:null};hash.update(chunk)}
   return {bytes,hash:hash.digest('hex')}},
  download(k:string){return getSignedUrl(publicClient,new GetObjectCommand(key(k)),{expiresIn:60})},
  async remove(k:string,id?:string){if(id)try{await internal.send(new AbortMultipartUploadCommand({...key(k),UploadId:id}))}catch(e){if(!missing(e))throw e};await internal.send(new DeleteObjectCommand(key(k)))},
  close(){internal.destroy();publicClient.destroy()},
 };
}
export type Storage=ReturnType<typeof storage>;
