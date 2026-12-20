/** Copy into a theme project for editor completion. Provided by the host at runtime. */
interface WhaleAppInfo {
  version: string;
  sdkVersion: string;
  platform: 'windows' | 'linux' | 'macos';
}
interface WhaleRuntimeStatus {
  running: boolean;
  ready: boolean;
  bridgeConnected: boolean;
  wechatConnected: boolean;
  uptimeSeconds: number;
  busy: boolean;
}
interface WhaleSettingsSnapshot {
  theme: 'dark' | 'light';
  monet: boolean;
  textHalo: boolean;
  backdropOpacity: number;
  surfaceOpacity: number;
}
interface WhaleStorageChange {
  revision: number;
  operation: 'set' | 'remove' | 'clear';
  key?: string;
  keys?: ReadonlyArray<string>;
}
interface WhaleReminder {
  id: string;
  chatId?: string;
  text?: string;
  dueAt?: number;
  status?: string;
}
type WhalePage = 'status' | 'persona' | 'stickers' | 'voice' | 'moments' |
  'reminders' | 'bridge' | 'diagnostics' | 'plugins' | 'themes' | 'settings';
interface WhaleNavigationState { page: WhalePage; }
interface WhaleThemeSDK {
  ready(): Promise<WhaleAppInfo>;
  readonly theme: { ready(): Promise<null> };
  readonly app: { getInfo(): Promise<WhaleAppInfo> };
  readonly runtime: { getStatus(): Promise<WhaleRuntimeStatus>;
    start(): Promise<null>; stop(): Promise<null>; restart(): Promise<null> };
  readonly storage: { get(key: string): Promise<unknown>;
    set(key: string, value: unknown): Promise<null>;
    remove(key: string): Promise<null>; clear(): Promise<null> };
  readonly capabilities: {
    get(): Promise<{runtimeRead: true; runtimeEvents: true; nativeNavigation: true;
      themeNavigation: true; navigationEvents: true;
      runtimeControl: boolean; storage: boolean; window: boolean;
      settingsRead: boolean; settingsWrite: boolean;
      personaRead: boolean; personaWrite: boolean;
      remindersRead: boolean; remindersWrite: boolean}>;
  };
  readonly navigation: { getCurrent(): Promise<Readonly<WhaleNavigationState>>;
    navigate(page: WhalePage): Promise<null>;
    openNative(page: WhalePage): Promise<null> };
  readonly persona: { list(): Promise<Array<{id: string; name: string}>>;
    select(id: string): Promise<null> };
  readonly reminders: {
    list(options?: {limit?: number}): Promise<ReadonlyArray<Readonly<WhaleReminder>>>;
    create(reminder: {chatId: string; text: string; dueAt: number;
      chatType?: 'private' | 'group'}): Promise<Readonly<{
        id: string; dueAt: number; status: string}>>;
    cancel(id: string): Promise<null>;
  };
  readonly window: { minimize(): Promise<null>; maximize(): Promise<null>; restore(): Promise<null> };
  readonly settings: { get(): Promise<Record<string, unknown>>;
    update(patch: {theme?: 'dark' | 'light'; monet?: boolean; textHalo?: boolean;
      backdropOpacity?: number; surfaceOpacity?: number}): Promise<Record<string, unknown>> };
  readonly events: {
    on(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): () => void;
    on(name: 'settings.changed', listener: (settings: Readonly<WhaleSettingsSnapshot>) => void): () => void;
    on(name: 'storage.changed', listener: (change: Readonly<WhaleStorageChange>) => void): () => void;
    on(name: 'navigation.changed', listener: (state: Readonly<WhaleNavigationState>) => void): () => void;
    off(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): void;
    off(name: 'settings.changed', listener: (settings: Readonly<WhaleSettingsSnapshot>) => void): void;
    off(name: 'storage.changed', listener: (change: Readonly<WhaleStorageChange>) => void): void;
    off(name: 'navigation.changed', listener: (state: Readonly<WhaleNavigationState>) => void): void;
  };
}
declare const whale: WhaleThemeSDK;
interface Window { readonly whale: WhaleThemeSDK; }
