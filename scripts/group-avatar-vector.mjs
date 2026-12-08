// MSGR-6.16-IOS: writes Tests/Fixtures/group-avatar-vector-v1.json, the cross-client group-avatar vector, with
// msgr-desktop's PRODUCTION code (dist/main/groups-codec.js groupAvatarKey / sealGroupAvatar / sealGroupState and
// dist/main/image-metadata.js sanitizeImage), so the bytes iOS pins are literally what desktop seals.
//
// Usage: node scripts/group-avatar-vector.mjs <msgr-desktop checkout, built> <output json>
// Every input is fixed (key, nonce, id, the sanitized Tests/Fixtures/gps-exif.jpg), so a re-run writes the same file.
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [desktop, output] = process.argv.slice(2);
if (!desktop || !output) {
  console.error('usage: node scripts/group-avatar-vector.mjs <msgr-desktop> <output.json>');
  process.exit(2);
}
const load = (name) => import(pathToFileURL(join(desktop, 'dist', 'main', name)).href);
const codec = await load('groups-codec.js');
const metadata = await load('image-metadata.js');

const here = new URL('..', import.meta.url).pathname;
const sanitized = metadata.sanitizeImage(readFileSync(join(here, 'Tests', 'Fixtures', 'gps-exif.jpg')));
if (!sanitized.ok) throw new Error('the source picture did not sanitize');
const jpeg = Buffer.from(sanitized.bytes);

const groupKey = Buffer.alloc(32, 0x66);
const attachmentId = '6a3f0c2e-91b4-4d7a-8e15-2f9c0b7d4e61';
const nonce = Buffer.alloc(12, 0x77);
const stateNonce = Buffer.alloc(12, 0x88);
const avatarKey = codec.groupAvatarKey(groupKey, attachmentId);
const blob = codec.sealGroupAvatar(groupKey, attachmentId, jpeg, nonce);
const state = { name: 'Tenants Union', description: 'Building updates and meeting notes', timerSeconds: 0 };
const withAvatar = codec.sealGroupState({ ...state, avatarAttachmentId: attachmentId }, groupKey, stateNonce);
const removed = codec.sealGroupState({ ...state, avatarAttachmentId: null }, groupKey, stateNonce);
if (!codec.openGroupAvatar(groupKey, attachmentId, blob).equals(jpeg)) throw new Error('desktop does not open its own blob');

const sha = (b) => createHash('sha256').update(b).digest('hex');
writeFileSync(output, `${JSON.stringify({
  producer: 'msgr-desktop src/main/groups-codec.ts (groupAvatarKey, sealGroupAvatar, sealGroupState)',
  groupKey: groupKey.toString('hex'),
  attachmentId,
  nonce: nonce.toString('hex'),
  avatarKey: avatarKey.toString('hex'),
  jpeg: jpeg.toString('base64'),
  jpegSha256: sha(jpeg),
  blob: blob.toString('base64'),
  blobSha256: sha(blob),
  stateWithAvatar: withAvatar.toString('base64'),
  stateRemoved: removed.toString('base64'),
}, null, 2)}\n`);
