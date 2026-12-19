import { randomUUID } from 'node:crypto';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { lstat, mkdir, readFile, readdir, rename, writeFile } from 'node:fs/promises';
import { SHARE_SERVER } from '../src/shares.js';
import { connect } from '../src/shared/sync-transport.js';
import { IntakeError } from '../share/lib/intake-blocks.js';

const folder = join(homedir(), '.config/spine');
const file = join(folder, 'sync.json');
const aside = join(homedir(), 'Library/Application Support/Aside/Default/Local Extension Settings/hbaekihlobpbmhciebgibgeljinadcib');

function config(server, code) {
  const url = URL.parse(server || SHARE_SERVER);
  if (!url || url.username || url.password || url.pathname !== '/' || url.search || url.hash ||
      !(url.protocol === 'https:' || (url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname)))) {
    throw new IntakeError('Use an HTTPS sync server origin.');
  }
  if (typeof code !== 'string' || !/^spine1\.[\w-]{43}\.[\w-]{43}$/.test(code.trim())) {
    throw new IntakeError('Invalid pairing code.');
  }
  return { server: url.origin, code: code.trim() };
}

export async function localLibrary() {
  let saved = {};
  if (!process.env.SPINE_SYNC_CODE) {
    try {
      const stat = await lstat(file);
      if (!stat.isFile() || (stat.mode & 0o077)) throw new Error();
      saved = JSON.parse(await readFile(file, 'utf8'));
    } catch {
      throw new IntakeError('Run spine-intake setup first and keep sync.json private (0600).');
    }
  }
  const { server, code } = config(process.env.SPINE_SYNC_SERVER ?? saved.server, process.env.SPINE_SYNC_CODE ?? saved.code);
  return connect(server, code);
}

// Read only the active LevelDB write log, without opening or locking Aside's
// database. Reassemble fragmented 32 KiB records and respect key deletions.
// If the key has already been compacted into a table, use stdin instead.
function* batches(log) {
  let parts;
  for (let i = 0; i < log.length;) {
    const remaining = 32768 - i % 32768;
    if (remaining < 7) { i += remaining; continue; }
    const size = log.readUInt16LE(i + 4);
    const type = log.readUInt8(i + 6);
    const end = i + 7 + size;
    if (end > log.length || size + 7 > remaining || type < 1 || type > 4) throw new Error();
    let crc = -1;
    for (let j = i + 6; j < end; j++) {
      crc ^= log[j];
      for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ ((crc & 1) ? 0x82f63b78 : 0);
    }
    const masked = (((~crc >>> 15) | (~crc << 17)) + 0xa282ead8) >>> 0;
    if (masked !== log.readUInt32LE(i)) throw new Error();
    if (type <= 2) parts = [];
    parts.push(log.subarray(i + 7, end));
    if (type === 1 || type === 4) {
      yield Buffer.concat(parts);
      parts = null;
    }
    i = end;
  }
  if (parts) throw new Error();
}

async function fromAside() {
  try {
    const logs = (await readdir(aside)).filter(f => /^\d+\.log$/.test(f)).sort((a, b) => parseInt(b) - parseInt(a));
    let saved;
    for (const batch of batches(await readFile(join(aside, logs[0])))) {
      let pos = 12;
      function field() {
        let size = 0;
        for (let shift = 0; shift <= 28; shift += 7) {
          const byte = batch.readUInt8(pos++);
          size += (byte & 127) * 2 ** shift;
          if (byte < 128) {
            pos += size;
            if (pos > batch.length) throw new Error();
            return batch.subarray(pos - size, pos);
          }
        }
        throw new Error();
      }
      const count = batch.readUInt32LE(8);
      for (let n = 0; n < count; n++) {
        const type = batch.readUInt8(pos++);
        if (type > 1) throw new Error();
        const key = field().toString();
        const value = type ? field() : null;
        if (key === 'librarySync') saved = value;
      }
      if (pos !== batch.length) throw new Error();
    }
    const { server, code } = JSON.parse(saved.toString());
    return config(server, code);
  } catch {
    throw new IntakeError('No current pairing found in the Aside log. Use setup --code-stdin.');
  }
}

export async function setup(input) {
  const saved = input === undefined ? await fromAside() : config(process.env.SPINE_SYNC_SERVER, input);
  await connect(saved.server, saved.code);
  await mkdir(folder, { recursive: true, mode: 0o700 });
  if (!(await lstat(folder)).isDirectory()) throw new IntakeError('Use a private configuration directory.');
  const temporary = join(folder, randomUUID() + '.tmp');
  await writeFile(temporary, JSON.stringify(saved) + '\n', { mode: 0o600, flag: 'wx' });
  await rename(temporary, file);
}
