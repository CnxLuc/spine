#!/usr/bin/env node
import { createInterface } from 'node:readline';
import { localLibrary } from '../tools/spine-config.mjs';
import { failure, rpc, serialize } from '../share/lib/mcp.js';

for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  if (!line.trim()) continue;
  try {
    const result = await rpc(line, localLibrary);
    if (result) process.stdout.write(serialize(result) + '\n');
  } catch {
    process.stdout.write(serialize(failure(null, -32603, 'Request failed.')) + '\n');
  }
}
