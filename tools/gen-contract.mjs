#!/usr/bin/env node
// contract/openapi.yaml 의 ENUM을 서버(TypeScript)와 클라이언트(Dart) 코드로 생성한다.
// `--check` 를 주면 생성 결과가 커밋된 파일과 같은지 검사만 한다(CI용).
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const require = createRequire(path.join(root, 'server', 'package.json'));
const YAML = require('yaml');

const doc = YAML.parse(readFileSync(path.join(root, 'contract/openapi.yaml'), 'utf8'));
const schemas = doc.components.schemas;
const ENUMS = ['Platform', 'FormFactor', 'ItemKind', 'ItemState', 'TransferStatus', 'ReceiptStatus', 'PairingStatus', 'EventKind', 'ErrorCode'];

const header = '// 생성된 파일. 직접 고치지 말고 contract/openapi.yaml 을 고친 뒤\n// `npm run gen:contract` (server/) 를 실행한다.\n';

let ts = header + '\n';
for (const name of ENUMS) {
  const values = schemas[name].enum;
  ts += `export const ${name}Values = [${values.map((v) => `'${v}'`).join(', ')}] as const;\n`;
  ts += `export type ${name} = (typeof ${name}Values)[number];\n\n`;
}
ts += `export const API_VERSION = '${doc.info.version}';\n`;

const camel = (v) => {
  const s = v.toLowerCase().replace(/_([a-z0-9])/g, (_, c) => c.toUpperCase());
  return s;
};
let dart = header + '// ignore_for_file: constant_identifier_names\n\n';
// dart:io 의 Platform 과 이름이 겹치지 않게 한다.
const DART_NAMES = { Platform: 'DevicePlatform' };
for (const schemaName of ENUMS) {
  const values = schemas[schemaName].enum;
  const name = DART_NAMES[schemaName] ?? schemaName;
  dart += `enum ${name} {\n`;
  dart += values.map((v) => `  ${camel(v)}('${v}')`).join(',\n') + ';\n\n';
  dart += `  const ${name}(this.wire);\n  final String wire;\n\n`;
  dart += `  static ${name}? tryParse(String? value) {\n    for (final v in values) {\n      if (v.wire == value) return v;\n    }\n    return null;\n  }\n}\n\n`;
}
dart += `const apiVersion = '${doc.info.version}';\n`;

const outputs = [
  [path.join(root, 'server/src/contract.gen.ts'), ts],
  [path.join(root, 'client/lib/contract/contract.g.dart'), dart],
];

const check = process.argv.includes('--check');
let dirty = false;
for (const [file, content] of outputs) {
  if (check) {
    if (!existsSync(file) || readFileSync(file, 'utf8') !== content) {
      console.error(`계약과 다름: ${path.relative(root, file)}`);
      dirty = true;
    }
  } else {
    writeFileSync(file, content);
    console.log(`생성: ${path.relative(root, file)}`);
  }
}
if (dirty) process.exit(1);
