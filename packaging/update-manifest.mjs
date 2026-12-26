// Escreve o latest.json que a 0.4.1 (Tauri) consulta em releases/latest e
// confere a assinatura do instalador como ela conferiria: chave pública
// embutida naquele app, assinatura minisign pré-hash (Ed25519 sobre BLAKE2b)
// e comentário confiável com a versão (requireSignedVersion).
//
// Uso: node packaging/update-manifest.mjs <setup.exe> <setup.exe.sig> <versão> <latest.json>
import { createHash, createPublicKey, verify } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { basename } from 'node:path';

const PUBKEY =
  'dW50cnVzdGVkIGNvbW1lbnQ6IG1pbmlzaWduIHB1YmxpYyBrZXk6IEExQ0M5RkE4NTU5M0VEN0UKUldSKzdaTlZxSi9Nb1laWGxNNmNRaTZNbStadnlieFl4dmcweXlXRG1nQUhqdmVsTkN5TWVUVFMK';
const REPO = 'https://github.com/PHSebastiao/mudae-crop';

const [setup, sigFile, version, out] = process.argv.slice(2);
if (!out) throw new Error('uso: update-manifest.mjs <setup> <sig> <versão> <latest.json>');

const lines = (b64) => Buffer.from(b64, 'base64').toString('utf8').split(/\r?\n/);
const key = Buffer.from(lines(PUBKEY)[1], 'base64');
const signature = readFileSync(sigFile, 'utf8').trim();
const [, sigLine, comment, globalLine] = lines(signature);
const sig = Buffer.from(sigLine, 'base64');

const publicKey = createPublicKey({
  key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'), key.subarray(10)]),
  format: 'der',
  type: 'spki',
});
const trusted = comment.replace(/^trusted comment: /, '');
const digest = createHash('blake2b512').update(readFileSync(setup)).digest();

if (sig.subarray(0, 2).toString() !== 'ED') throw new Error('assinatura não é pré-hash');
if (!sig.subarray(2, 10).equals(key.subarray(2, 10))) throw new Error('assinada com outra chave');
if (!verify(null, digest, publicKey, sig.subarray(10))) throw new Error('assinatura não confere');
if (!verify(null, Buffer.concat([sig.subarray(10), Buffer.from(trusted)]), publicKey, Buffer.from(globalLine, 'base64')))
  throw new Error('comentário confiável não confere');
if (!trusted.split('\t').includes(`version:${version}`)) throw new Error(`comentário sem version:${version}: ${trusted}`);

// O app portátil antigo troca o próprio .exe pelo arquivo baixado e o abre:
// recebendo o instalador, ele cai no mesmo caminho de quem instalou.
const entry = { signature, url: `${REPO}/releases/download/v${version}/${basename(setup)}` };
const manifest = {
  version,
  notes: `Mudae Crop ${version} - veja as notas no GitHub`,
  pub_date: new Date().toISOString(),
  platforms: { 'windows-x86_64': entry, 'windows-x86_64-portable': entry },
};
writeFileSync(out, `${JSON.stringify(manifest, null, 2)}\n`);
console.log(`ok assinatura e versão ${version}; manifesto em ${out}`);
