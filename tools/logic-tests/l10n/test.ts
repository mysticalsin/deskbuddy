// Checks leanring-buddy/Localizable.xcstrings: valid JSON, every key has all 18
// translations, no empty values, and the format specifiers of each translation
// match the English key (as a multiset, positional indexes ignored).
import { test, expect } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const LANGUAGES = [
  "ar", "de", "es", "fr", "hi", "id", "it", "ja", "ko",
  "nl", "pl", "pt-BR", "ru", "sv", "th", "tr", "uk", "zh-Hans",
];
const CATALOG_PATH = join(import.meta.dir, "../../../leanring-buddy/Localizable.xcstrings");
const SPECIFIER = /%(?:\d+\$)?(?:(?:ll|l|h|hh|q|z|t|j)?[dDuUxXoO]|[@fFeEgGaAcCsSp])|%%/g;

function specifiers(text: string): string[] {
  return (text.match(SPECIFIER) ?? []).map((s) => s.replace(/\d+\$/, "")).sort();
}

const catalog = JSON.parse(readFileSync(CATALOG_PATH, "utf8"));
const entries: [string, any][] = Object.entries(catalog.strings ?? {});

test("catalog header", () => {
  expect(catalog.sourceLanguage).toBe("en");
  expect(catalog.version).toBe("1.0");
  expect(entries.length).toBeGreaterThan(0);
});

test("every key has all 18 translations", () => {
  const problems: string[] = [];
  for (const [key, entry] of entries) {
    const have = Object.keys(entry.localizations ?? {});
    for (const lang of LANGUAGES) if (!have.includes(lang)) problems.push(`${lang} missing: ${key}`);
    for (const lang of have) if (!LANGUAGES.includes(lang)) problems.push(`unexpected ${lang}: ${key}`);
  }
  expect(problems).toEqual([]);
});

test("no empty values and every state is translated", () => {
  const problems: string[] = [];
  for (const [key, entry] of entries) {
    for (const [lang, loc] of Object.entries<any>(entry.localizations ?? {})) {
      const unit = loc.stringUnit;
      if (!unit || typeof unit.value !== "string" || unit.value.trim() === "") problems.push(`${lang} empty: ${key}`);
      else if (unit.state !== "translated") problems.push(`${lang} state ${unit.state}: ${key}`);
    }
  }
  expect(problems).toEqual([]);
});

test("format specifiers match the source key", () => {
  const problems: string[] = [];
  for (const [key, entry] of entries) {
    const expected = specifiers(key);
    for (const [lang, loc] of Object.entries<any>(entry.localizations ?? {})) {
      const actual = specifiers(loc.stringUnit?.value ?? "");
      if (JSON.stringify(actual) !== JSON.stringify(expected)) {
        problems.push(`${lang} has [${actual}] want [${expected}]: ${key}`);
      }
    }
  }
  expect(problems).toEqual([]);
});
