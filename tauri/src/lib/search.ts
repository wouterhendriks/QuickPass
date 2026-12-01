import type { Login } from "./api";

export const keyOf = (login: Login) => `${login.title}\u001f${login.username}`;

/** Lowercase without accents, so "cafe" finds "Café". */
const fold = (text: string) => text.normalize("NFD").replace(/\p{Diacritic}/gu, "").toLowerCase();

/**
 * An empty search shows the favorites. Otherwise every word has to occur in the title or the
 * username, like Apple Passwords. Titles starting with the first word come first, then logins
 * whose title holds every word, then the rest.
 */
export function results(query: string, logins: Login[], favorites: Login[]): Login[] {
  const words = fold(query).split(/\s+/).filter(Boolean);
  if (words.length === 0) return favorites;
  const known = new Set(logins.map(keyOf));
  const all = [...logins, ...favorites.filter((f) => !known.has(keyOf(f)))];
  const rank = (login: Login) => {
    const title = fold(login.title);
    const username = fold(login.username);
    if (!words.every((word) => title.includes(word) || username.includes(word))) return -1;
    if (title.startsWith(words[0])) return 0;
    return words.every((word) => title.includes(word)) ? 1 : 2;
  };
  return all
    .map((login, index) => ({ login, index, rank: rank(login) }))
    .filter((r) => r.rank >= 0)
    .sort((a, b) => a.rank - b.rank || a.index - b.index)
    .map((r) => r.login);
}
