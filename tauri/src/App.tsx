import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { KeyRound, RefreshCw, Star } from "lucide-react";
import { api, type Login } from "@/lib/api";
import { highlight, keyOf, results } from "@/lib/search";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { Switch } from "@/components/ui/switch";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";

type Message = { kind: "status" | "error"; text: string };

function Marked({ text, query }: { text: string; query: string }) {
  return highlight(text, query).map((part, index) =>
    part.match ? <strong key={index} className="font-semibold text-foreground">{part.text}</strong> : part.text,
  );
}

/** The shortcut panel closes on Esc and after a copy; the app window stays and shows settings. */
export default function App({ mode = "panel" }: { mode?: "panel" | "window" }) {
  const [query, setQuery] = useState("");
  const [logins, setLogins] = useState<Login[]>([]);
  const [favorites, setFavorites] = useState<Login[]>([]);
  const [accessibility, setAccessibility] = useState(true);
  const [shortcut, setShortcut] = useState("");
  const [showDockIcon, setShowDockIcon] = useState(true);
  const [message, setMessage] = useState<Message | null>(null);
  const [working, setWorking] = useState<string | null>(null);
  const [removing, setRemoving] = useState<Login | null>(null);
  const [selection, setSelection] = useState(0);
  const search = useRef<HTMLInputElement>(null);

  const load = useCallback(async () => {
    const snapshot = await api.snapshot();
    setFavorites(snapshot.favorites);
    setLogins(snapshot.logins);
    setAccessibility(snapshot.accessibility);
    setShortcut(snapshot.shortcut);
    setShowDockIcon(snapshot.showDockIcon);
  }, []);

  useEffect(() => {
    load();
    const stop = api.onPanelOpened(() => {
      load();
      search.current?.focus();
      search.current?.select();
    });
    const stopFocus = api.onFocus(load);
    return () => {
      stop.then((unlisten) => unlisten());
      stopFocus.then((unlisten) => unlisten());
    };
  }, [load]);

  // macOS sends no event when access is granted, so check while the bar is up.
  useEffect(() => {
    if (accessibility) return;
    const timer = setInterval(async () => {
      if (await api.accessibility()) setAccessibility(true);
    }, 1_000);
    return () => clearInterval(timer);
  }, [accessibility]);

  const favoriteKeys = useMemo(() => new Set(favorites.map(keyOf)), [favorites]);
  const shown = useMemo(() => results(query, logins, favorites), [query, logins, favorites]);
  const showsFavorites = !query.trim();

  async function run(key: string, action: () => Promise<void>) {
    setWorking(key);
    setMessage(null);
    try {
      await action();
    } catch (error) {
      setMessage({ kind: "error", text: String(error) });
    } finally {
      setWorking(null);
    }
  }

  function toggle(login: Login) {
    if (working) return;
    if (favoriteKeys.has(keyOf(login))) {
      setRemoving(login);
      return;
    }
    // The star fills from what Rust returns, which is only after the local copy is saved.
    run(keyOf(login), async () => {
      setFavorites(await api.addFavorite(login));
      setMessage({ kind: "status", text: `“${login.title}” is toegevoegd aan je favorieten.` });
    });
  }

  function confirmRemove() {
    const login = removing;
    setRemoving(null);
    if (!login) return;
    run(keyOf(login), async () => {
      setFavorites(await api.removeFavorite(login));
      setMessage({ kind: "status", text: `“${login.title}” is uit je favorieten verwijderd.` });
    });
  }

  function copy(login: Login) {
    if (working) return;
    run(keyOf(login), async () => {
      await api.copyFavorite(login);
      if (mode === "window") setMessage({ kind: "status", text: `Wachtwoord van “${login.title}” gekopieerd.` });
    });
  }

  function copyUsername(login: Login) {
    if (working) return;
    run(keyOf(login), async () => {
      await api.copyUsername(login);
      if (mode === "window") setMessage({ kind: "status", text: `Gebruikersnaam van “${login.title}” gekopieerd.` });
    });
  }

  function refresh() {
    run("refresh", async () => {
      const fresh = await api.refreshAppleList();
      setLogins(fresh);
      setMessage({ kind: "status", text: `Apple-zoeklijst ververst: ${fresh.length} inloggegevens.` });
    });
  }

  function onKeyDown(event: React.KeyboardEvent) {
    if (event.key === "Escape" && !removing && mode === "panel") {
      event.preventDefault();
      api.closePanel();
    } else if (event.key === "ArrowDown") {
      event.preventDefault();
      setSelection((s) => Math.min(s + 1, shown.length - 1));
    } else if (event.key === "ArrowUp") {
      event.preventDefault();
      setSelection((s) => Math.max(s - 1, 0));
    } else if (event.key === "Enter" && shown[selection] && favoriteKeys.has(keyOf(shown[selection]))) {
      event.preventDefault();
      copy(shown[selection]);
    }
  }

  return (
    <main className="flex h-full flex-col bg-background text-foreground" onKeyDown={onKeyDown}>
      <div className="flex items-center gap-2 border-b px-4 py-3">
        <KeyRound className="size-5 text-muted-foreground" aria-hidden />
        <input
          ref={search}
          type="search"
          autoFocus
          spellCheck={false}
          autoCorrect="off"
          autoCapitalize="off"
          autoComplete="off"
          // macOS inline predictions (the grey completion) type into a pending composition, which
          // left the results behind the field. React has no prop for the attribute yet.
          {...{ writingsuggestions: "false" }}
          aria-label="Zoeken"
          placeholder="Zoek een login"
          value={query}
          onChange={(event) => {
            setQuery(event.target.value);
            setSelection(0);
          }}
          onCompositionEnd={(event) => setQuery(event.currentTarget.value)}
          className="min-w-0 flex-1 bg-transparent text-base outline-none placeholder:text-muted-foreground"
        />
      </div>

      {!accessibility && (
        <div className="flex items-center justify-between gap-3 border-b bg-warning px-4 py-2 text-sm text-warning-foreground">
          <span>Geef toegang via Toegankelijkheid om Apple-logins toe te voegen.</span>
          <Button size="sm" variant="outline" onClick={() => api.requestAccessibility()}>
            Geef toegang
          </Button>
        </div>
      )}

      <ul className="min-h-0 flex-1 overflow-y-auto py-1" aria-label={showsFavorites ? "Favorieten" : "Zoekresultaten"}>
        {shown.length === 0 && (
          <li className="px-4 py-6 text-center text-sm text-muted-foreground">
            {showsFavorites ? "Nog geen favorieten." : "Geen inloggegevens gevonden."}
          </li>
        )}
        {shown.map((login, index) => {
          const key = keyOf(login);
          const starred = favoriteKeys.has(key);
          const busy = working === key;
          return (
            <li key={key} className={`flex items-center gap-1 px-2 ${index === selection ? "bg-muted" : ""}`}>
              <button
                type="button"
                disabled={!starred}
                onClick={() => copy(login)}
                onContextMenu={(event) => {
                  event.preventDefault();
                  if (starred) copyUsername(login);
                }}
                aria-label={starred ? `Kopieer het wachtwoord van ${login.title}` : login.title}
                className="flex min-w-0 flex-1 cursor-pointer flex-col items-start rounded-md px-2 py-1.5 text-left hover:bg-muted disabled:cursor-default disabled:hover:bg-transparent"
              >
                <span className="truncate text-sm font-medium">
                  <Marked text={login.title} query={query} />
                </span>
                <span className="truncate text-sm text-muted-foreground">
                  {login.username ? <Marked text={login.username} query={query} /> : "Geen gebruikersnaam"}
                </span>
              </button>
              <Button
                variant="ghost"
                size="icon"
                aria-pressed={starred}
                aria-label={starred ? `Verwijder ${login.title} uit favorieten` : `Voeg ${login.title} toe aan favorieten`}
                disabled={working !== null && !busy}
                onClick={() => toggle(login)}
              >
                {busy ? <Spinner /> : <Star className={starred ? "fill-current text-amber-500" : ""} />}
              </Button>
            </li>
          );
        })}
      </ul>

      <div className="flex min-h-11 items-center gap-2 border-t px-4 py-2 text-sm">
        <p
          role={message?.kind === "error" ? "alert" : "status"}
          className={`min-w-0 flex-1 truncate ${message?.kind === "error" ? "text-destructive" : "text-muted-foreground"}`}
        >
          {message?.text ?? (shortcut ? `${shortcut} opent ${mode === "window" ? "het snelpaneel" : "dit paneel"}` : "")}
        </p>
        {mode === "window" && (
          <label className="flex cursor-pointer items-center gap-2 whitespace-nowrap">
            <Switch
              checked={showDockIcon}
              onCheckedChange={(show) =>
                api.setShowDockIcon(show).then(setShowDockIcon, (error) => setMessage({ kind: "error", text: String(error) }))
              }
            />
            Toon Dock-icoon
          </label>
        )}
        <Button size="sm" variant="ghost" onClick={refresh} disabled={working !== null}>
          {working === "refresh" ? <Spinner /> : <RefreshCw />}
          Ververs Apple-zoeklijst
        </Button>
      </div>

      <AlertDialog open={removing !== null} onOpenChange={(open) => !open && setRemoving(null)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>“{removing?.title}” uit favorieten verwijderen?</AlertDialogTitle>
            <AlertDialogDescription>
              De lokale wachtwoordkopie wordt verwijderd. De inloggegevens blijven bewaard in Wachtwoorden.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Annuleren</AlertDialogCancel>
            <AlertDialogAction variant="destructive" onClick={confirmRemove}>
              Verwijder uit favorieten
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </main>
  );
}
