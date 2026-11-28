// S3 호환 비공개 객체 저장소. 파일은 스트림으로만 다루고 통째로 메모리에 올리지 않는다.
import {
  AbortMultipartUploadCommand,
  CompleteMultipartUploadCommand,
  CreateBucketCommand,
  CreateMultipartUploadCommand,
  DeleteObjectCommand,
  GetObjectCommand,
  HeadBucketCommand,
  HeadObjectCommand,
  ListPartsCommand,
  PutObjectCommand,
  S3Client,
  UploadPartCommand,
} from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { createHash } from 'node:crypto';
import type { Readable } from 'node:stream';
import type { Config } from './config.js';

export interface StoredPart {
  partNumber: number;
  sizeBytes: number;
  etag: string;
}

function isNotFound(err: unknown): boolean {
  const e = err as { name?: string; $metadata?: { httpStatusCode?: number } };
  return (
    e?.name === 'NoSuchUpload' || e?.name === 'NoSuchKey' || e?.name === 'NotFound' || e?.$metadata?.httpStatusCode === 404
  );
}

export class ObjectStore {
  private readonly client: S3Client;
  /** 서명 URL 전용 클라이언트(기기가 접근하는 주소 기준) */
  private readonly signer: S3Client;
  private readonly bucket: string;

  constructor(cfg: Config['s3']) {
    const base = {
      region: cfg.region,
      forcePathStyle: cfg.forcePathStyle,
      credentials: cfg.accessKeyId ? { accessKeyId: cfg.accessKeyId, secretAccessKey: cfg.secretAccessKey } : undefined,
      // 서명 URL에 체크섬 쿼리를 강제하지 않는다(브라우저가 아닌 단순 PUT 클라이언트용).
      requestChecksumCalculation: 'WHEN_REQUIRED' as const,
      responseChecksumValidation: 'WHEN_REQUIRED' as const,
    };
    this.client = new S3Client({ ...base, endpoint: cfg.endpoint });
    this.signer = new S3Client({ ...base, endpoint: cfg.publicEndpoint ?? cfg.endpoint });
    this.bucket = cfg.bucket;
  }

  /** 로컬 개발 편의: 버킷이 없으면 만든다(비공개 기본값). */
  async ensureBucket(): Promise<void> {
    try {
      await this.client.send(new HeadBucketCommand({ Bucket: this.bucket }));
    } catch {
      await this.client.send(new CreateBucketCommand({ Bucket: this.bucket }));
    }
  }

  async createMultipart(key: string, contentType?: string): Promise<string> {
    const res = await this.client.send(
      new CreateMultipartUploadCommand({ Bucket: this.bucket, Key: key, ContentType: contentType ?? 'application/octet-stream' }),
    );
    if (!res.UploadId) throw new Error('저장소가 업로드 ID를 주지 않았습니다');
    return res.UploadId;
  }

  /** 저장소 기준 파트 목록. 업로드가 없으면 null */
  async listParts(key: string, uploadId: string): Promise<StoredPart[] | null> {
    const parts: StoredPart[] = [];
    let marker: string | undefined;
    try {
      for (;;) {
        const res = await this.client.send(
          new ListPartsCommand({ Bucket: this.bucket, Key: key, UploadId: uploadId, PartNumberMarker: marker }),
        );
        for (const p of res.Parts ?? []) {
          parts.push({ partNumber: p.PartNumber ?? 0, sizeBytes: Number(p.Size ?? 0), etag: p.ETag ?? '' });
        }
        if (!res.IsTruncated) break;
        marker = res.NextPartNumberMarker;
      }
    } catch (err) {
      if (isNotFound(err)) return null;
      throw err;
    }
    return parts.sort((a, b) => a.partNumber - b.partNumber);
  }

  async signPart(key: string, uploadId: string, partNumber: number, ttlSec: number): Promise<string> {
    return getSignedUrl(
      this.signer,
      new UploadPartCommand({ Bucket: this.bucket, Key: key, UploadId: uploadId, PartNumber: partNumber }),
      { expiresIn: ttlSec },
    );
  }

  async completeMultipart(key: string, uploadId: string, parts: StoredPart[]): Promise<void> {
    await this.client.send(
      new CompleteMultipartUploadCommand({
        Bucket: this.bucket,
        Key: key,
        UploadId: uploadId,
        MultipartUpload: { Parts: parts.map((p) => ({ PartNumber: p.partNumber, ETag: p.etag })) },
      }),
    );
  }

  async abortMultipart(key: string, uploadId: string): Promise<void> {
    try {
      await this.client.send(new AbortMultipartUploadCommand({ Bucket: this.bucket, Key: key, UploadId: uploadId }));
    } catch (err) {
      if (!isNotFound(err)) throw err;
    }
  }

  async putEmpty(key: string, contentType?: string): Promise<void> {
    await this.client.send(
      new PutObjectCommand({ Bucket: this.bucket, Key: key, Body: Buffer.alloc(0), ContentType: contentType ?? 'application/octet-stream' }),
    );
  }

  async head(key: string): Promise<{ sizeBytes: number; etag: string } | null> {
    try {
      const res = await this.client.send(new HeadObjectCommand({ Bucket: this.bucket, Key: key }));
      return { sizeBytes: Number(res.ContentLength ?? 0), etag: res.ETag ?? '' };
    } catch (err) {
      if (isNotFound(err)) return null;
      throw err;
    }
  }

  /** 객체를 스트리밍으로 읽어 크기와 SHA-256을 계산한다. */
  async hashObject(key: string): Promise<{ sizeBytes: number; sha256: string }> {
    const res = await this.client.send(new GetObjectCommand({ Bucket: this.bucket, Key: key }));
    const hash = createHash('sha256');
    let size = 0;
    for await (const chunk of res.Body as Readable) {
      const buf = chunk as Buffer;
      size += buf.length;
      hash.update(buf);
    }
    return { sizeBytes: size, sha256: hash.digest('hex') };
  }

  async delete(key: string): Promise<void> {
    await this.client.send(new DeleteObjectCommand({ Bucket: this.bucket, Key: key }));
  }

  async signDownload(key: string, ttlSec: number, fileName?: string | null): Promise<string> {
    return getSignedUrl(
      this.signer,
      new GetObjectCommand({
        Bucket: this.bucket,
        Key: key,
        // 브라우저에서 열리더라도 실행되지 않고 내려받기만 되도록 한다.
        ResponseContentDisposition: 'attachment',
        ResponseContentType: 'application/octet-stream',
      }),
      { expiresIn: ttlSec },
    );
  }

  destroy(): void {
    this.client.destroy();
    this.signer.destroy();
  }
}
