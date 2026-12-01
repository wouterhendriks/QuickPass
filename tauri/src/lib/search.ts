import type { Login } from "./api";

export const keyOf = (login: Login) => `${login.title}\u001f${login.username}`;

/** An empty search shows the favorites. Otherwise title prefixes first, then titles, then usernames. */
export function results(query: string, logins: Login[], favorites: Login[]): Login[] {
  const q = query.trim().toLowerCase();
  if (!q) return favorites;
  const known = new Set(logins.map(keyOf));
  const all = [...logins, ...favorites.filter((f) => !known.has(keyOf(f)))];
  const rank = (login: Login) => {
    const title = login.title.toLowerCase();
    if (title.startsWith(q)) return 0;
    if (title.includes(q)) return 1;
    if (login.username.toLowerCase().includes(q)) return 2;
    return -1;
  };
  return all
    .map((login, index) => ({ login, index, rank: rank(login) }))
    .filter((r) => r.rank >= 0)
    .sort((a, b) => a.rank - b.rank || a.index - b.index)
    .map((r) => r.login);
}
