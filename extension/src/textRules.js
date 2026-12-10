// Pure helpers: URL allowlist, turn-metadata normalisation, file and folder names.

import { LIMITS, DEFAULT_GROUP_TITLE } from './limits.js';

// Only plain web pages are usable: http(s), with no user name or password in
// the URL. Everything else (chrome:, file:, data:, extension pages…) is refused.
export function isAllowedWebURL(urlText) {
  if (typeof urlText !== 'string' || urlText.length === 0) return false;
  let parsedURL;
  try {
    parsedURL = new URL(urlText);
  } catch {
    return false;
  }
  if (parsedURL.protocol !== 'http:' && parsedURL.protocol !== 'https:') return false;
  if (parsedURL.username !== '' || parsedURL.password !== '') return false;
  return true;
}

export function collapseWhitespace(text) {
  return String(text).replace(/\s+/g, ' ').trim();
}

// Cuts by user-perceived characters (code points) so an emoji is never split,
// and ends with "…" when anything was removed. The result is at most maximumLength.
export function truncateWithEllipsis(text, maximumLength) {
  const characters = Array.from(text);
  if (characters.length <= maximumLength) return text;
  return characters.slice(0, maximumLength - 1).join('').trimEnd() + '…';
}

export function normalizeGroupTitle(rawGroupTitle) {
  if (typeof rawGroupTitle !== 'string') return DEFAULT_GROUP_TITLE;
  const collapsedTitle = collapseWhitespace(rawGroupTitle);
  if (collapsedTitle.length === 0) return DEFAULT_GROUP_TITLE;
  return truncateWithEllipsis(collapsedTitle, LIMITS.groupTitleMaximumChars);
}

// Returns undefined when there is nothing to say, so callers keep the last line.
export function normalizeSay(rawSay) {
  if (typeof rawSay !== 'string') return undefined;
  const collapsedSay = collapseWhitespace(rawSay);
  if (collapsedSay.length === 0) return undefined;
  return truncateWithEllipsis(collapsedSay, LIMITS.sayMaximumChars);
}

// Accepts only #rrggbb. Anything else returns undefined so the old colour stays.
export function normalizeCursorColor(rawCursorColor) {
  if (typeof rawCursorColor !== 'string') return undefined;
  if (!/^#[0-9a-fA-F]{6}$/.test(rawCursorColor)) return undefined;
  return rawCursorColor.toLowerCase();
}

// "owner/turn" → "owner". A task without a slash is its own owner.
export function ownerFromTaskIdentifier(taskIdentifier) {
  const lastSlashIndex = taskIdentifier.lastIndexOf('/');
  if (lastSlashIndex <= 0) return taskIdentifier;
  return taskIdentifier.slice(0, lastSlashIndex);
}

// Folder name for a job's downloads: ASCII letters/digits joined by "-".
export function slugifyForFolder(text) {
  const asciiText = String(text ?? '')
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase();
  const slug = asciiText.replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 48).replace(/-+$/g, '');
  return slug.length > 0 ? slug : 'task';
}

// A file name safe to hand to Chrome or a page: no path, no reserved
// characters, no leading dots, at most 120 characters.
export function sanitizeFileName(rawName) {
  const withoutPath = String(rawName ?? '').split(/[\\/]/).pop();
  const withoutReserved = withoutPath.replace(/[:*?"<>|\u0000-\u001f\u007f]/g, '_');
  const withoutLeadingDots = withoutReserved.replace(/^\.+/, '').trim();
  const shortened = Array.from(withoutLeadingDots).slice(0, LIMITS.fileNameMaximumChars).join('');
  return shortened.length > 0 ? shortened : 'file';
}

export function hostnameOfWebURL(urlText) {
  if (!isAllowedWebURL(urlText)) return null;
  return new URL(urlText).hostname;
}

// True when candidateURL is "the same page" as wantedURL: same origin and path,
// the same hash when one was asked for, and every wanted query pair present.
export function urlKeepsEveryPartOf(candidateURL, wantedURL) {
  let candidate;
  let wanted;
  try {
    candidate = new URL(candidateURL);
    wanted = new URL(wantedURL);
  } catch {
    return false;
  }
  if (candidate.origin !== wanted.origin) return false;
  if (candidate.pathname !== wanted.pathname) return false;
  if (wanted.hash !== '' && candidate.hash !== wanted.hash) return false;
  for (const [queryName, queryValue] of wanted.searchParams) {
    if (!candidate.searchParams.getAll(queryName).includes(queryValue)) return false;
  }
  return true;
}
