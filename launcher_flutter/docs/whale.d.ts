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
  /** 仅在启动或停止期间出现。以 ready 和连接字段判断各环节实际进度。 */
  operation?: 'starting' | 'stopping';
  /** 启动受阻时的有限原因。不会返回本机路径、错误原文或日志。 */
  startupIssue?: 'updateRequired' | 'otherWindow' | 'blocked' | 'timeout' |
    'incomplete' | 'memory' | 'pipe' | 'exited' | 'unverified' | 'bridge' | 'failed';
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
interface WhaleStickerStatus {
  enabled: boolean;
  total: number;
  categories: ReadonlyArray<Readonly<{id: string; label: string; count: number}>>;
}
interface WhaleSticker { id: string; category: string; label: string; tags: ReadonlyArray<string>; }
interface WhaleDiagnosticsSummary {
  running: boolean; ready: boolean; bridgeConnected: boolean; wechatConnected: boolean;
  uptimeSeconds: number; hasError: boolean;
  counters: Readonly<{received: number; replied: number; sent: number; failed: number}>;
  bridge: Readonly<{uiaReady: boolean; listenerReady: boolean; lastSeenSeconds: number}>;
}
interface WhaleInstalledPlugin { id: string; name: string; version: string; kind: 'theme' | 'plugin'; enabled: boolean; }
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
interface WhaleFeatureCommands {
  'status.overview': 'refresh';
  'status.activity': 'refresh';
  'status.usage': 'refresh';
  'status.host': 'refresh' | 'refreshHost' | 'displayOff' | 'guide';
  'persona.presets': 'refresh' | 'save' | 'export' | 'create' | 'rename' | 'update' | 'resetMarket' | 'delete' | 'exportPrompt' | 'discard' | 'editTitle' | 'apply';
  'persona.profile': 'refresh' | 'save' | 'discard';
  'persona.owners': 'refresh' | 'save' | 'addOwner' | 'discard' | 'editOwner' | 'removeOwner';
  'persona.appearance': 'refresh' | 'save' | 'discard';
  'persona.expression': 'refresh' | 'save' | 'discard';
  'persona.memory': 'refresh' | 'save' | 'memoryChats' | 'clearMemory' | 'discard';
  'persona.knowledge': 'loadKnowledge' | 'pickTarget' | 'import' | 'saveKnowledge' | 'cancelEdit' | 'editKnowledge' | 'deleteKnowledge' | 'changeScope';
  'stickers.gallery': 'refresh' | 'recent' | 'rescan' | 'add' | 'directory' | 'createCategory' | 'renameCategory' | 'removeCategory' | 'importPresets' | 'match' | 'importMeanings' | 'exportMeanings' | 'recognize' | 'commonTags' | 'categories' | 'select' | 'share' | 'recognizeSelected' | 'shareSelected' | 'openCategory' | 'openFolder' | 'editImage' | 'toggleImage' | 'deleteImage' | 'data';
  'stickers.rules': 'refresh' | 'rescan' | 'directory' | 'pickDirectory' | 'testSend' | 'save' | 'data' | 'saveAndRefresh';
  'stickers.packs': 'refresh' | 'rescan' | 'directory' | 'importLocal' | 'share' | 'market' | 'refreshPacks' | 'refreshMarket' | 'previewPack' | 'togglePack' | 'rebuildPack' | 'uninstallPack';
  'voice.delivery': 'refresh' | 'save';
  'voice.model': 'refresh' | 'models' | 'voices' | 'preview' | 'save' | 'checkKey' | 'keyPage';
  'voice.devices': 'refresh' | 'save' | 'test' | 'cancelTest' | 'driver';
  'moments.assistant': 'refresh' | 'pickContacts' | 'loadComments' | 'check' | 'saveParameters' | 'savePrompt' | 'addContact' | 'removeContact' | 'regenerate' | 'reviewReply' | 'ignoreComment';
  'moments.proactive': 'refresh' | 'targets' | 'preview' | 'saveSchedule' | 'removeTarget';
  'moments.publish': 'refresh' | 'save' | 'publish' | 'imagesHappy' | 'imagesCute' | 'imagesAngry';
  'moments.cache': 'refresh' | 'read';
  'moments.interact': 'refresh' | 'interact' | 'copy';
  'reminders.list': 'refresh' | 'cancel';
  'reminders.rules': 'refresh' | 'save';
  'reminders.diary': 'refresh' | 'save' | 'generate' | 'folder';
  'reminders.care': 'refresh' | 'save';
  'reminders.group': 'refresh' | 'pickGroups' | 'save';
  'bridge.accounts': 'refresh' | 'switchAccount' | 'restart';
  'bridge.compatibility': 'refresh' | 'bind' | 'save' | 'data';
  'bridge.delivery': 'refresh' | 'save';
  'bridge.scope': 'refresh' | 'contacts';
  'bridge.console': 'refresh' | 'pause' | 'clear' | 'copy' | 'logFile';
  'diagnostics.checks': 'refresh' | 'uia' | 'loopback';
  'diagnostics.logs': 'refresh' | 'export' | 'clear' | 'copy';
  'diagnostics.environment': 'refresh' | 'data';
  'diagnostics.maintenance': 'refresh' | 'backup' | 'restore' | 'reset';
  'plugins.overview': 'refresh' | 'install' | 'toggle' | 'terms' | 'discover' | 'installed' | 'details' | 'manage' | 'settings' | 'toggleItem' | 'uninstall' | 'installFromMarket' | 'favorite' | 'discuss' | 'rollback' | 'document' | 'clearSearch';
  'plugins.plugins': 'refresh' | 'install' | 'toggle' | 'terms' | 'discover' | 'installed' | 'details' | 'manage' | 'settings' | 'toggleItem' | 'uninstall' | 'installFromMarket' | 'favorite' | 'discuss' | 'document' | 'clearSearch';
  'plugins.personas': 'refresh' | 'install' | 'toggle' | 'terms' | 'discover' | 'installed' | 'details' | 'managePersona' | 'document' | 'clearSearch';
  'plugins.stickers': 'refresh' | 'install' | 'terms' | 'discover' | 'installed' | 'details' | 'manage' | 'toggleItem' | 'rebuild' | 'uninstall' | 'document' | 'clearSearch';
  'plugins.themes': 'refresh' | 'install' | 'terms' | 'discover' | 'installed' | 'details' | 'manage' | 'uninstall' | 'installFromMarket' | 'favorite' | 'discuss' | 'rollback' | 'document' | 'clearSearch';
  'themes.installed': 'refresh' | 'apply' | 'restore' | 'startup';
  'themes.builtin': 'refresh' | 'restore' | 'backdrop' | 'clearBackdrop' | 'save';
  'settings.api.chat': 'refresh' | 'test' | 'save' | 'defaults';
  'settings.api.vision': 'refresh' | 'test' | 'save' | 'copyChat';
  'settings.api.voice': 'refresh' | 'test' | 'save';
  'settings.api.search': 'refresh' | 'test' | 'save';
  'settings.admin': 'refresh' | 'save' | 'clearAdmin';
  'settings.advanced.group': 'refresh' | 'save' | 'defaults';
  'settings.advanced.wechat': 'refresh' | 'save' | 'defaults';
  'settings.advanced.web-links': 'refresh' | 'save' | 'defaults';
  'settings.advanced.conversation': 'refresh' | 'save' | 'defaults';
  'settings.advanced.runtime': 'refresh' | 'importMemory' | 'save' | 'defaults';
  'settings.system': 'update' | 'notices' | 'tutorial' | 'sponsor';
}
type WhaleFeatureId = keyof WhaleFeatureCommands;
type WhaleSettingPath =
  'provider' |
  'baseUrl' |
  'model' |
  'apiKey' |
  'deepseek.temperature' |
  'deepseek.maxTokens' |
  'deepseek.frequencyPenalty' |
  'deepseek.presencePenalty' |
  'deepseek.timeoutMs' |
  'thinking' |
  'visionProvider' |
  'visionBaseUrl' |
  'visionModel' |
  'vision.timeoutMs' |
  'visionApiKey' |
  'voice.enabled' |
  'voice.provider' |
  'voice.apiKey' |
  'voice.baseUrl' |
  'voice.model' |
  'voice.timeoutMs' |
  'voice.maxSeconds' |
  'websearch.api.enabled' |
  'websearch.api.followChat' |
  'websearch.api.providers' |
  'websearch.deepseek.apiKey' |
  'websearch.zhihu.accessSecret' |
  'websearch.qwen.apiKey' |
  'websearch.tavily.apiKey' |
  'websearch.zhihu.dailyLimit' |
  'admin.spell' |
  'admin.minutes' |
  'group.requireAt' |
  'group.freeChat' |
  'group.freeChatChance' |
  'group.cooldownSec' |
  'group.maxRepliesPerMinute' |
  'group.masterAlwaysReply' |
  'group.engagedMinutes' |
  'group.silentMinutes' |
  'chat.messageSettleMs' |
  'chat.groupMaxBatchWaitMs' |
  'wechat.dbDir' |
  'wechat.staleAfterSec' |
  'wechat.ignoreSenders' |
  'wechat.pipelineWorkers' |
  'wechat.pipelineQueueLimit' |
  'websearch.city' |
  'agentTools.enabled' |
  'agentTools.webSearch' |
  'agentTools.plugins' |
  'websearch.timeoutMs' |
  'links.enabled' |
  'links.timeoutMs' |
  'links.cacheMinutes' |
  'features.envContext' |
  'features.relations' |
  'features.groupAddressGuard' |
  'features.memorySnapshot' |
  'features.mediaCleanup' |
  'memory.dialogueBudget' |
  'memory.crossChatShare' |
  'memory.shareChats' |
  'memory.shareKinds' |
  'env.timezone' |
  'server.host' |
  'server.port' |
  'log.level' |
  'storage.mediaKeepDays' |
  'storage.mediaMaxMB' |
  'theme' |
  'backdrop' |
  'backdropFit' |
  'backdropBlur' |
  'backdropOpacity' |
  'surfaceOpacity' |
  'monet' |
  'accentColor' |
  'tintColor' |
  'textColor' |
  'textHalo';
type WhaleEditablePath =
  'deepseek.temperature' |
  'deepseek.maxTokens' |
  'deepseek.frequencyPenalty' |
  'deepseek.presencePenalty' |
  'deepseek.timeoutMs' |
  'vision.timeoutMs' |
  'voice.enabled' |
  'voice.timeoutMs' |
  'voice.maxSeconds' |
  'websearch.api.enabled' |
  'websearch.api.followChat' |
  'websearch.zhihu.dailyLimit' |
  'group.freeChatChance' |
  'group.cooldownSec' |
  'group.maxRepliesPerMinute' |
  'group.masterAlwaysReply' |
  'group.engagedMinutes' |
  'group.silentMinutes' |
  'chat.messageSettleMs' |
  'chat.groupMaxBatchWaitMs' |
  'wechat.staleAfterSec' |
  'wechat.pipelineWorkers' |
  'wechat.pipelineQueueLimit' |
  'websearch.timeoutMs' |
  'links.enabled' |
  'links.timeoutMs' |
  'links.cacheMinutes' |
  'features.envContext' |
  'features.relations' |
  'features.groupAddressGuard' |
  'features.memorySnapshot' |
  'memory.dialogueBudget';
interface WhaleFeatureDescription {
  readonly id: WhaleFeatureId;
  readonly page: WhalePage;
  readonly label: string;
  readonly keywords: string;
  readonly actions: readonly string[];
}
interface WhaleSettingDescriptor {
  readonly path: WhaleSettingPath;
  readonly feature: WhaleFeatureId;
  readonly label: string;
  readonly kind: string;
  readonly unit: string;
  readonly direct: boolean;
  readonly hint?: string;
  readonly visibleWhen?: Readonly<Record<string, string | number | boolean>>;
  readonly min?: number | null;
  readonly max?: number | null;
  readonly step?: number | null;
  readonly options?: readonly {label: string; value: string | number | boolean}[];
  readonly integer?: boolean;
}
/** Samples are equally spaced. Finish exactly at [0,0,1,1]. */
interface WhalePanelMotion {
  ms: number;
  frames: readonly (readonly [number, number, number, number])[];
  /** Optional layout progress per sample, from 0 to 1. */
  reflow?: readonly number[];
}
interface WhalePanelProfile {
  windowMs:number;
  frames:number;
  buildP95Ms:number;
  rasterP95Ms:number;
  totalP95Ms:number;
  webIntervals:number;
  webP95Ms:number;
  webP99Ms?:number; webMaxMs?:number; webOverBudget?:number;
  totalP99Ms?:number; totalMaxMs?:number; totalMeanMs?:number; overBudget?:number;
  inputs?:number; inputP95Ms?:number;
  bridgeCalls?:number; bridgeP95Ms?:number;
  mounts?:number; mountP95Ms?:number;
  mock?: boolean;
}
interface WhaleFeatureStyle {
  /** Panel only. Check features.prepare before using these extensions. */
  motion?: WhalePanelMotion;
  frozen?: boolean;
  /** Six-digit CSS hex color. */
  accent?: string;
  dark?: boolean;
  still?: boolean;
  flat?: boolean;
  visible?: boolean;
  field?: WhaleSettingPath;
  /** The surrounding HTML provides these header buttons. Requires features.invoke. */
  headerActions?: readonly string[];
}
interface WhaleAction { readonly action: string; readonly label: string; readonly enabled: boolean }
interface WhaleRegion {
  update(options?: WhaleFeatureStyle): Promise<void>;
  dispose(): Promise<void>;
}
interface WhalePanel<T extends WhaleFeatureId = WhaleFeatureId> extends WhaleRegion {
  readonly id: T;
  freeze?(): Promise<void>;
  resume?(): Promise<void>;
  actions(): Promise<readonly WhaleAction[]>;
  menu(): Promise<WhaleFeatureCommands[T] | null>;
  invoke(action: WhaleFeatureCommands[T]): Promise<null>;
}
interface WhaleEditor<T extends WhaleFeatureId = WhaleFeatureId> extends WhalePanel<T> {
  readonly closed: Promise<void>;
  close(): Promise<void>;
}
interface WhaleFeatureBinding {
  show<T extends WhaleFeatureId>(id: T, options?: WhaleFeatureStyle): Promise<WhalePanel<T>>;
  readonly panel?: WhalePanel;
  readonly toolbar?: WhaleRegion;
  dispose(): Promise<void>;
}
interface WhalePreparedPage<T = unknown> {
  readonly entry: WhaleFeatureDescription;
  readonly data: T;
  activate<R>(draw:(entry:WhaleFeatureDescription,data:T)=>R):R;
  release():void;
}
interface WhalePageModel<T extends WhaleFeatureId = WhaleFeatureId> {
  readonly id: T;
  readonly loading: boolean;
  readonly summary: Readonly<Record<string, string | number | boolean>>;
  readonly items: readonly Readonly<Record<string, string | number | boolean>>[];
  readonly actions: readonly (WhaleAction & {readonly action: WhaleFeatureCommands[T]; readonly editor: boolean})[];
}
interface WhalePageField {
  readonly path:string;
  readonly label:string;
  readonly kind:'bool'|'num'|'time'|'select';
  readonly value:string|number|boolean;
  readonly unit?:string;
  readonly min?:number;
  readonly max?:number;
  readonly step?:number;
  readonly options?: readonly {label:string;value:string|number}[];
}
interface WhalePages extends WhalePageLoader {
  fields(id:WhaleFeatureId):Promise<readonly WhalePageField[]>;
  update(id:WhaleFeatureId,patch:Readonly<Record<string,string|number|boolean>>):Promise<null>;
  /** Current section only. A protected editor and a document never share the panel. */
  describe<T extends WhaleFeatureId>(id:T, options?:{signal?:AbortSignal}):Promise<WhalePageModel<T>>;
  /** For actions marked editor:false. The host chooses targets and requests confirmation. */
  execute<T extends WhaleFeatureId>(id:T, action:WhaleFeatureCommands[T], target?:string):Promise<null>;
  leave():Promise<void>;
}
interface WhalePageLoader {
  prepare<T=undefined>(id:WhaleFeatureId,options?:{load?:(entry:WhaleFeatureDescription, signal?:AbortSignal)=>T|Promise<T>; signal?:AbortSignal}):Promise<WhalePreparedPage<T>>;
}
interface WhaleStage {
  begin(): WhalePageLoader & {commit<R>(draw:(page:WhalePreparedPage)=>R):R;cancel():void};
  cancel():void;
}
interface WhaleFeatureSDK {
  readonly pages?: WhalePages;
  readonly render?: WhaleStage & {createStage():WhaleStage};
  /** Local progress callback. Integer target 30–480 Hz, capped by the display. Returns cancel. */
  animate?(draw: (progress:number)=>void, options?: {ms?:number;fps?:number;still?:boolean}): ()=>void;
  prepare?<T extends WhaleFeatureId>(slot: HTMLElement | string, id: T, options?: WhaleFeatureStyle): Promise<{
    commit(ready?: () => boolean): Promise<WhalePanel<T>>;
    cancel(): Promise<void>;
  }>;
  profile?(ms?: number): Promise<WhalePanelProfile>;
  list(): Promise<readonly WhaleFeatureDescription[]>;
  mount<T extends WhaleFeatureId>(slot: HTMLElement | string, id: T, options?: WhaleFeatureStyle): Promise<WhalePanel<T>>;
  toolbar(slot: HTMLElement | string, options?: WhaleFeatureStyle): Promise<WhaleRegion>;
  unmount(): Promise<void>;
  menu(): Promise<string | null>;
  actions(id?: WhaleFeatureId): Promise<readonly WhaleAction[]>;
  invoke<T extends WhaleFeatureId>(id: T, action: WhaleFeatureCommands[T]): Promise<null>;
  open<T extends WhaleFeatureId>(id: T, options?: WhaleFeatureStyle): Promise<WhaleEditor<T>>;
  run<T extends WhaleFeatureId>(id: T, action: WhaleFeatureCommands[T], options?: WhaleFeatureStyle): Promise<WhaleEditor<T> & {readonly result:null}>;
  bind(root?: Document | HTMLElement, options?: WhaleFeatureStyle): Promise<WhaleFeatureBinding>;
}
type WhaleFieldPatch = Partial<Record<WhaleEditablePath, number | boolean>>;
/** 4.10 · dialog in theme.json. Use theme-dev.js dialogs to inspect ranges and variants. */
type WhaleDialogIcon = 'none' | 'check' | 'close' | 'back' | 'next' | 'save' | 'edit' | 'trash' | 'info' | 'warning' | 'star' | 'heart' | 'add' | 'refresh' | 'bolt' | 'download' | 'settings' | 'palette' | 'search' | 'lock' | 'circle';
type WhaleDialogBorder = 'solid' | 'none' | 'double' | 'dashed' | 'dotted';
type WhaleDialogRoute = 'confirm' | 'danger' | 'prompt' | 'picker' | 'close' | 'contacts' | 'owners' | 'permissions' | 'pluginDisclaimer' | 'pluginChoice' | 'update' | 'announcement' | 'announcementCenter' | 'link' | 'bridgeScope' | 'bridgeContacts' | 'diagnostics' | 'moments' | 'momentsContacts' | 'delivery' | 'recognition' | 'stickerMeaning' | 'stickerMatch' | 'packExport' | 'packPreview' | 'menu' | 'alert' | 'editor' | 'commands' | 'choice' | (string & {});
interface WhaleDialogFont {
  color?: string;
  family?: 'Microsoft YaHei UI' | 'Microsoft YaHei' | 'Segoe UI' | 'SimSun';
  size?: number;  // 10 – 32
  weight?: 100 | 200 | 300 | 400 | 500 | 600 | 700 | 800 | 900;
  lineHeight?: number;  // 1 – 2.2
  letterSpacing?: number;  // -1 – 4
  align?: 'start' | 'center' | 'end';
  italic?: boolean;
}
interface WhaleDialogBox {
  surface?: string;
  border?: string;
  borderWidth?: number;  // 0 – 6
  corner?: number;  // 0 – 48
  padding?: number;  // 0 – 40
}
interface WhaleDialogTitle extends WhaleDialogFont {
  text?: string;
  icon?: WhaleDialogIcon;
  iconSize?: number;  // 10 – 44
  iconColor?: string;
}
interface WhaleDialogBody extends WhaleDialogFont {
  text?: string;
}
interface WhaleDialogButton extends WhaleDialogFont, WhaleDialogBox {
  height?: number;  // 24 – 76
  minWidth?: number;  // 0 – 260
  hover?: string;
  pressed?: string;
  focus?: string;
  disabled?: string;
  disabledColor?: string;
  icon?: WhaleDialogIcon;
  iconSize?: number;  // 10 – 28
  text?: string;
  iconColor?: string;
  iconPosition?: 'start' | 'end';
  borderStyle?: WhaleDialogBorder;
}
interface WhaleDialogInput extends WhaleDialogFont, WhaleDialogBox {
  height?: number;  // 32 – 76
  hint?: string;
  focus?: string;
  cursor?: string;
  label?: string;
}
interface WhaleDialogMenu extends WhaleDialogFont, WhaleDialogBox {
  hover?: string;
  selected?: string;
  shadow?: string;
  elevation?: number;  // 0 – 40
}
interface WhaleDialogControls {
  checkbox?: {size?: number; radius?: number; gap?: number; style?: 'box' | 'switch'};
  dropdown?: {height?: number; radius?: number; padding?: number};
  slider?: {trackHeight?: number; thumbRadius?: number};
  chip?: {height?: number; radius?: number};
  switch?: {padding?: number; tapTarget?: 'shrink' | 'padded'};
  progress?: {thickness?: number; radius?: number};
}
interface WhaleDialogFields {
  controls?: WhaleDialogControls;
  surface?: string;
  border?: string;
  borderWidth?: number;  // 0 – 6
  corner?: number;  // 0 – 24
  padding?: number;  // 0 – 40
  surfaceEnd?: string;
  angle?: number;  // 0 – 360
  opacity?: number;  // 0.72 – 1
  blur?: number;  // 0 – 30
  shadow?: string;
  elevation?: number;  // 0 – 40
  shadowOpacity?: number;  // 0 – 0.85
  barrier?: string;
  barrierOpacity?: number;  // 0 – 0.95
  width?: number;  // 240 – 1680
  inset?: number;  // 4 – 72
  gap?: number;  // 0 – 36
  divider?: string;
  dividerWidth?: number;  // 0 – 6
  accent?: string;
  muted?: string;
  dangerColor?: string;
  position?: 'center' | 'left' | 'right' | 'top' | 'bottom' | 'topLeft' | 'topRight' | 'bottomLeft' | 'bottomRight';
  motion?: 'none' | 'fade' | 'scale' | 'slideUp' | 'slideDown' | 'slideLeft' | 'slideRight';
  duration?: number;  // 0 – 600
  layout?: 'wrap' | 'row' | 'stack';
  actionGap?: number;  // 0 – 32
  actionAlign?: 'start' | 'center' | 'end' | 'spaceBetween' | 'spaceAround';
  reverse?: boolean;
  title?: WhaleDialogTitle;
  body?: WhaleDialogBody;
  caption?: WhaleDialogFont;
  input?: WhaleDialogInput;
  header?: WhaleDialogBox;
  footer?: WhaleDialogBox;
  button?: WhaleDialogButton;
  confirm?: WhaleDialogButton;
  cancel?: WhaleDialogButton;
  danger?: WhaleDialogButton;
  labels?: Record<string, string>;
  menu?: WhaleDialogMenu;
  borderStyle?: WhaleDialogBorder;
  titleGap?: number;  // 0 – 40
  anchor?: 'top' | 'bottom' | 'left' | 'right';
  stripe?: string;
  stripeWidth?: number;  // 0 – 14
  bodyPadding?: number;  // 0 – 40
  actions?: Record<string, WhaleDialogButton>;
}
interface WhaleDialogLayer extends WhaleDialogFields {
  variants?: Partial<Record<WhaleDialogRoute, WhaleDialogFields>>;
  byTitle?: Record<string, WhaleDialogFields>;
}
interface WhaleDialogStyle extends WhaleDialogLayer {
  dark?: WhaleDialogLayer;
}
interface WhaleDialogPreferences {
  dark?: boolean;
  still?: boolean;
  solid?: boolean;
  style?: WhaleDialogStyle;
}
interface WhaleDialogOptions {
  title: string;
  variant?: WhaleDialogRoute;
  style?: WhaleDialogStyle;
}
interface WhaleDialogAlert extends WhaleDialogOptions {
  message?: string;
  confirm?: string;
}
interface WhaleDialogConfirm extends WhaleDialogAlert {
  cancel?: string;
  danger?: boolean;
}
interface WhaleDialogPrompt extends WhaleDialogOptions {
  label: string;
  initial?: string;
  maxLength?: number;
  confirm?: string;
  cancel?: string;
}
interface WhaleDialogChoice extends WhaleDialogOptions {
  message?: string;
  cancel?: string;
  actions: readonly {id: string; label: string; role?: 'button' | 'confirm' | 'danger'}[];
}
type WhaleDialogRequest =
  | ({kind: 'alert'} & WhaleDialogAlert)
  | ({kind: 'confirm'} & WhaleDialogConfirm)
  | ({kind: 'prompt'} & WhaleDialogPrompt)
  | ({kind: 'choice'} & WhaleDialogChoice);
type WhaleDialogRule = string | ReadonlyArray<number | string>;
interface WhaleDialogCatalog {
  readonly minAppVersion: string;
  readonly routes: readonly WhaleDialogRoute[];
  readonly overrides: readonly string[];
  readonly style: Readonly<Record<string, WhaleDialogRule>>;
  readonly [group: string]: string | readonly string[] | Readonly<Record<string, WhaleDialogRule>>;
}
interface WhaleDialogs {
  /** Active launcher's style keys, bounds, options and standard route IDs. */
  catalog(): Promise<WhaleDialogCatalog>;
  /** Resolve a draft over package defaults without changing the active preferences. */
  resolve(options: WhaleDialogPreferences, variant?: WhaleDialogRoute, title?: string): WhaleDialogStyle;
  /** Replace only this active theme's session overrides. Call configure() to clear. */
  configure(options?: WhaleDialogPreferences): Promise<void>;
  get(variant?: WhaleDialogRoute, title?: string): Promise<Required<WhaleDialogPreferences>>;
  defaults(variant?: WhaleDialogRoute, dark?: boolean, title?: string): WhaleDialogStyle;
  decorate<T extends HTMLElement>(node: T, variant?: WhaleDialogRoute, dark?: boolean, overrides?: WhaleDialogStyle, baseOnly?: boolean): T;
  show(options: WhaleDialogRequest): Promise<boolean | string | null>;
  alert(options: WhaleDialogAlert): Promise<true | null>;
  confirm(options: WhaleDialogConfirm): Promise<boolean>;
  prompt(options: WhaleDialogPrompt): Promise<string | null>;
  choice(options: WhaleDialogChoice): Promise<string | null>;
}
interface WhaleThemeSDK {
  /** Check capabilities.get().dialogs and .dialogStyle after activation. */
  readonly dialogs: WhaleDialogs;
  readonly features: WhaleFeatureSDK;
  readonly pages?: WhalePages;
  readonly render?: WhaleStage & {createStage():WhaleStage};
  readonly performance?: {getMetrics(ms?:number):Promise<WhalePanelProfile>};
  ready(): Promise<WhaleAppInfo>;
  readonly theme: {
    ready(options?: {deferPresentation?: boolean}): Promise<null>;
    presented?(): Promise<null>;
  };
  /** 4.10+ — read a declared HTML, JSON or TXT file by its package-relative path. */
  readonly assets: {
    readText(path: string): Promise<string>;
    readJson<T = unknown>(path: string): Promise<T>;
  };
  readonly app: { getInfo(): Promise<WhaleAppInfo> };
  readonly runtime: { getStatus(): Promise<WhaleRuntimeStatus>;
    start(): Promise<null>; stop(): Promise<null>; restart(): Promise<null> };
  readonly storage: { get(key: string): Promise<unknown>;
    set(key: string, value: unknown): Promise<null>;
    remove(key: string): Promise<null>; clear(): Promise<null> };
  readonly capabilities: {
    get(): Promise<{runtimeRead: true; runtimeEvents: true; nativeNavigation: true;
      themeNavigation: true; navigationEvents: true;
      dialogs?: boolean; dialogStyle?: boolean;
      pageModels?: boolean; featuresEmbed: boolean; featuresToolbar: boolean; featuresInvoke: boolean;
      settingsFields: boolean; settingsFieldsRead: boolean; settingsFieldsWrite: boolean;
      runtimeControl: boolean; storage: boolean; window: boolean;
      settingsRead: boolean; settingsWrite: boolean;
      personaRead: boolean; personaWrite: boolean;
      remindersRead: boolean; remindersWrite: boolean;
      voiceRead: boolean;
      voiceWrite: boolean;
      momentsRead: boolean;
      momentsWrite: boolean;
      personaContentRead: boolean;
      personaContentWrite: boolean;
      bridgeRead: boolean;
      reminderSettingsRead: boolean;
      reminderSettingsWrite: boolean;
      personaPresetsRead: boolean; personaPresetsWrite: boolean; bridgeControl: boolean; momentsContentRead: boolean;
      stickersRead: boolean; stickersPreview?: boolean; stickersWrite: boolean; diagnosticsRead: boolean; pluginsRead: boolean}>;
  };
  readonly navigation: { getCurrent(): Promise<Readonly<WhaleNavigationState>>;
    navigate(page: WhalePage): Promise<null>;
    openNative(page: WhalePage): Promise<null> };
  readonly voice: {providers(): Promise<Array<{id: string; name: string; supported: boolean}>>; models(provider: string): Promise<Array<{id: string; name: string}>>; voices(provider: string, model: string): Promise<Array<{id: string; name: string}>>; getStatus(): Promise<{supported: boolean; enabled: boolean; provider: string; hasError: boolean}>;
    getSettings(): Promise<Record<string, unknown>>;
    update(patch: {enabled?: boolean; privateChats?: boolean; groups?: boolean; probability?: number; timeout?: number; speed?: number; provider?: string; model?: string; voice?: string}): Promise<Record<string, unknown>>};
  readonly moments: {list(options?: {limit?: number}): Promise<Array<{id: string; text: string; time: string; author: string}>>; getSettings(): Promise<Record<string, unknown>>;
    update(patch: {featureEnabled?: boolean; enabled?: boolean; withImage?: boolean; interval?: number; maxPerDay?: number}): Promise<Record<string, unknown>>};
  readonly bridge: {restart(): Promise<null>; getStatus(): Promise<{connected: boolean; wechatConnected: boolean; uiaReady: boolean; listenerReady: boolean; lastSeenSeconds: number; accountIssue: boolean}>};
  readonly persona: {presets: {list(): Promise<Array<{id: string; name: string; source?: string}>>; create(name: string, expectedSourcePreset: string): Promise<{id: string; name: string}>; rename(id: string, name: string): Promise<{id: string; name: string}>; delete(id: string): Promise<null>}; get(): Promise<Record<string, unknown>>;
    update(patch: {name?: string; job?: string; personality?: string; appearance?: string; background?: string; customPrompt?: string; age?: number; privateMaxChars?: number; groupMaxChars?: number; maxBubbles?: number; historyTurns?: number; groupHistoryTurns?: number; emojiChance?: number}, expectedSourcePreset: string): Promise<null>;
 list(): Promise<Array<{id: string; name: string}>>;
    select(id: string): Promise<null> };
  readonly reminders: {getSettings(): Promise<{enabled: boolean; maxPerDay: number; quietAfterMinutes: number}>;
    updateSettings(patch: {enabled?: boolean; maxPerDay?: number; quietAfterMinutes?: number}): Promise<null>;
    list(options?: {limit?: number}): Promise<ReadonlyArray<Readonly<WhaleReminder>>>;
    create(reminder: {chatId: string; text: string; dueAt: number;
      chatType?: 'private' | 'group'}): Promise<Readonly<{
        id: string; dueAt: number; status: string}>>;
    cancel(id: string): Promise<null>;
  };
  readonly stickers: { getStatus(): Promise<Readonly<WhaleStickerStatus>>;
    /** stickers.read + stickers.preview. 1 to 8 listed IDs, PNG data URIs up to 96 px. */
    thumbnails(ids:readonly string[]):Promise<Readonly<Record<string,string>>>;
    list(options?: {limit?: number; category?: string}): Promise<ReadonlyArray<Readonly<WhaleSticker>>>;
    rescan(): Promise<null> };
  readonly diagnostics: {summary(): Promise<Readonly<WhaleDiagnosticsSummary>>};
  readonly plugins: {list(options?: {limit?: number}): Promise<ReadonlyArray<Readonly<WhaleInstalledPlugin>>>};
  readonly window: { minimize(): Promise<null>; maximize(): Promise<null>; restore(): Promise<null> };
  readonly settings: { get(): Promise<Record<string, unknown>>;
    fields(): Promise<readonly WhaleSettingDescriptor[]>;
    describe(id:WhaleFeatureId): Promise<readonly WhaleSettingDescriptor[]>;
    openField(path: WhaleSettingPath, options?: WhaleFeatureStyle): Promise<WhaleEditor>;
    readFields(paths: readonly WhaleEditablePath[]): Promise<Partial<Record<WhaleEditablePath, number | boolean | null>>>;
    updateFields(patch: WhaleFieldPatch): Promise<null>;
    update(patch: {theme?: 'dark' | 'light'; monet?: boolean; textHalo?: boolean;
      backdropOpacity?: number; surfaceOpacity?: number}): Promise<Record<string, unknown>> };
  readonly events: {
    on(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): () => void;
    on(name: 'settings.changed', listener: (settings: Readonly<WhaleSettingsSnapshot>) => void): () => void;
    on(name: 'storage.changed', listener: (change: Readonly<WhaleStorageChange>) => void): () => void;
    on(name: 'plugins.changed', listener: (change: Readonly<{revision: number}>) => void): () => void;
    on(name: 'navigation.changed', listener: (state: Readonly<WhaleNavigationState>) => void): () => void;
    off(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): void;
    off(name: 'settings.changed', listener: (settings: Readonly<WhaleSettingsSnapshot>) => void): void;
    off(name: 'storage.changed', listener: (change: Readonly<WhaleStorageChange>) => void): void;
    off(name: 'plugins.changed', listener: (change: Readonly<{revision: number}>) => void): void;
    off(name: 'navigation.changed', listener: (state: Readonly<WhaleNavigationState>) => void): void;
  };
}
declare const whale: WhaleThemeSDK;
interface Window { readonly whale: WhaleThemeSDK; }
