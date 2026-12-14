// Gelen istemci mesajlarının çalışma zamanı doğrulaması.
//
// Mesaj güvenilmeyen metindir: JSON.parse sonucu `unknown` olarak ele alınır.
// Zarf ve payload alanları tam olarak tanımlıdır; eksik, yanlış tipli veya
// beklenmeyen alanlar (ör. playerId, role, isHost, x, y, vx) reddedilir. Dönen
// mesaj, yalnızca bilinen alanlardan yeniden oluşturulmuş yeni bir nesnedir.
//
// Denetim sırası: INVALID_JSON → kök nesne → v (tip, ardından sürüm) →
// beklenmeyen zarf alanı → type → requestId → payload.

import {
  CLIENT_MESSAGE_TYPES,
  PROTOCOL_VERSION,
  type ClientMessage,
  type ClientMessageType,
  type NetworkErrorCode,
} from './protocol.js';
import { RESUME_TOKEN_PATTERN } from './reconnectRegistry.js';

export const REQUEST_ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
export const ROUND_ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
export const MAX_ROOM_CODE_FIELD_LENGTH = 16;
export const MAX_LEVEL_ID_FIELD_LENGTH = 32;

export type ValidationResult =
  | { readonly ok: true; readonly message: ClientMessage }
  | { readonly ok: false; readonly code: NetworkErrorCode; readonly message: string; readonly requestId?: string };

const ENVELOPE_KEYS: readonly string[] = ['v', 'type', 'requestId', 'payload'];

type FieldName = 'roomCode' | 'levelId' | 'ready' | 'roundId' | 'seq' | 'value' | 'resumeToken';

const PAYLOAD_FIELDS: Readonly<Record<ClientMessageType, { readonly required: readonly FieldName[]; readonly optional: readonly FieldName[] }>> = {
  create_room: { required: [], optional: ['levelId'] },
  join_room: { required: ['roomCode'], optional: [] },
  leave_room: { required: ['roomCode'], optional: [] },
  select_level: { required: ['roomCode', 'levelId'], optional: [] },
  list_levels: { required: [], optional: [] },
  set_ready: { required: ['roomCode', 'ready'], optional: [] },
  start_game: { required: ['roomCode'], optional: [] },
  input: { required: ['roomCode', 'roundId', 'seq', 'value'], optional: [] },
  return_to_lobby: { required: ['roomCode'], optional: [] },
  resume_room: { required: ['roomCode', 'resumeToken'], optional: [] },
};

const FIELD_RULES: Readonly<Record<FieldName, { readonly check: (value: unknown) => boolean; readonly message: string }>> = {
  roomCode: {
    check: (v) => typeof v === 'string' && v.length >= 1 && v.length <= MAX_ROOM_CODE_FIELD_LENGTH,
    message: `payload.roomCode 1–${MAX_ROOM_CODE_FIELD_LENGTH} karakterlik bir metin olmalı.`,
  },
  levelId: {
    check: (v) => typeof v === 'string' && v.length >= 1 && v.length <= MAX_LEVEL_ID_FIELD_LENGTH,
    message: `payload.levelId 1–${MAX_LEVEL_ID_FIELD_LENGTH} karakterlik bir metin olmalı.`,
  },
  ready: { check: (v) => typeof v === 'boolean', message: 'payload.ready true veya false olmalı.' },
  roundId: {
    check: (v) => typeof v === 'string' && ROUND_ID_PATTERN.test(v),
    message: 'payload.roundId 1–64 karakter olmalı ve yalnızca harf, rakam, _ veya - içermeli.',
  },
  seq: {
    check: (v) => typeof v === 'number' && Number.isSafeInteger(v) && v >= 0,
    message: 'payload.seq negatif olmayan güvenli bir tam sayı olmalı.',
  },
  value: {
    check: (v) => v === null || (typeof v === 'number' && Number.isFinite(v) && v >= -1 && v <= 1),
    message: 'payload.value −1 ile +1 arasında sonlu bir sayı veya null olmalı.',
  },
  // Hata mesajı token değerini YANSITMAZ.
  resumeToken: {
    check: (v) => typeof v === 'string' && RESUME_TOKEN_PATTERN.test(v),
    message: 'payload.resumeToken geçerli biçimde değil.',
  },
};

export function parseClientMessage(text: string): ValidationResult {
  let data: unknown;
  try {
    data = JSON.parse(text);
  } catch {
    return { ok: false, code: 'INVALID_JSON', message: 'Mesaj geçerli JSON değil.' };
  }
  if (!isPlainObject(data)) return { ok: false, code: 'INVALID_MESSAGE', message: 'Kök değer bir JSON nesnesi olmalı.' };

  const rawRequestId = data['requestId'];
  const requestId = typeof rawRequestId === 'string' && REQUEST_ID_PATTERN.test(rawRequestId) ? rawRequestId : undefined;
  const fail = (code: NetworkErrorCode, message: string): ValidationResult =>
    requestId === undefined ? { ok: false, code, message } : { ok: false, code, message, requestId };

  if (!Object.hasOwn(data, 'v')) return fail('INVALID_MESSAGE', 'v alanı eksik.');
  const v = data['v'];
  if (typeof v !== 'number' || !Number.isInteger(v)) return fail('INVALID_MESSAGE', 'v bir tam sayı olmalı.');
  if (v !== PROTOCOL_VERSION) return fail('UNSUPPORTED_VERSION', `Desteklenen protokol sürümü: ${PROTOCOL_VERSION}.`);

  const unexpected = Object.keys(data).filter((key) => !ENVELOPE_KEYS.includes(key));
  if (unexpected.length > 0) return fail('INVALID_MESSAGE', `Beklenmeyen alan: ${safeKeys(unexpected)}.`);

  const type = data['type'];
  if (typeof type !== 'string') return fail('INVALID_MESSAGE', 'type bir metin olmalı.');
  if (!isClientMessageType(type)) return fail('UNKNOWN_MESSAGE_TYPE', 'Bilinmeyen mesaj türü.');

  if (requestId === undefined) {
    return fail('INVALID_MESSAGE', 'requestId 1–64 karakter olmalı ve yalnızca harf, rakam, _ veya - içermeli.');
  }

  const payload = data['payload'];
  if (!isPlainObject(payload)) return fail('INVALID_MESSAGE', 'payload bir nesne olmalı.');
  const fields = PAYLOAD_FIELDS[type];
  const allowed: readonly string[] = [...fields.required, ...fields.optional];
  const extra = Object.keys(payload).filter((key) => !allowed.includes(key));
  if (extra.length > 0) return fail('INVALID_MESSAGE', `payload içinde beklenmeyen alan: ${safeKeys(extra)}.`);
  for (const key of fields.required) {
    if (!Object.hasOwn(payload, key)) return fail('INVALID_MESSAGE', `payload.${key} eksik.`);
  }
  for (const key of [...fields.required, ...fields.optional]) {
    if (Object.hasOwn(payload, key) && !FIELD_RULES[key].check(payload[key])) {
      return fail('INVALID_MESSAGE', FIELD_RULES[key].message);
    }
  }

  return { ok: true, message: build(type, requestId, payload) };
}

/** Yalnızca doğrulanmış alanlardan yeni mesaj nesnesi. */
function build(type: ClientMessageType, requestId: string, p: Record<string, unknown>): ClientMessage {
  const v = PROTOCOL_VERSION;
  const roomCode = p['roomCode'] as string;
  switch (type) {
    case 'create_room':
      return { v, type, requestId, payload: p['levelId'] === undefined ? {} : { levelId: p['levelId'] as string } };
    case 'join_room':
    case 'leave_room':
    case 'start_game':
    case 'return_to_lobby':
      return { v, type, requestId, payload: { roomCode } };
    case 'select_level':
      return { v, type, requestId, payload: { roomCode, levelId: p['levelId'] as string } };
    case 'list_levels':
      return { v, type, requestId, payload: {} };
    case 'set_ready':
      return { v, type, requestId, payload: { roomCode, ready: p['ready'] as boolean } };
    case 'resume_room':
      return { v, type, requestId, payload: { roomCode, resumeToken: p['resumeToken'] as string } };
    case 'input':
      return {
        v,
        type,
        requestId,
        payload: { roomCode, roundId: p['roundId'] as string, seq: p['seq'] as number, value: p['value'] as number | null },
      };
  }
}

function isClientMessageType(value: string): value is ClientMessageType {
  return (CLIENT_MESSAGE_TYPES as readonly string[]).includes(value);
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  const proto: unknown = Object.getPrototypeOf(value);
  return proto === Object.prototype || proto === null;
}

/** Yanıta yazılacak alan adlarını kısaltır (istemci girdisini sınırsız yansıtmamak için). */
function safeKeys(keys: readonly string[]): string {
  return keys
    .slice(0, 3)
    .map((k) => (k.length > 24 ? `${k.slice(0, 24)}…` : k))
    .join(', ');
}
