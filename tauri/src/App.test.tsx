/* pnpm --dir tauri test */
import { act, cleanup, render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Login } from "@/lib/api";

const login: Login = { title: "Testlogin", username: "proef@example.com" };
const other: Login = { title: "Ander", username: "x" };

const api = vi.hoisted(() => ({
  snapshot: vi.fn(),
  requestAccessibility: vi.fn(),
  refreshAppleList: vi.fn(),
  addFavorite: vi.fn(),
  removeFavorite: vi.fn(),
  copyFavorite: vi.fn(),
  closePanel: vi.fn(),
  onPanelOpened: vi.fn(),
}));
vi.mock("@/lib/api", () => ({ api }));

import App from "./App";

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => ((resolve = res), (reject = rej)));
  return { promise, resolve, reject };
}

function starFor(title: string) {
  return screen.getByRole("button", { name: new RegExp(`${title}.*favorieten`) });
}

beforeEach(() => {
  vi.resetAllMocks();
  api.snapshot.mockResolvedValue({ favorites: [], logins: [login, other], accessibility: true, shortcut: "⌃⌥⇧Space" });
  api.onPanelOpened.mockResolvedValue(() => {});
});
afterEach(cleanup);

describe("adding an Apple favorite", () => {
  it("keeps the search, stars only after the copy is saved, and confirms visibly", async () => {
    const user = userEvent.setup();
    const pending = deferred<Login[]>();
    api.addFavorite.mockReturnValue(pending.promise);
    render(<App />);
    const search = await screen.findByRole("searchbox");
    await user.type(search, "test");
    await user.click(starFor("Testlogin"));

    expect(api.addFavorite).toHaveBeenCalledWith(login);
    expect(starFor("Testlogin").getAttribute("aria-pressed")).toBe("false");

    await act(async () => pending.resolve([login]));
    expect(starFor("Testlogin").getAttribute("aria-pressed")).toBe("true");
    expect(screen.getByRole("status").textContent).toContain("“Testlogin” is toegevoegd aan je favorieten.");
    expect((screen.getByRole("searchbox") as HTMLInputElement).value).toBe("test");
  });

  it("leaves the star empty and says why when the read fails", async () => {
    const user = userEvent.setup();
    api.addFavorite.mockRejectedValue("Wachtwoorden is niet ontgrendeld.");
    render(<App />);
    await user.type(await screen.findByRole("searchbox"), "test");
    await user.click(starFor("Testlogin"));

    expect((await screen.findByRole("alert")).textContent).toContain("Wachtwoorden is niet ontgrendeld.");
    expect(starFor("Testlogin").getAttribute("aria-pressed")).toBe("false");
  });
});

describe("removing a favorite", () => {
  beforeEach(() => {
    api.snapshot.mockResolvedValue({ favorites: [login], logins: [login, other], accessibility: true, shortcut: "⌃⌥⇧Space" });
  });

  it("asks first, names the favorite and the effect, and keeps everything on cancel", async () => {
    const user = userEvent.setup();
    render(<App />);
    await user.click(await screen.findByRole("button", { name: /Testlogin.*favorieten/ }));

    const dialog = await screen.findByRole("alertdialog");
    expect(dialog.textContent).toContain("“Testlogin” uit favorieten verwijderen?");
    expect(dialog.textContent).toContain("De lokale wachtwoordkopie wordt verwijderd. De inloggegevens blijven bewaard in Wachtwoorden.");
    await user.click(within(dialog).getByRole("button", { name: "Annuleren" }));

    expect(api.removeFavorite).not.toHaveBeenCalled();
    expect(starFor("Testlogin").getAttribute("aria-pressed")).toBe("true");
  });

  it("removes only the favorite after confirming", async () => {
    const user = userEvent.setup();
    api.removeFavorite.mockResolvedValue([]);
    render(<App />);
    await user.click(await screen.findByRole("button", { name: /Testlogin.*favorieten/ }));
    await user.click(within(await screen.findByRole("alertdialog")).getByRole("button", { name: "Verwijder uit favorieten" }));

    expect(api.removeFavorite).toHaveBeenCalledWith(login);
    expect(await screen.findByText("“Testlogin” is uit je favorieten verwijderd.")).toBeTruthy();
    expect(api.addFavorite).not.toHaveBeenCalled();
  });
});

describe("copying", () => {
  it("copies a favorite from the local copy by clicking it", async () => {
    const user = userEvent.setup();
    api.snapshot.mockResolvedValue({ favorites: [login], logins: [], accessibility: true, shortcut: "⌃⌥⇧Space" });
    api.copyFavorite.mockResolvedValue(undefined);
    render(<App />);
    await user.click(await screen.findByRole("button", { name: /Kopieer het wachtwoord van Testlogin/ }));
    expect(api.copyFavorite).toHaveBeenCalledWith(login);
  });
});
