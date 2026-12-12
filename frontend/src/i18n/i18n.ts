// EN and FR. A missing key throws, so untranslated text is caught immediately.

import { en } from "./en.ts";
import { fr } from "./fr.ts";
import { getState } from "../state/store.ts";

export type Dictionary = Record<string, string>;
const dictionaries: Record<string, Dictionary> = { en, fr };

export function t(key: string, vars: Record<string, string | number | bigint> = {}): string {
  const dict = dictionaries[getState().locale];
  if (!dict) throw new Error(`Unknown locale ${getState().locale}`);
  const text = dict[key];
  if (text === undefined) throw new Error(`Missing ${getState().locale} translation: ${key}`);
  return text.replace(/\{(\w+)\}/g, (_, name: string) => {
    if (!(name in vars)) throw new Error(`Missing variable ${name} for ${key}`);
    return String(vars[name]);
  });
}

export function hasKey(key: string): boolean {
  return key in dictionaries[getState().locale]!;
}

export const dictionaryKeys = { en: Object.keys(en), fr: Object.keys(fr) };
