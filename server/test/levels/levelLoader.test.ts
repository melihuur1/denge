// JSON bölüm yükleme, doğrulama ve katalog (Aşama 2.3).

import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, describe, test } from 'node:test';

import { BUILT_IN_LEVEL_IDS, LevelCatalog, createRound } from '../../src/levels/levelCatalog.js';
import {
  LevelValidationError,
  levelsDirectory,
  loadLevelFile,
  parseLevel,
  parseLevelJson,
} from '../../src/levels/levelLoader.js';
import type { LevelDefinition } from '../../src/levels/types.js';

type Json = Record<string, unknown>;

/** Gerçek bölüm dosyasının değiştirilebilir kopyası. */
function raw(id: string): Json {
  return JSON.parse(readFileSync(join(levelsDirectory(), `${id}.json`), 'utf8')) as Json;
}

function withChange(id: string, change: (level: Json) => void): Json {
  const level = raw(id);
  change(level);
  return level;
}

const at = (level: Json, key: string): Json => level[key] as Json;
const item = (level: Json, key: string, index: number): Json => (level[key] as Json[])[index] as Json;

const tempDirs: string[] = [];
after(() => {
  for (const dir of tempDirs) rmSync(dir, { recursive: true, force: true });
});
function tempFile(name: string, content: string): string {
  const dir = mkdtempSync(join(tmpdir(), 'denge-levels-'));
  tempDirs.push(dir);
  const path = join(dir, name);
  writeFileSync(path, content, 'utf8');
  return path;
}

describe('yerleşik bölümler', () => {
  const catalog = LevelCatalog.loadBuiltIn();

  test('üç JSON bölümü sabit sırayla ve beklenen özelliklerle yüklenir', () => {
    const levels = catalog.list();
    assert.deepEqual(levels.map((l) => l.id), ['level-01', 'level-02', 'level-03']);
    assert.deepEqual(BUILT_IN_LEVEL_IDS, ['level-01', 'level-02', 'level-03']);
    assert.deepEqual(levels.map((l) => l.difficulty), ['easy', 'medium', 'hard']);
    assert.deepEqual(levels.map((l) => l.holes.length), [0, 3, 5]);
    assert.deepEqual(levels.map((l) => l.walls.length), [3, 4, 7]);
    for (const level of levels) {
      assert.equal(level.schemaVersion, 1);
      assert.equal(level.fieldSize, 320);
      assert.ok(level.name.trim().length > 0 && level.description.trim().length > 0);
    }
  });

  test('yüklenen tanım dosyadaki veriyle birebir aynıdır (yükleyici veriyi değiştirmez)', () => {
    for (const level of catalog.list()) {
      assert.deepEqual(JSON.parse(JSON.stringify(level)), raw(level.id));
    }
  });

  test('çalışma dizininden bağımsız yüklenir', () => {
    const previous = process.cwd();
    try {
      process.chdir(tmpdir());
      const ids = LevelCatalog.loadBuiltIn().list().map((l) => l.id);
      assert.deepEqual(ids, ['level-01', 'level-02', 'level-03']);
    } finally {
      process.chdir(previous);
    }
  });
});

describe('hatalı JSON reddedilir (kaynak ve alan bilgisiyle)', () => {
  const cases: ReadonlyArray<[string, () => LevelDefinition, string, RegExp]> = [
    ['geçersiz JSON metni', () => parseLevelJson('{ "id": ', 'bozuk.json'), 'json', /bozuk\.json: json: geçerli JSON değil/],
    ['dizi kök', () => parseLevelJson('[]', 'dizi.json'), '(kök)', /bir JSON nesnesi olmalı/],
    ['eksik ad', () => parseLevel(withChange('level-01', (l) => delete l['name']), 'level-01.json'), 'name', /eksik alan/],
    ['eksik hedef', () => parseLevel(withChange('level-01', (l) => delete l['goal']), 'level-01.json'), 'goal', /eksik alan/],
    ['fizik parametresi eklenmesi', () => parseLevel(withChange('level-01', (l) => (l['maxSpeed'] = 999)), 'level-01.json'), '(kök)', /beklenmeyen alan\(lar\): maxSpeed/],
    ['top yarıçapı eklenmesi', () => parseLevel(withChange('level-01', (l) => (l['ballRadius'] = 4)), 'level-01.json'), '(kök)', /beklenmeyen alan\(lar\): ballRadius/],
    ['__proto__ anahtarı', () => parseLevelJson(JSON.stringify(raw('level-01')).replace('{', '{"__proto__":{"x":1},'), 'level-01.json'), '(kök)', /beklenmeyen alan\(lar\): __proto__/],
    ['duvarda beklenmeyen alan', () => parseLevel(withChange('level-01', (l) => (item(l, 'walls', 1)['color'] = 'red')), 'level-01.json'), 'walls[1]', /beklenmeyen alan\(lar\): color/],
    ['delikte beklenmeyen alan', () => parseLevel(withChange('level-02', (l) => (item(l, 'holes', 0)['depth'] = 3)), 'level-02.json'), 'holes[0]', /beklenmeyen alan\(lar\): depth/],
    ['spawn içinde beklenmeyen alan', () => parseLevel(withChange('level-01', (l) => (at(l, 'spawn')['z'] = 0)), 'level-01.json'), 'spawn', /beklenmeyen alan\(lar\): z/],
    ['hedefte beklenmeyen alan', () => parseLevel(withChange('level-01', (l) => (at(l, 'goal')['points'] = 10)), 'level-01.json'), 'goal', /beklenmeyen alan\(lar\): points/],
    ['bilinmeyen şema sürümü', () => parseLevel(withChange('level-01', (l) => (l['schemaVersion'] = 2)), 'level-01.json'), 'schemaVersion', /desteklenmeyen şema sürümü 2; beklenen 1/],
    ['metin şema sürümü', () => parseLevel(withChange('level-01', (l) => (l['schemaVersion'] = '1')), 'level-01.json'), 'schemaVersion', /desteklenmeyen şema sürümü "1"/],
    ['geçersiz kimlik', () => parseLevel(withChange('level-01', (l) => (l['id'] = 'level-1')), 'level-01.json'), 'id', /"level-NN" biçiminde/],
    ['sayı kimlik', () => parseLevel(withChange('level-01', (l) => (l['id'] = 1)), 'level-01.json'), 'id', /"level-NN" biçiminde/],
    ['boş ad', () => parseLevel(withChange('level-01', (l) => (l['name'] = '   ')), 'level-01.json'), 'name', /boş olmayan bir metin/],
    ['çok uzun açıklama', () => parseLevel(withChange('level-01', (l) => (l['description'] = 'a'.repeat(301))), 'level-01.json'), 'description', /en fazla 300 karakter/],
    ['geçersiz zorluk', () => parseLevel(withChange('level-01', (l) => (l['difficulty'] = 'extreme')), 'level-01.json'), 'difficulty', /easy \| medium \| hard/],
    ['farklı alan boyutu', () => parseLevel(withChange('level-01', (l) => (l['fieldSize'] = 400)), 'level-01.json'), 'fieldSize', /320 olmalı/],
    ['spawn null', () => parseLevel(withChange('level-01', (l) => (l['spawn'] = null)), 'level-01.json'), 'spawn', /bir nesne olmalı/],
    ['spawn alan dışında', () => parseLevel(withChange('level-01', (l) => (at(l, 'spawn')['x'] = 10)), 'level-01.json'), 'geometri', /spawn topu oyun alanının dışına taşıyor/],
    ['spawn sonsuz (1e999)', () => parseLevelJson(JSON.stringify(raw('level-01')).replace('"spawn":{"x":40', '"spawn":{"x":1e999'), 'level-01.json'), 'geometri', /spawn\.x sonlu olmalı: Infinity/],
    ['spawn NaN (ayrıştırılmış nesne)', () => parseLevel(withChange('level-01', (l) => (at(l, 'spawn')['y'] = Number.NaN)), 'level-01.json'), 'geometri', /spawn\.y sonlu olmalı/],
    ['spawn duvarla örtüşür', () => parseLevel(withChange('level-01', (l) => (at(l, 'spawn')['y'] = 60)), 'level-01.json'), 'geometri', /walls\[0\] topun başlangıç konumuyla örtüşüyor/],
    ['spawn hedefle örtüşür', () => parseLevel(withChange('level-01', (l) => (l['spawn'] = { x: 64, y: 290 })), 'level-01.json'), 'geometri', /goal topun başlangıç konumuyla örtüşüyor/],
    ['duvarlar dizi değil', () => parseLevel(withChange('level-01', (l) => (l['walls'] = {})), 'level-01.json'), 'geometri', /walls bir dizi olmalı/],
    ['duvar alan dışına taşar', () => parseLevel(withChange('level-01', (l) => (item(l, 'walls', 1)['width'] = 260)), 'level-01.json'), 'geometri', /walls\[1\] oyun alanının/],
    ['duvar koordinatı metin', () => parseLevel(withChange('level-01', (l) => (item(l, 'walls', 0)['y'] = '68')), 'level-01.json'), 'geometri', /walls\[0\]\.y bir sayı olmalı/],
    ['örtüşen duvarlar', () => parseLevel(withChange('level-01', (l) => (item(l, 'walls', 1)['y'] = 80)), 'level-01.json'), 'geometri', /walls\[1\] ve walls\[0\] örtüşüyor/],
    ['küçük delik', () => parseLevel(withChange('level-02', (l) => (item(l, 'holes', 1)['radius'] = 10)), 'level-02.json'), 'geometri', /holes\[1\]\.radius en az top yarıçapı/],
    ['duvarla örtüşen delik', () => parseLevel(withChange('level-02', (l) => (item(l, 'holes', 2)['x'] = 96)), 'level-02.json'), 'geometri', /holes\[2\] ve walls\[0\] örtüşüyor/],
    ['küçük hedef', () => parseLevel(withChange('level-01', (l) => (at(l, 'goal')['radius'] = 20)), 'level-01.json'), 'geometri', /goal\.radius en az 24/],
  ];

  for (const [name, load, field, message] of cases) {
    test(name, () => {
      assert.throws(load, (error: unknown) => {
        assert.ok(error instanceof LevelValidationError, String(error));
        assert.equal(error.field, field);
        assert.match(error.message, message);
        assert.ok(/\.json|level-\d\d/.test(error.source), `kaynak: ${error.source}`);
        return true;
      });
    });
  }

  test('hata mesajı bölüm kimliğini ve dosya adını birlikte gösterir', () => {
    assert.throws(
      () => parseLevel(withChange('level-02', (l) => (l['difficulty'] = 'x')), 'bolum.json'),
      /^LevelValidationError: bolum\.json \[level-02\]: difficulty:|bolum\.json \[level-02\]: difficulty:/,
    );
  });
});

describe('dosya ve katalog doğrulaması', () => {
  test('tekrarlanan bölüm kimlikleri reddedilir', () => {
    const level = loadLevelFile(join(levelsDirectory(), 'level-01.json'));
    assert.throws(() => LevelCatalog.fromLevels([level, level]), /level-01: id: tekrarlanan bölüm kimliği/);

    const text = readFileSync(join(levelsDirectory(), 'level-02.json'), 'utf8');
    const a = tempFile('level-02.json', text);
    const otherDir = mkdtempSync(join(tmpdir(), 'denge-levels-'));
    tempDirs.push(otherDir);
    mkdirSync(join(otherDir, 'kopya'));
    const b = join(otherDir, 'kopya', 'level-02.json');
    writeFileSync(b, text, 'utf8');
    assert.throws(() => LevelCatalog.loadFiles([a, b]), (error: unknown) => {
      assert.ok(error instanceof LevelValidationError);
      assert.match(error.message, /tekrarlanan bölüm kimliği/);
      return true;
    });
  });

  test('kimlik dosya adıyla uyuşmalıdır', () => {
    const path = tempFile('level-07.json', readFileSync(join(levelsDirectory(), 'level-01.json'), 'utf8'));
    assert.throws(() => loadLevelFile(path), /level-07\.json: id: dosya adıyla uyuşmuyor: "level-01"/);
  });

  test('bulunmayan dosya açıklayıcı hata verir', () => {
    assert.throws(() => loadLevelFile(join(tmpdir(), 'yok-level-99.json')), /yok-level-99\.json: dosya: okunamadı/);
  });

  test('katalog: kimliğe göre erişim, bilinmeyen kimlik ve bağımsız tur', () => {
    const catalog = LevelCatalog.loadBuiltIn();
    const [first, second] = catalog.list();
    assert.equal(catalog.get('level-02'), second);
    assert.equal(catalog.get('level-01'), first);
    for (const unknownId of ['level-99', '', 'LEVEL-01', 5, undefined, null, {}]) {
      assert.equal(catalog.get(unknownId), undefined);
    }
    assert.throws(() => catalog.createRound('level-99'), RangeError);

    const round = catalog.createRound('level-02');
    assert.ok(second);
    assert.deepEqual(round.getState(), {
      status: 'playing',
      ball: { x: second.spawn.x, y: second.spawn.y, vx: 0, vy: 0 },
      stepCount: 0,
      outcome: null,
    });
    assert.deepEqual(round.walls, second.walls);
    assert.deepEqual(round.holes, second.holes);
    assert.deepEqual(round.goal, second.goal);
  });

  test('aynı bölümden oluşturulan turlar birbirinin konumunu, hızını ve sonucunu etkilemez', () => {
    const catalog = LevelCatalog.loadBuiltIn();
    const a = catalog.createRound('level-02');
    const b = catalog.createRound('level-02');
    const c = createRound(catalog.get('level-02') as LevelDefinition);
    const initial = b.getState();
    for (let i = 0; i < 1000 && a.getState().status === 'playing'; i++) a.step({ x: 0.7, y: -0.7 });
    assert.equal(a.getState().status, 'lost');
    assert.deepEqual(b.getState(), initial);
    assert.deepEqual(c.getState(), initial);
    const aState = a.getState();
    for (let i = 0; i < 50; i++) b.step({ x: 0, y: -1 });
    c.reset();
    assert.deepEqual(a.getState(), aState);
    assert.notDeepEqual(b.getState(), initial);
    assert.deepEqual(c.getState(), initial);
  });
});

describe('değiştirilemezlik', () => {
  test('doğrulanmış bölümler derinlemesine dondurulmuştur', () => {
    const catalog = LevelCatalog.loadBuiltIn();
    const list = catalog.list();
    assert.ok(Object.isFrozen(list));
    assert.throws(() => (list as LevelDefinition[]).push(list[0] as LevelDefinition), TypeError);
    for (const level of list) {
      for (const obj of [level, level.spawn, level.walls, level.holes, level.goal, ...level.walls, ...level.holes]) {
        assert.ok(Object.isFrozen(obj), level.id);
      }
      assert.throws(() => {
        (level as { name: string }).name = 'değişti';
      }, TypeError);
      assert.throws(() => {
        (level.goal as { radius: number }).radius = 300;
      }, TypeError);
    }
  });

  test('ayrıştırılan ham nesne sonradan değişse de bölüm etkilenmez', () => {
    const data = raw('level-02');
    const level = parseLevel(data, 'level-02.json');
    const before = JSON.stringify(level);
    item(data, 'holes', 0)['radius'] = 100;
    at(data, 'spawn')['x'] = 300;
    (data['walls'] as Json[]).length = 0;
    data['name'] = 'değişti';
    assert.equal(JSON.stringify(level), before);
  });
});
