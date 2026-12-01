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
  accessibility: vi.fn(),
  refreshAppleList: vi.fn(),
  addFavorite: vi.fn(),
  removeFavorite: vi.fn(),
  copyFavorite: vi.fn(),
  copyUsername: vi.fn(),
  closePanel: vi.fn(),
  setShowDockIcon: vi.fn(),
  onFocus: vi.fn(),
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
  api.onFocus.mockResolvedValue(() => {});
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

describe("Accessibility access", () => {
  it("drops the access bar by itself once macOS grants access", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    try {
      api.snapshot.mockResolvedValue({ favorites: [], logins: [], accessibility: false, shortcut: "⌃⌥⇧Space" });
      api.accessibility.mockResolvedValue(false);
      render(<App />);
      expect(await screen.findByRole("button", { name: "Geef toegang" })).toBeTruthy();

      api.accessibility.mockResolvedValue(true);
      await act(async () => vi.advanceTimersByTimeAsync(2_000));
      expect(screen.queryByRole("button", { name: "Geef toegang" })).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("app window", () => {
  beforeEach(() => {
    api.snapshot.mockResolvedValue({
      favorites: [login], logins: [login], accessibility: true, shortcut: "⌃⌥⇧Space", showDockIcon: true,
    });
  });

  it("turns the Dock icon off with a switch", async () => {
    const user = userEvent.setup();
    api.setShowDockIcon.mockResolvedValue(false);
    render(<App mode="window" />);
    const dock = await screen.findByRole("switch", { name: "Toon Dock-icoon" });
    expect(dock.getAttribute("aria-checked")).toBe("true");

    await user.click(dock);
    expect(api.setShowDockIcon).toHaveBeenCalledWith(false);
    expect(screen.getByRole("switch", { name: "Toon Dock-icoon" }).getAttribute("aria-checked")).toBe("false");
  });

  it("stays open on Esc and confirms a copy in the window", async () => {
    const user = userEvent.setup();
    api.copyFavorite.mockResolvedValue(undefined);
    render(<App mode="window" />);
    await user.click(await screen.findByRole("button", { name: /Kopieer het wachtwoord van Testlogin/ }));
    expect(await screen.findByText("Wachtwoord van “Testlogin” gekopieerd.")).toBeTruthy();
    await user.keyboard("{Escape}");
    expect(api.closePanel).not.toHaveBeenCalled();
  });

  it("has no Dock switch in the shortcut panel", async () => {
    render(<App />);
    await screen.findByRole("searchbox");
    expect(screen.queryByRole("switch", { name: "Toon Dock-icoon" })).toBeNull();
  });
});

describe("copying the username", () => {
  it("copies the username with a right-click on a favorite", async () => {
    const user = userEvent.setup();
    api.snapshot.mockResolvedValue({ favorites: [login], logins: [], accessibility: true, shortcut: "⌃⌥⇧Space", showDockIcon: true });
    api.copyUsername.mockResolvedValue(undefined);
    render(<App mode="window" />);
    await user.pointer({ keys: "[MouseRight]", target: await screen.findByRole("button", { name: /Kopieer het wachtwoord van Testlogin/ }) });

    expect(api.copyUsername).toHaveBeenCalledWith(login);
    expect(api.copyFavorite).not.toHaveBeenCalled();
    expect(await screen.findByText("Gebruikersnaam van “Testlogin” gekopieerd.")).toBeTruthy();
  });
});

describe("searching in the panel", () => {
  it("narrows the results with every word typed and widens them again", async () => {
    const user = userEvent.setup();
    const gmail = { title: "Gmail (wouter@webwerf.nl)", username: "wouter@webwerf.nl" };
    const wehkamp = { title: "Wehkamp", username: "wouterhendriks@live.com" };
    api.snapshot.mockResolvedValue({ favorites: [], logins: [wehkamp, gmail], accessibility: true, shortcut: "⌃⌥⇧Space", showDockIcon: true });
    render(<App />);
    const search = await screen.findByRole("searchbox");
    // Titles render in parts once a search marks them in bold, so read each row's first line.
    const titles = () =>
      within(screen.getByRole("list")).queryAllByRole("listitem").map((row) => row.querySelector("span")?.textContent);

    await user.type(search, "wou");
    expect(titles()).toEqual(["Gmail (wouter@webwerf.nl)", "Wehkamp"]);
    await user.clear(search);
    await user.type(search, "gmail wou");
    expect(titles()).toEqual(["Gmail (wouter@webwerf.nl)"]);
    expect(search.getAttribute("writingsuggestions")).toBe("false");
    expect(search.getAttribute("spellcheck")).toBe("false");
    expect(within(screen.getByRole("list")).getAllByText("Gmail")[0].tagName).toBe("STRONG");
  });
});
