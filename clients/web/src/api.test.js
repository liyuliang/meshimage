import test from 'node:test';
import assert from 'node:assert/strict';
import { MeshImageClient, formatBytes } from './api.js';

test('MeshImageClient constructs correct media URLs and formats bytes', () => {
  const client = new MeshImageClient('http://127.0.0.1:8080/', 'jwt-token');
  assert.equal(client.mediaUrl(42, 'thumb_sm'), 'http://127.0.0.1:8080/media/v1/assets/42/thumb_sm');
  assert.equal(formatBytes(1536), '1.50 KB');
  assert.equal(formatBytes(0), '0 B');
});

test('MeshImageClient sends bearer token and parses JSON responses', async () => {
  let captured = null;
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, init) => {
    captured = { url, init };
    return new Response(JSON.stringify({ existing: ['abc'] }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  };
  try {
    const client = new MeshImageClient('http://127.0.0.1:8080', 'my-jwt');
    const res = await client.batchCheck(['abc', 'def']);
    assert.deepEqual(res.existing, ['abc']);
    assert.equal(captured.url, 'http://127.0.0.1:8080/app/v1/backup/batch-check');
    assert.equal(captured.init.headers.Authorization, 'Bearer my-jwt');
  } finally {
    globalThis.fetch = originalFetch;
  }
});
