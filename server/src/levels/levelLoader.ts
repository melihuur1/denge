// JSON bölüm dosyalarının yüklenmesi ve doğrulanması.
//
// JSON içeriği güvenilmeyen veridir: `unknown` olarak alınır ve çalışma
// zamanında doğrulanır; tip dönüşümüyle doğrudan LevelDefinition sayılmaz.
// - Bu dosya yalnızca üst düzey alanları (şema sürümü, kimlik, metinler,
//   zorluk, alan boyutu) ve beklenmeyen/eksik alanları denetler.
// - Spawn, duvar, delik ve hedef geometrisi, mevcut doğrulayıcıları yeniden
//   kullanmak için gerçek bir GameRound oluşturularak doğrulanır.

import { existsSync, readFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { GameRound } from '../game/gameRound.js';
import type { RoundGeometry } from '../game/types.js';
import { DEFAULT_BALL_PHYSICS_CONFIG } from '../physics/ballSimulation.js';
import { DIFFICULTIES, LEVEL_SCHEMA_VERSION, type Difficulty, type LevelDefinition } from './types.js';

export const LEVEL_ID_PATTERN = /^level-\d{2}$/;
const MAX_NAME_LENGTH = 60;
const MAX_DESCRIPTION_LENGTH = 300;

const LEVEL_KEYS = ['schemaVersion', 'id', 'name', 'description', 'difficulty', 'fieldSize', 'spawn', 'walls', 'holes', 'goal'];
const SPAWN_KEYS = ['x', 'y'];
const WALL_KEYS = ['x', 'y', 'width', 'height'];
const CIRCLE_KEYS = ['x', 'y', 'radius'];

/** Bölüm doğrulama hatası: kaynak (dosya adı ve/veya kimlik) ve sorunlu alan bilgisini taşır. */
export class LevelValidationError extends Error {
  readonly source: string;
  readonly field: string;

  constructor(source: string, field: string, detail: string, options?: ErrorOptions) {
    super(`${source}: ${field}: ${detail}`, options);
    this.name = 'LevelValidationError';
    this.source = source;
    this.field = field;
  }
}

/** JSON metnini ayrıştırır ve doğrular. */
export function parseLevelJson(text: string, source: string): LevelDefinition {
  let data: unknown;
  try {
    data = JSON.parse(text);
  } catch (error) {
    throw new LevelValidationError(source, 'json', `geçerli JSON değil (${(error as Error).message})`, { cause: error });
  }
  return parseLevel(data, source);
}

/** Ayrıştırılmış ama güvenilmeyen veriyi doğrular; derinlemesine dondurulmuş bölüm döndürür. */
export function parseLevel(data: unknown, source: string): LevelDefinition {
  let label = source;
  const fail = (field: string, detail: string, cause?: unknown): LevelValidationError =>
    new LevelValidationError(label, field, detail, cause === undefined ? undefined : { cause });

  if (!isPlainObject(data)) throw fail('(kök)', `bir JSON nesnesi olmalı: ${describe(data)}`);
  rejectUnexpectedKeys(data, LEVEL_KEYS, '(kök)', fail);
  for (const key of LEVEL_KEYS) {
    if (!Object.hasOwn(data, key)) throw fail(key, 'eksik alan');
  }

  if (data['schemaVersion'] !== LEVEL_SCHEMA_VERSION) {
    throw fail('schemaVersion', `desteklenmeyen şema sürümü ${describe(data['schemaVersion'])}; beklenen ${LEVEL_SCHEMA_VERSION}`);
  }
  const id = data['id'];
  if (typeof id !== 'string' || !LEVEL_ID_PATTERN.test(id)) {
    throw fail('id', `"level-NN" biçiminde olmalı: ${describe(id)}`);
  }
  label = source === id ? id : `${source} [${id}]`;

  const name = readText(data['name'], 'name', MAX_NAME_LENGTH, fail);
  const description = readText(data['description'], 'description', MAX_DESCRIPTION_LENGTH, fail);

  const difficulty = data['difficulty'];
  if (!isDifficulty(difficulty)) {
    throw fail('difficulty', `${DIFFICULTIES.join(' | ')} olmalı: ${describe(difficulty)}`);
  }
  const expectedFieldSize = DEFAULT_BALL_PHYSICS_CONFIG.fieldSize;
  if (data['fieldSize'] !== expectedFieldSize) {
    throw fail('fieldSize', `${expectedFieldSize} olmalı (fizik çekirdeğinin alanı): ${describe(data['fieldSize'])}`);
  }

  // İç içe nesnelerde beklenmeyen alanlar (eksik/yanlış tipli değerleri geometri doğrulayıcıları yakalar).
  const spawn = data['spawn'];
  if (isPlainObject(spawn)) rejectUnexpectedKeys(spawn, SPAWN_KEYS, 'spawn', fail);
  else throw fail('spawn', `bir nesne olmalı: ${describe(spawn)}`);
  const walls = data['walls'];
  const holes = data['holes'];
  const goal = data['goal'];
  checkElements(walls, WALL_KEYS, 'walls', fail);
  checkElements(holes, CIRCLE_KEYS, 'holes', fail);
  if (isPlainObject(goal)) rejectUnexpectedKeys(goal, CIRCLE_KEYS, 'goal', fail);

  let round: GameRound;
  try {
    // Henüz doğrulanmamış değerler; GameRound (ve içindeki BallSimulation) bunları
    // çalışma zamanında doğrular ve yalnızca doğrulanmış, dondurulmuş kopyaları saklar.
    const untrusted = { walls, holes, goal, spawn } as unknown as RoundGeometry;
    round = new GameRound(untrusted);
  } catch (error) {
    throw fail('geometri', (error as Error).message, error);
  }

  return Object.freeze({
    schemaVersion: LEVEL_SCHEMA_VERSION,
    id,
    name,
    description,
    difficulty,
    fieldSize: expectedFieldSize,
    spawn: round.spawn,
    walls: round.walls,
    holes: round.holes,
    goal: round.goal,
  });
}

/** Bir bölüm dosyasını okur ve doğrular. Kimlik dosya adıyla (uzantısız) aynı olmalıdır. */
export function loadLevelFile(filePath: string): LevelDefinition {
  const fileName = basename(filePath);
  let text: string;
  try {
    text = readFileSync(filePath, 'utf8');
  } catch (error) {
    throw new LevelValidationError(fileName, 'dosya', `okunamadı (${(error as Error).message})`, { cause: error });
  }
  const level = parseLevelJson(text, fileName);
  const expectedId = fileName.replace(/\.json$/i, '');
  if (level.id !== expectedId) {
    throw new LevelValidationError(fileName, 'id', `dosya adıyla uyuşmuyor: "${level.id}" (beklenen "${expectedId}")`);
  }
  return level;
}

/**
 * Sunucu paketinin kök dizini (package.json adı "denge-server").
 * Modül konumundan yukarı doğru aranır; çalışma dizininden ve kaynak/derlenmiş
 * (src/ veya dist/src/) konumdan bağımsızdır.
 */
export function serverRoot(): string {
  let dir = dirname(fileURLToPath(import.meta.url));
  for (let depth = 0; depth < 8; depth++) {
    const candidate = join(dir, 'package.json');
    if (existsSync(candidate)) {
      const pkg: unknown = JSON.parse(readFileSync(candidate, 'utf8'));
      if (isPlainObject(pkg) && pkg['name'] === 'denge-server') return dir;
    }
    const parent = dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  throw new Error('denge-server paket kökü bulunamadı');
}

/** Yerleşik bölüm dosyalarının dizini: <sunucu kökü>/levels. */
export function levelsDirectory(): string {
  return join(serverRoot(), 'levels');
}

type Fail = (field: string, detail: string, cause?: unknown) => LevelValidationError;

function readText(value: unknown, field: string, maxLength: number, fail: Fail): string {
  if (typeof value !== 'string' || value.trim().length === 0) {
    throw fail(field, `boş olmayan bir metin olmalı: ${describe(value)}`);
  }
  if (value.length > maxLength) throw fail(field, `en fazla ${maxLength} karakter olmalı (${value.length})`);
  return value;
}

function checkElements(list: unknown, allowed: readonly string[], field: string, fail: Fail): void {
  if (!Array.isArray(list)) return; // tip hatasını geometri doğrulayıcısı açıklar
  list.forEach((element: unknown, i) => {
    if (isPlainObject(element)) rejectUnexpectedKeys(element, allowed, `${field}[${i}]`, fail);
  });
}

function rejectUnexpectedKeys(obj: Record<string, unknown>, allowed: readonly string[], field: string, fail: Fail): void {
  const unexpected = Object.keys(obj).filter((key) => !allowed.includes(key));
  if (unexpected.length > 0) throw fail(field, `beklenmeyen alan(lar): ${unexpected.join(', ')}`);
}

function isDifficulty(value: unknown): value is Difficulty {
  return typeof value === 'string' && (DIFFICULTIES as readonly string[]).includes(value);
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  const proto: unknown = Object.getPrototypeOf(value);
  return proto === Object.prototype || proto === null;
}

function describe(value: unknown): string {
  if (typeof value === 'string') return JSON.stringify(value);
  if (Array.isArray(value)) return 'dizi';
  return String(value);
}
