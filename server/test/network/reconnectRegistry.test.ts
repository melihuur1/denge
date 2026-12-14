// Resume token ve yeniden bağlanma süresi kaydı — Aşama 3.4A.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { RESUME_TOKEN_PATTERN, ReconnectRegistry } from '../../src/network/reconnectRegistry.js';

describe('ReconnectRegistry', () => {
  test('token 256 bit kriptografik rastgele, base64url (43 karakter) ve benzersiz', () => {
    const r = new ReconnectRegistry(30_000);
    const tokens = new Set<string>();
    for (let i = 0; i < 2000; i++) {
      const token = r.issue(`p${i}`, 'ABC234');
      assert.match(token, RESUME_TOKEN_PATTERN);
      assert.equal(Buffer.from(token, 'base64url').length, 32, '32 bayt = 256 bit');
      tokens.add(token);
    }
    assert.equal(tokens.size, 2000);
    assert.equal(r.tokenCount, 2000);
  });

  test('sorgu; yanlış ve biçimsiz token; yeniden üretim eskisini geçersiz kılar', () => {
    const r = new ReconnectRegistry(30_000);
    const first = r.issue('p1', 'ABC234');
    assert.deepEqual(r.lookup(first), { playerId: 'p1', roomCode: 'ABC234' });
    assert.equal(r.lookup('A'.repeat(43)), undefined);
    assert.equal(r.lookup('kısa'), undefined);
    assert.equal(r.lookup(`${first}x`), undefined);
    const second = r.issue('p1', 'ABC234');
    assert.notEqual(second, first);
    assert.equal(r.lookup(first), undefined, 'eski token iptal');
    assert.deepEqual(r.lookup(second), { playerId: 'p1', roomCode: 'ABC234' });
    assert.equal(r.tokenCount, 1, 'oyuncu başına tek geçerli token');
  });

  test('Aşama 3.4A.1: sorgu ve kopma/dönüş kaydı token’ı tüketmez; token yalnızca iptalle geçersiz olur', () => {
    const r = new ReconnectRegistry(30_000);
    const token = r.issue('p1', 'ABC234');
    for (let cycle = 0; cycle < 5; cycle++) {
      r.markDisconnected('p1', 'ABC234', 'Y', cycle * 1000);
      assert.equal(r.lookup(token)?.playerId, 'p1', `döngü ${cycle}`);
      assert.equal(r.clearDisconnected('p1'), true);
    }
    assert.equal(r.tokenCount, 1);
    r.revoke('p1');
    assert.equal(r.lookup(token), undefined);
    assert.equal(r.tokenCount, 0);
  });

  test('ham token saklanmaz: kayıt yalnızca özetten sorgulanır', () => {
    const fixed = 'Q'.repeat(43);
    const r = new ReconnectRegistry(30_000, () => fixed);
    r.issue('p1', 'ABC234');
    // Kayıt nesnesinin hiçbir numaralandırılabilir alanında veya serileştirmesinde ham token yok.
    assert.ok(!JSON.stringify(r).includes(fixed));
    assert.ok(!Object.values(r).some((v) => String(v).includes(fixed)));
    assert.equal(r.lookup(fixed)?.playerId, 'p1');
  });

  test('kopma süresi: son tarihten 1 ms önce geçerli, son tarihte dolmuş (monoton saat)', () => {
    const r = new ReconnectRegistry(30_000);
    r.markDisconnected('p1', 'ABC234', 'Y', 1000);
    assert.equal(r.remainingMs('p1', 1000), 30_000);
    assert.deepEqual(r.takeExpired(30_999), []);
    assert.ok(r.isDisconnected('p1'));
    const expired = r.takeExpired(31_000);
    assert.deepEqual(expired.map((e) => [e.playerId, e.role, e.since, e.deadline]), [['p1', 'Y', 1000, 31_000]]);
    assert.equal(r.isDisconnected('p1'), false);
    assert.deepEqual(r.takeExpired(99_999), []);
  });

  test('iptal: oyuncu ve oda bazında token ile kopma kayıtları silinir', () => {
    const r = new ReconnectRegistry(30_000);
    const a = r.issue('a', 'ROOM01');
    const b = r.issue('b', 'ROOM01');
    const c = r.issue('c', 'ROOM02');
    r.markDisconnected('b', 'ROOM01', 'Y', 0);
    r.revoke('a');
    assert.equal(r.lookup(a), undefined);
    assert.deepEqual(r.revokeRoom('ROOM01').sort(), ['b']);
    assert.equal(r.lookup(b), undefined);
    assert.equal(r.isDisconnected('b'), false);
    assert.equal(r.lookup(c)?.playerId, 'c', 'başka oda etkilenmez');
    assert.ok(r.clearDisconnected('x') === false);
  });
});
