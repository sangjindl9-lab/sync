// contract/openapi.yaml 을 읽어 요청 검증 스키마로 쓴다(서버 검증과 문서가 어긋나지 않게).
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import YAML from 'yaml';

type Json = Record<string, unknown>;

const here = path.dirname(fileURLToPath(import.meta.url));

function locate(): string {
  const candidates = [
    process.env.OPENAPI_PATH,
    path.resolve(here, '../../contract/openapi.yaml'),
    path.resolve(here, '../contract/openapi.yaml'),
  ].filter((p): p is string => !!p);
  for (const p of candidates) if (existsSync(p)) return p;
  throw new Error('contract/openapi.yaml 을 찾을 수 없습니다 (OPENAPI_PATH 로 지정 가능)');
}

export interface Operation {
  operationId: string;
  method: string;
  path: string;
  secured: boolean;
  optionalAuth: boolean;
  body?: Json;
  querystring?: Json;
}

export class Contract {
  readonly doc: Json;
  readonly operations = new Map<string, Operation>();

  constructor(file = locate()) {
    this.doc = YAML.parse(readFileSync(file, 'utf8')) as Json;
    const paths = this.doc.paths as Record<string, Record<string, Json>>;
    for (const [p, methods] of Object.entries(paths)) {
      for (const [method, op] of Object.entries(methods)) {
        const security = op.security as Json[] | undefined;
        const secured = security === undefined ? true : security.some((s) => Object.keys(s).length > 0);
        const optionalAuth = security !== undefined && security.some((s) => Object.keys(s).length === 0) && secured;
        const bodySchema = (((op.requestBody as Json)?.content as Json)?.['application/json'] as Json)?.schema as Json | undefined;
        const queryProps: Json = {};
        for (const raw of (op.parameters as Json[] | undefined) ?? []) {
          const param = this.deref(raw) as Json;
          if (param.in === 'query') queryProps[param.name as string] = param.schema;
        }
        this.operations.set(op.operationId as string, {
          operationId: op.operationId as string,
          method: method.toUpperCase(),
          path: p,
          secured,
          optionalAuth,
          body: bodySchema ? (this.deref(bodySchema) as Json) : undefined,
          querystring: Object.keys(queryProps).length
            ? { type: 'object', additionalProperties: false, properties: this.deref(queryProps) }
            : undefined,
        });
      }
    }
  }

  op(operationId: string): Operation {
    const op = this.operations.get(operationId);
    if (!op) throw new Error(`계약에 없는 operationId: ${operationId}`);
    return op;
  }

  /** $ref 를 풀고 OpenAPI 3.0의 nullable 을 JSON Schema 형태로 바꾼다. */
  deref(node: unknown): unknown {
    if (Array.isArray(node)) return node.map((n) => this.deref(n));
    if (node === null || typeof node !== 'object') return node;
    const obj = node as Json;
    if (typeof obj.$ref === 'string') {
      const target = obj.$ref.replace(/^#\//, '').split('/').reduce<unknown>((acc, key) => (acc as Json)[key], this.doc);
      return this.deref(target);
    }
    const out: Json = {};
    for (const [k, v] of Object.entries(obj)) {
      if (k === 'nullable' || k === 'example' || k === 'examples') continue;
      out[k] = this.deref(v);
    }
    if (obj.nullable === true) return { anyOf: [out, { type: 'null' }] };
    return out;
  }
}
