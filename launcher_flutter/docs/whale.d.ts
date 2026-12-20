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
type WhalePage = 'status' | 'persona' | 'stickers' | 'voice' | 'moments' |
  'reminders' | 'bridge' | 'diagnostics' | 'plugins' | 'settings';
interface WhaleThemeSDK {
  ready(): Promise<WhaleAppInfo>;
  readonly app: { getInfo(): Promise<WhaleAppInfo> };
  readonly runtime: { getStatus(): Promise<WhaleRuntimeStatus> };
  readonly capabilities: {
    get(): Promise<{runtimeRead: true; runtimeEvents: true; nativeNavigation: true;
      runtimeControl: false; settingsWrite: false}>;
  };
  readonly navigation: { openNative(page: WhalePage): Promise<null> };
  readonly events: {
    on(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): () => void;
    off(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): void;
  };
}
declare const whale: WhaleThemeSDK;
interface Window { readonly whale: WhaleThemeSDK; }
