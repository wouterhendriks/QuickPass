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
  // Passwords can hold the same title and username twice; one row each keeps list keys unique.
  const all = [...new Map([...favorites, ...logins].map((login) => [keyOf(login), login])).values()];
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

export type Segment = { text: string; match: boolean };

/** Splits `text` into marked and unmarked parts for every searched word, for bold display. */
export function highlight(text: string, query: string): Segment[] {
  const words = fold(query).split(/\s+/).filter(Boolean);
  // Fold character by character, so a match in the folded text maps back to the original.
  const chars = Array.from(text);
  const owner: number[] = [];
  let folded = "";
  chars.forEach((char, index) => {
    const part = fold(char);
    folded += part;
    for (let i = 0; i < part.length; i++) owner.push(index);
  });
  const marked = chars.map(() => false);
  for (const word of words) {
    for (let at = folded.indexOf(word); at !== -1; at = folded.indexOf(word, at + 1)) {
      for (let i = at; i < at + word.length; i++) marked[owner[i]] = true;
    }
  }
  const segments: Segment[] = [];
  chars.forEach((char, index) => {
    const last = segments[segments.length - 1];
    if (last && last.match === marked[index]) last.text += char;
    else segments.push({ text: char, match: marked[index] });
  });
  return segments.length ? segments : [{ text, match: false }];
}
