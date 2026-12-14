// İstek sınırlama yapı taşları — elle ilerletilen saatle, gerçek bekleme yok.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { KeyedWindowQuota, SlidingWindowCounter, TokenBucket } from '../../src/network/rateLimiter.js';

describe('TokenBucket', () => {
  test('kapasite kadar patlama, sonra saniyede refill kadar', () => {
    const bucket = new TokenBucket(20, 20, 0);
    let allowed = 0;
    for (let i = 0; i < 30; i++) if (bucket.tryTake(0)) allowed++;
    assert.equal(allowed, 20);
    assert.equal(bucket.tryTake(49), false, '49 ms: 0,98 jeton');
    assert.equal(bucket.tryTake(50), true, '50 ms: 1 jeton');
    allowed = 0;
    for (let i = 0; i < 30; i++) if (bucket.tryTake(10_000)) allowed++;
    assert.equal(allowed, 20, 'kapasiteyi aşacak kadar birikmez');
  });

  test('saatin geri gitmesi jeton üretmez', () => {
    const bucket = new TokenBucket(2, 1, 1000);
    assert.ok(bucket.tryTake(1000) && bucket.tryTake(1000));
    assert.equal(bucket.tryTake(0), false);
    assert.equal(bucket.tryTake(1000), false);
    assert.equal(bucket.tryTake(2000), true);
  });
});

describe('SlidingWindowCounter', () => {
  test('pencerede en fazla limit kadar; pencere kaydıkça yeniden izin', () => {
    const counter = new SlidingWindowCounter(5, 10_000);
    for (let i = 0; i < 5; i++) assert.equal(counter.tryRecord(i * 1000), true);
    assert.equal(counter.tryRecord(9_999), false);
    assert.equal(counter.tryRecord(10_000), true, 'ilk kayıt (0) pencereden çıktı');
    assert.equal(counter.tryRecord(10_500), false);
  });
});

describe('KeyedWindowQuota (IP kotası)', () => {
  test('anahtar başına sabit pencere; başka anahtar etkilenmez; süre dolunca sıfırlanır', () => {
    const quota = new KeyedWindowQuota(3, 60_000, 100);
    for (let i = 0; i < 3; i++) assert.equal(quota.tryConsume('10.0.0.1', i), true);
    assert.equal(quota.tryConsume('10.0.0.1', 10), false);
    assert.equal(quota.tryConsume('10.0.0.2', 10), true);
    assert.equal(quota.tryConsume('10.0.0.1', 59_999), false);
    assert.equal(quota.tryConsume('10.0.0.1', 60_000), true);
  });

  test('süresi dolan kayıtlar temizlenir; kayıt sayısı sınırı aşmaz', () => {
    const quota = new KeyedWindowQuota(1, 1000, 50);
    for (let i = 0; i < 500; i++) quota.tryConsume(`ip-${i}`, i);
    const sizeBefore = quota.size;
    assert.equal(sizeBefore, 50, 'sınırda en eski kayıtlar atılır');
    assert.equal(quota.sweep(1_000), 0, 'henüz süresi dolan yok');
    assert.equal(quota.sweep(100_000), sizeBefore, 'süresi dolan tüm kayıtlar silinir');
    assert.equal(quota.size, 0);
  });

  test('sınırda önce süresi dolanlar silinir, gerekirse en eski kayıt atılır', () => {
    const quota = new KeyedWindowQuota(1, 1000, 3);
    quota.tryConsume('a', 0);
    quota.tryConsume('b', 500);
    quota.tryConsume('c', 900);
    assert.equal(quota.size, 3);
    quota.tryConsume('d', 1200); // 'a' süresi doldu (1000) -> temizlenir
    assert.equal(quota.size, 3);
    assert.equal(quota.tryConsume('b', 1300), false, "'b' hâlâ kayıtlı ve kotası dolu");
    quota.tryConsume('e', 1300); // süresi dolan yok -> en eski ('b') atılır
    assert.equal(quota.size, 3);
    assert.equal(quota.tryConsume('b', 1300), true, "'b' atıldığı için yeniden başlar");
  });
});
