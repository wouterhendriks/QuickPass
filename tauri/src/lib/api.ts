import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

export type Login = { title: string; username: string };
export type Snapshot = { favorites: Login[]; logins: Login[]; accessibility: boolean; shortcut: string };

/** Every call into Rust. Errors arrive as a Dutch message string. */
export const api = {
  snapshot: () => invoke<Snapshot>("snapshot"),
  requestAccessibility: () => invoke<boolean>("request_accessibility"),
  refreshAppleList: () => invoke<Login[]>("refresh_apple_list"),
  addFavorite: (login: Login) => invoke<Login[]>("add_favorite", { login }),
  removeFavorite: (login: Login) => invoke<Login[]>("remove_favorite", { login }),
  copyFavorite: (login: Login) => invoke<void>("copy_favorite", { login }),
  closePanel: () => invoke<void>("close_panel"),
  onPanelOpened: (handler: () => void) => listen("panel-opened", handler),
};
