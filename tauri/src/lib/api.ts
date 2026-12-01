import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";

export type Login = { title: string; username: string };
export type Snapshot = {
  favorites: Login[];
  logins: Login[];
  accessibility: boolean;
  shortcut: string;
  showDockIcon: boolean;
};

/** Every call into Rust. Errors arrive as a Dutch message string. */
export const api = {
  snapshot: () => invoke<Snapshot>("snapshot"),
  requestAccessibility: () => invoke<void>("request_accessibility"),
  accessibility: () => invoke<boolean>("accessibility"),
  refreshAppleList: () => invoke<Login[]>("refresh_apple_list"),
  addFavorite: (login: Login) => invoke<Login[]>("add_favorite", { login }),
  removeFavorite: (login: Login) => invoke<Login[]>("remove_favorite", { login }),
  copyFavorite: (login: Login) => invoke<void>("copy_favorite", { login }),
  copyUsername: (login: Login) => invoke<void>("copy_username", { login }),
  closePanel: () => invoke<void>("close_panel"),
  onPanelOpened: (handler: () => void) => listen("panel-opened", handler),
  setShowDockIcon: (show: boolean) => invoke<boolean>("set_show_dock_icon", { show }),
  /** The other window may have changed favorites, so each window reloads when it gets focus. */
  onFocus: (handler: () => void) =>
    getCurrentWindow().onFocusChanged(({ payload: focused }) => focused && handler()),
};
