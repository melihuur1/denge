// İstemci adresi çözümleme ve IP kanonikleştirme — Aşama 6.1 (saf fonksiyonlar).

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { isUnspecifiedIp, normalizeIp, resolveClientAddress } from '../../src/network/clientAddress.js';

describe('normalizeIp', () => {
  test('IPv4 olduğu gibi; IPv6 küçük harf ve RFC 5952 sıkıştırması', () => {
    const cases: ReadonlyArray<[string, string]> = [
      ['203.0.113.7', '203.0.113.7'],
      ['0.0.0.0', '0.0.0.0'],
      ['::1', '::1'],
      ['0:0:0:0:0:0:0:1', '::1'],
      ['::', '::'],
      ['2001:DB8::1', '2001:db8::1'],
      ['2001:0db8:0000:0000:0000:0000:0000:0001', '2001:db8::1'],
      ['2001:db8::0:1', '2001:db8::1'],
      ['2001:db8:0:0:1:0:0:1', '2001:db8::1:0:0:1'], // eşit uzunlukta ilk dizi
      ['2001:0:0:1:0:0:0:1', '2001:0:0:1::1'], // en uzun dizi
      ['2001:db8:0:1:1:1:1:1', '2001:db8:0:1:1:1:1:1'], // tek sıfır grubu sıkıştırılmaz
      ['fe80::', 'fe80::'],
      ['1::', '1::'],
    ];
    for (const [input, expected] of cases) assert.equal(normalizeIp(input), expected, input);
  });

  test('IPv4-mapped IPv6 her yazımda IPv4 olur; diğer gömülü biçimler IPv6 kalır', () => {
    for (const input of ['::ffff:192.0.2.1', '::FFFF:192.0.2.1', '::ffff:c000:201', '0:0:0:0:0:ffff:192.0.2.1', '0000:0000:0000:0000:0000:ffff:c000:0201']) {
      assert.equal(normalizeIp(input), '192.0.2.1', input);
    }
    assert.equal(normalizeIp('::ffff:127.0.0.1'), '127.0.0.1');
    assert.equal(normalizeIp('::192.0.2.1'), '::c000:201'); // IPv4-compatible (eski), mapped değil
    assert.equal(normalizeIp('64:ff9b::192.0.2.1'), '64:ff9b::c000:201'); // NAT64 öneki
    assert.equal(normalizeIp('::ffff:0:192.0.2.1'), '::ffff:0:c000:201'); // SIIT, mapped değil
  });

  test('tek bir IP olmayan her şey reddedilir', () => {
    for (const input of [
      '', ' 203.0.113.7', '203.0.113.7 ', '203.0.113.7:8080', '[2001:db8::1]', '[::1]:443',
      'fe80::1%eth0', 'fe80::1%25eth0', '10.0.0.0/8', '2001:db8::/32', 'localhost', 'unknown',
      '203.0.113.7, 198.51.100.1', '203.0.113.7 198.51.100.1', '01.2.3.4', '256.1.1.1', '1.2.3',
      '1:2:3:4:5:6:7:8:9', '1::2::3', '::ffff:1.2.3.4.5', '12345::1', 'g::1',
      'ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.2555',
    ]) {
      assert.equal(normalizeIp(input), null, JSON.stringify(input));
    }
  });

  test('belirsiz adresler', () => {
    assert.equal(isUnspecifiedIp('0.0.0.0'), true);
    assert.equal(isUnspecifiedIp('::'), true);
    assert.equal(isUnspecifiedIp('127.0.0.1'), false);
  });
});

describe('resolveClientAddress', () => {
  const none = new Set<string>();
  const proxy = new Set(['10.0.0.2']);

  test('varsayılan (güvenilen vekil yok): başlık ne olursa olsun soket adresi', () => {
    for (const header of [undefined, ['203.0.113.9'], ['bozuk'], ['1.1.1.1', '2.2.2.2'], ['1.1.1.1, 2.2.2.2']]) {
      assert.deepEqual(resolveClientAddress('10.0.0.2', header, none), { ok: true, ip: '10.0.0.2', source: 'socket' });
    }
    // Çift yığınlı soketin IPv4 istemci biçimi kanonikleşir; başka istemcilerle birleşmez.
    assert.deepEqual(resolveClientAddress('::ffff:10.0.0.2', ['203.0.113.9'], none), { ok: true, ip: '10.0.0.2', source: 'socket' });
    assert.deepEqual(resolveClientAddress('2001:DB8::5', undefined, none), { ok: true, ip: '2001:db8::5', source: 'socket' });
    assert.deepEqual(resolveClientAddress(undefined, ['203.0.113.9'], proxy), { ok: true, ip: 'unknown', source: 'socket' });
  });

  test('güvenilmeyen kaynak: X-Real-IP yok sayılır', () => {
    assert.deepEqual(resolveClientAddress('10.0.0.3', ['203.0.113.9'], proxy), { ok: true, ip: '10.0.0.3', source: 'socket' });
  });

  test('güvenilen vekil: geçerli tek X-Real-IP kanonik anahtar olur', () => {
    assert.deepEqual(resolveClientAddress('10.0.0.2', ['203.0.113.9'], proxy), { ok: true, ip: '203.0.113.9', source: 'header' });
    assert.deepEqual(resolveClientAddress('10.0.0.2', [' 203.0.113.9 '], proxy), { ok: true, ip: '203.0.113.9', source: 'header' });
    assert.deepEqual(resolveClientAddress('10.0.0.2', ['::ffff:203.0.113.9'], proxy), { ok: true, ip: '203.0.113.9', source: 'header' });
    assert.deepEqual(resolveClientAddress('10.0.0.2', ['2001:DB8:0:0::7'], proxy), { ok: true, ip: '2001:db8::7', source: 'header' });
    // Vekil çift yığınlı soketten (::ffff:10.0.0.2) gelse de IPv4 listesiyle eşleşir.
    assert.deepEqual(resolveClientAddress('::ffff:10.0.0.2', ['203.0.113.9'], proxy), { ok: true, ip: '203.0.113.9', source: 'header' });
    // IPv6 vekil.
    assert.deepEqual(resolveClientAddress('::1', ['203.0.113.9'], new Set(['::1'])), { ok: true, ip: '203.0.113.9', source: 'header' });
  });

  test('güvenilen vekil başlık göndermedi: vekilin kendi adresi', () => {
    assert.deepEqual(resolveClientAddress('10.0.0.2', undefined, proxy), { ok: true, ip: '10.0.0.2', source: 'proxy' });
    assert.deepEqual(resolveClientAddress('10.0.0.2', [], proxy), { ok: true, ip: '10.0.0.2', source: 'proxy' });
  });

  test('güvenilen vekilden birden fazla adres: reddedilir', () => {
    for (const header of [['203.0.113.9', '198.51.100.1'], ['203.0.113.9', '203.0.113.9'], ['203.0.113.9, 198.51.100.1'], ['203.0.113.9,'], [',203.0.113.9']]) {
      assert.deepEqual(resolveClientAddress('10.0.0.2', header, proxy), { ok: false, reason: 'multiple' }, JSON.stringify(header));
    }
  });

  test('güvenilen vekilden bozuk değer: reddedilir', () => {
    for (const value of ['', '   ', 'unknown', '203.0.113.9:5000', '[2001:db8::1]', 'fe80::1%eth0', '0.0.0.0', '::', '::ffff:0.0.0.0', '203.0.113.9 198.51.100.1', '203.0.113.0/24']) {
      assert.deepEqual(resolveClientAddress('10.0.0.2', [value], proxy), { ok: false, reason: 'malformed' }, JSON.stringify(value));
    }
  });
});
