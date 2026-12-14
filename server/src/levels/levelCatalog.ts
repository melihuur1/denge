// Sabit sıralı bölüm kataloğu. Kilit, ilerleme veya kalıcı depolama yoktur.

import { join } from 'node:path';

import { GameRound } from '../game/gameRound.js';
import { LevelValidationError, levelsDirectory, loadLevelFile } from './levelLoader.js';
import type { LevelDefinition } from './types.js';

/** Yerleşik bölümler, oynanış sırasıyla. */
export const BUILT_IN_LEVEL_IDS: readonly string[] = Object.freeze(['level-01', 'level-02', 'level-03']);

export class LevelCatalog {
  readonly #levels: readonly LevelDefinition[];
  readonly #byId: ReadonlyMap<string, LevelDefinition>;

  private constructor(levels: readonly LevelDefinition[]) {
    const byId = new Map<string, LevelDefinition>();
    for (const level of levels) {
      if (byId.has(level.id)) {
        throw new LevelValidationError(level.id, 'id', 'tekrarlanan bölüm kimliği');
      }
      byId.set(level.id, level);
    }
    this.#levels = Object.freeze([...levels]);
    this.#byId = byId;
  }

  /** Doğrulanmış bölümlerden katalog; sıra korunur, tekrarlanan kimlik reddedilir. */
  static fromLevels(levels: readonly LevelDefinition[]): LevelCatalog {
    return new LevelCatalog(levels);
  }

  /** Verilen dosyaları sırayla yükler ve doğrular. */
  static loadFiles(paths: readonly string[]): LevelCatalog {
    return new LevelCatalog(paths.map((path) => loadLevelFile(path)));
  }

  /** Yerleşik üç bölümü `levels/` dizininden yükler. */
  static loadBuiltIn(directory: string = levelsDirectory()): LevelCatalog {
    return LevelCatalog.loadFiles(BUILT_IN_LEVEL_IDS.map((id) => join(directory, `${id}.json`)));
  }

  /** Tüm bölümler, katalog sırasıyla (dondurulmuş). */
  list(): readonly LevelDefinition[] {
    return this.#levels;
  }

  /** Kimliğe göre bölüm; bilinmeyen veya metin olmayan kimlikte `undefined`. */
  get(id: unknown): LevelDefinition | undefined {
    return typeof id === 'string' ? this.#byId.get(id) : undefined;
  }

  /** Seçilen bölümden yeni ve bağımsız bir oyun turu. Bilinmeyen kimlikte RangeError. */
  createRound(id: string): GameRound {
    const level = this.get(id);
    if (level === undefined) throw new RangeError(`Bilinmeyen bölüm kimliği: ${JSON.stringify(id)}`);
    return createRound(level);
  }
}

/** Bir bölüm tanımından yeni, bağımsız GameRound. */
export function createRound(level: LevelDefinition): GameRound {
  return new GameRound({ walls: level.walls, holes: level.holes, goal: level.goal, spawn: level.spawn });
}
