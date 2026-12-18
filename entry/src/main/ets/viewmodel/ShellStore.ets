import {
  AppInfo, ConnState, DeviceInfo, DeviceKind, DeviceOverview, Feature, FEATURES, FeatureInfo, SignType
} from '../model/Models';
import { AppService, AppSummary } from '../services/AppService';
import { DeviceService, SavedDevice } from '../services/DeviceService';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { emitter } from '@kit.BasicServicesKit';
import { EVENT_INSTALLED } from './InstallerStore';
import { HdcService, SERVER_PORT } from '../services/HdcService';
import { TrayDevice, TrayState } from '../services/TrayState';
import { CachedApps, DeviceCache } from '../services/DeviceCache';
import { StoreInfo, StoreInfoService } from '../services/StoreInfoService';
import { DeviceControl, Screenshot } from '../services/DeviceControl';
import { FileBrowser, LogSession } from './DeviceTools';
import { AppDataService } from '../services/AppDataService';
import { JsonFile } from '../common/JsonFile';
import { LocalShell } from '../services/LocalShell';

/** 应用列表筛选 */
export enum AppFilter {
  /** 非系统应用（默认） */
  USER = 'user',
  /** 调试签名的应用 */
  DEBUG = 'debug',
  SYSTEM = 'system',
  ALL = 'all'
}

export enum LoadState {
  IDLE = 'idle',
  LOADING = 'loading',
  READY = 'ready',
  ERROR = 'error'
}

/** 连接状态轮询间隔：发现未授权 → 已连接、断线等变化 */
const POLL_INTERVAL_MS: number = 5000;
/** 摘要全量重取的间隔（其余时候只补缺失的） */
const FULL_SYNC_MS: number = 10 * 60 * 1000;
/** 每条 shell 处理的应用数：约 60ms 一个，一批约 1.5 秒，期间其他 hdc 命令要排队 */
const SUMMARY_BATCH: number = 25;
const STORE_FLUSH_MS: number = 400;
const CONNECT_TIMEOUT_MS: number = 10000;
const DOMAIN: number = 0x0000;
const TAG: string = 'ShellStore';

/**
 * 主界面状态。
 *
 * 设备数据（概览、应用）全部经 hdc 获取；PC 本机也通过 127.0.0.1:<调试端口> 连接。
 * 一台设备可以同时有 USB 与无线两条连接（按 UDID 对应），USB 在线时优先走 USB。
 * 在 PC 上安装 HAP 走本机 bm（不在本 store 里）。
 */
@ObservedV2
export class ShellStore {
  @Trace devices: DeviceInfo[] = [];
  /** 空字符串 = 显示「连接设备」页 */
  @Trace currentDeviceId: string = '';
  @Trace section: Feature = Feature.OVERVIEW;
  @Trace connecting: boolean = false;
  /** 「连接设备」跟手面板 */
  @Trace connectSheetVisible: boolean = false;
  /** 面板从哪里打开（侧栏行 / 标题栏按钮），各自绑定、箭头指向触发位置 */
  @Trace connectSource: string = 'sidebar';
  /** 设置半模态 */
  @Trace settingsSheetVisible: boolean = false;
  /** 本次运行中的截图（所有设备，新的在前） */
  @Trace screenshots: Screenshot[] = [];
  @Trace shooting: boolean = false;
  @Trace screenUnavailable: Map<string, string> = new Map<string, string>();
  @Trace previewShots: Map<string, Screenshot> = new Map<string, Screenshot>();
  /** 当前设备的日志与文件浏览（切换设备时重置） */
  readonly logs: LogSession = new LogSession();
  readonly files: FileBrowser = new FileBrowser();
  /** 调试应用沙箱的文件浏览（半模态） */
  readonly appFiles: FileBrowser = new FileBrowser();
  @Trace appFilesVisible: boolean = false;
  /** 调试应用数据占用：包名 → "8.1M" */
  @Trace appDataSizes: Map<string, string> = new Map<string, string>();
  @Trace connectError: string = '';
  @Trace overviews: Map<string, DeviceOverview> = new Map<string, DeviceOverview>();
  @Trace overviewState: LoadState = LoadState.IDLE;
  @Trace overviewError: string = '';
  @Trace apps: AppInfo[] = [];
  @Trace appsState: LoadState = LoadState.IDLE;
  @Trace appsError: string = '';
  /** 后台同步进度（空 = 空闲）：列表已显示，摘要 / 图标仍在补 */
  @Trace appsSyncing: string = '';
  @Trace query: string = '';
  @Trace appFilter: AppFilter = AppFilter.USER;
  @Trace currentBundle: string = '';
  @Trace detailState: LoadState = LoadState.IDLE;
  @Trace detailError: string = '';
  /** 正在执行的操作名（卸载、清缓存…），用于禁用按钮并显示进度 */
  @Trace busyAction: string = '';
  @Trace toast: string = '';

  private filesDir: string = '';
  private cacheDir: string = '';
  /** 本次运行中已从设备刷新过概览的目标（其余显示的是缓存） */
  private overviewFresh: Set<string> = new Set<string>();
  private overviewLoadingId: string = '';
  private connectSeq: number = 0;
  private pollTimer: number = -1;
  private polling: boolean = false;
  /** 应用列表属于哪台设备，切换设备时据此丢弃旧结果 */
  private appsTarget: string = '';
  private appsFullSyncAt: number = 0;
  /** 每次刷新 / 切换设备递增，旧的后台同步据此停下 */
  private appsSyncToken: number = 0;
  private storeFlushTimer: number = -1;
  private pendingStore: Map<string, StoreInfo> = new Map<string, StoreInfo>();
  /** 设备 id → UDID：把同一台设备的 USB 与无线连接合并成一条 */
  private udids: Map<string, string> = new Map<string, string>();
  /** 已作为独立设备加入、但还没取到 UDID 的 USB 序列号（未授权时取不到） */
  private usbPendingUdid: Set<string> = new Set<string>();
  /** 最近一次 `list targets` 的结果 */
  private lastStates: Map<string, ConnState> = new Map<string, ConnState>();

  /**
   * 当前设备可用的分区（侧栏与悬浮页签共用）：本机（PC）只显示本机用得上的；
   * 没有设备时只留概览与签名；远程设备显示全部。设置固定在标题栏，不在其中。
   */
  visibleFeatures(): FeatureInfo[] {
    const device: DeviceInfo | undefined = this.devices.find((item: DeviceInfo) => item.id === this.currentDeviceId);
    return FEATURES.filter((info: FeatureInfo) => {
      if (info.section === Feature.SETTINGS) {
        return false;
      }
      if (info.section === Feature.SIGNING || info.section === Feature.OVERVIEW) {
        return true;
      }
      if (device === undefined) {
        return false;
      }
      return device.kind !== DeviceKind.PC || info.availableOnPc;
    });
  }

  /** 本应用缓存目录（工具页的临时文件） */
  get cachePath(): string {
    return this.cacheDir;
  }

  get filesPath(): string {
    return this.filesDir;
  }

  @Computed
  get currentDevice(): DeviceInfo | undefined {
    return this.devices.find((device: DeviceInfo) => device.id === this.currentDeviceId);
  }

  /** 当前设备用于 hdc 的连接目标（USB 优先）；没有设备为空 */
  get currentTarget(): string {
    return this.targetOf(this.currentDeviceId);
  }

  targetOf(id: string): string {
    return this.devices.find((device: DeviceInfo) => device.id === id)?.target ?? '';
  }

  @Computed
  get currentOverview(): DeviceOverview | undefined {
    return this.overviews.get(this.currentDeviceId);
  }

  @Computed
  get sectionInfo(): FeatureInfo {
    return FEATURES.find((info: FeatureInfo) => info.section === this.section) ?? FEATURES[0];
  }

  /** 当前设备上该分区是否可用：设置总可用；其余需要设备已连接，PC 只提供部分分区 */
  @Computed
  get sectionAvailable(): boolean {
    return this.availableNow();
  }

  /**
   * 当前设备上该分区是否可用：设置总可用；其余需要设备已连接，PC 只提供部分分区。
   * 不经过 @Computed：刚改完 devices 的同一时刻，@Computed 读到的可能还是旧值。
   */
  private availableNow(): boolean {
    return this.availableFor(this.section);
  }

  /** 指定分区在当前设备上是否可用（悬浮页签的各页用） */
  availableFor(section: Feature): boolean {
    // 设置与签名管理不依赖设备
    if (section === Feature.SETTINGS || section === Feature.SIGNING) {
      return true;
    }
    const device: DeviceInfo | undefined = this.devices.find((item: DeviceInfo) => item.id === this.currentDeviceId);
    if (device === undefined || device.state !== ConnState.CONNECTED) {
      return false;
    }
    const info: FeatureInfo = FEATURES.find((item: FeatureInfo) => item.section === section) ?? FEATURES[0];
    return device.kind !== DeviceKind.PC || info.availableOnPc;
  }


  @Computed
  get visibleApps(): AppInfo[] {
    const keyword: string = this.query.trim().toLowerCase();
    return this.apps.filter((app: AppInfo) => {
      if (!ShellStore.matchesFilter(app, this.appFilter)) {
        return false;
      }
      if (keyword.length === 0) {
        return true;
      }
      return app.label.toLowerCase().includes(keyword) || app.bundleName.toLowerCase().includes(keyword);
    });
  }

  @Computed
  get currentApp(): AppInfo | undefined {
    return this.apps.find((app: AppInfo) => app.bundleName === this.currentBundle);
  }

  // ---- 生命周期 ----

  /** 读取记住的设备并后台重连；开始轮询连接状态 */
  start(filesDir: string, cacheDir: string): void {
    this.filesDir = filesDir;
    this.cacheDir = cacheDir;
    const savedList: SavedDevice[] = DeviceService.loadSaved(filesDir).filter((saved: SavedDevice) =>
      !(saved.id === 'open' && saved.usb === 'open' && saved.wifi.length === 0));
    this.devices = savedList.map((saved: SavedDevice): DeviceInfo => {
      if (saved.udid !== undefined && saved.udid.length > 0) {
        this.udids.set(saved.id, saved.udid);
      }
      return ShellStore.deviceOf(saved.id, saved.usb, saved.wifi, saved.name, saved.kind, ConnState.OFFLINE, false);
    });
    // 概览先用缓存，连接后后台刷新
    const overviews: Map<string, DeviceOverview> = new Map<string, DeviceOverview>();
    this.devices.forEach((device: DeviceInfo) => {
      const cached: DeviceOverview | undefined = DeviceCache.loadOverview(device.id);
      if (cached !== undefined) {
        overviews.set(device.id, cached);
        if (cached.udid.length > 0) {
          this.udids.set(device.id, cached.udid);
        }
      }
    });
    this.overviews = overviews;
    if (this.devices.length > 0) {
      this.currentDeviceId = this.devices[0].id;
    }
    // 安装器装完后刷新本机的应用列表
    emitter.on(EVENT_INSTALLED, (event: emitter.EventData) => {
      const bundleName: string = (event.data?.['bundleName'] as string | undefined) ?? '';
      void this.onInstalled(bundleName);
    });
    void this.pollStates();
    this.pollTimer = setInterval(() => {
      void this.pollStates();
    }, POLL_INTERVAL_MS);
  }

  stop(): void {
    emitter.off(EVENT_INSTALLED);
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  // ---- 设备 ----

  /** 「连接设备」入口：打开半模态 */
  showConnectPage(source: string = 'sidebar'): void {
    this.connectError = '';
    this.connectSource = source;
    this.connectSheetVisible = true;
  }

  closeConnectSheet(): void {
    if (this.connecting) {
      this.cancelConnect();
    }
    this.connectSheetVisible = false;
  }

  cancelConnect(): void {
    this.connectSeq++;
    this.connecting = false;
    this.connectError = '';
  }

  /** 空输入自动识别本机；也支持手动指定远程 IP:端口。 */
  async connect(input: string): Promise<void> {
    if (this.connecting) {
      return;
    }
    const seq: number = ++this.connectSeq;
    this.connecting = true;
    this.connectError = '';
    try {
      const target: string = input.trim().length === 0 ? await LocalShell.localDebugTarget() :
        ShellStore.normalizeTarget(input);
      if (seq !== this.connectSeq) {
        return;
      }
      if (target.length === 0) {
        this.connectError = '请输入有效的「IP:端口」（端口 1-65535），或留空连接本机';
        return;
      }
      const state: ConnState = await this.withTimeout(
        HdcService.getInstance().connect(target),
        CONNECT_TIMEOUT_MS,
        `连接 ${target} 超时：请确认 IP、端口正确且已开启无线调试`
      );
      if (seq !== this.connectSeq) {
        return;
      }
      if (state === ConnState.OFFLINE) {
        this.connectError = `无法连接 ${target}：请确认已开启开发者模式与无线调试，且端口正确`;
        return;
      }
      const udid: string = state === ConnState.CONNECTED ? await this.fetchUdid(target) : '';
      if (seq !== this.connectSeq) {
        return;
      }
      const id: string = this.upsertWifi(target, state, udid);
      this.selectDevice(id);
      this.connectSheetVisible = false;
      if (state === ConnState.UNAUTHORIZED) {
        this.toast = '请在设备上点击「信任」以允许调试';
      } else {
        await this.loadOverview(id);
      }
    } catch (err) {
      if (seq === this.connectSeq) {
        this.connectError = (err as Error).message ?? String(err);
      }
    } finally {
      if (seq === this.connectSeq) {
        this.connecting = false;
      }
    }
  }

  /** 删除设备：清理本地状态与缓存并断开无线连接；USB 仍插着的话，下次轮询会作为新设备重新出现 */
  async removeDevice(id: string): Promise<void> {
    const device: DeviceInfo | undefined = this.devices.find((item: DeviceInfo) => item.id === id);
    if (device === undefined) {
      return;
    }
    this.devices = this.devices.filter((item: DeviceInfo) => item.id !== id);
    this.udids.delete(id);
    this.overviewFresh.delete(id);
    this.screenUnavailable.delete(id);
    this.discardPreviewShot(id);
    if (this.overviews.has(id)) {
      const nextOverviews: Map<string, DeviceOverview> = new Map<string, DeviceOverview>(this.overviews);
      nextOverviews.delete(id);
      this.overviews = nextOverviews;
    }
    if (device.usb.length > 0) {
      this.usbPendingUdid.delete(device.usb);
      this.lastStates.delete(device.usb);
    }
    if (device.wifi.length > 0) {
      this.lastStates.delete(device.wifi);
    }
    DeviceCache.remove(id);
    this.persistDevices();
    this.writeTrayState();
    if (this.currentDeviceId === id) {
      if (this.devices.length > 0) {
        this.selectDevice(this.devices[0].id);
      } else {
        this.clearCurrentDevice();
      }
    }
    this.toast = `已删除 ${device.name}`;
    if (device.wifi.length > 0) {
      await this.disconnectStaleWifi(device.wifi);
    }
  }

  selectDevice(id: string): void {
    if (this.currentDeviceId === id) {
      return;
    }
    this.currentDeviceId = id;
    this.currentBundle = '';
    this.query = '';
    this.apps = [];
    this.appsState = LoadState.IDLE;
    this.appsTarget = '';
    this.appsSyncToken++;
    this.appsSyncing = '';
    this.logs.stop();
    this.onSectionShown();
  }

  selectSection(section: Feature): void {
    this.section = section;
    this.onSectionShown();
  }

  async refreshCurrent(): Promise<void> {
    if (this.section === Feature.OVERVIEW) {
      await this.loadOverview(this.currentDeviceId);
    } else if (this.section === Feature.APPS) {
      await this.refreshApps(true);
    }
  }

  async loadOverview(id: string): Promise<void> {
    const device: DeviceInfo | undefined = this.devices.find((item: DeviceInfo) => item.id === id);
    if (device === undefined || device.state !== ConnState.CONNECTED) {
      hilog.info(DOMAIN, TAG, 'overview %{public}s skipped: state=%{public}s', id, device?.state ?? 'none');
      return;
    }
    if (this.overviewLoadingId === id) {
      return;
    }
    const target: string = device.target;
    this.overviewLoadingId = id;
    this.overviewState = LoadState.LOADING;
    this.overviewError = '';
    try {
      const overview: DeviceOverview = await DeviceService.fetchOverview(target);
      if (!this.devices.some((item: DeviceInfo) => item.id === id)) {
        return;
      }
      const next: Map<string, DeviceOverview> = new Map<string, DeviceOverview>(this.overviews);
      next.set(id, overview);
      this.overviews = next;
      this.overviewFresh.add(id);
      DeviceCache.saveOverview(id, overview);
      // 远程设备：顺带截一张屏幕预览（本机不截，避免把自己的桌面拍进来）
      if (!id.startsWith('127.0.0.1:') && this.latestShot(id) === undefined) {
        void this.captureScreenshot(id);
      }
      // 设备名、类型以设备自报为准
      const name: string = overview.productName.length > 0 ? overview.productName : overview.model;
      this.devices = this.devices.map((item: DeviceInfo) => item.id === id ? ShellStore.deviceOf(id, item.usb,
        item.wifi, name.length > 0 ? name : item.name,
        overview.deviceType.length > 0 ? DeviceService.kindOf(overview.deviceType) : item.kind, item.state,
        item.usb.length > 0 && item.target === item.usb) : item);
      this.persistDevices();
      if (this.currentDeviceId === id) {
        this.overviewState = LoadState.READY;
      }
      this.mergeSameDevice(id, overview.udid);
    } catch (err) {
      if (this.devices.some((item: DeviceInfo) => item.id === id) && this.currentDeviceId === id) {
        this.overviewError = (err as Error).message ?? String(err);
        hilog.warn(DOMAIN, TAG, 'overview %{public}s failed: %{public}s', id, this.overviewError);
        this.overviewState = LoadState.ERROR;
      }
    } finally {
      if (this.overviewLoadingId === id) {
        this.overviewLoadingId = '';
      }
    }
  }

  // ---- 应用 ----

  /**
   * 增量刷新应用列表：
   * 1. 先显示缓存；
   * 2. `bm dump -a -l`（约 0.4 秒）比对出新增 / 卸载的应用，立即更新列表；
   * 3. 只给缺摘要的应用补版本等信息（full 或距上次全量超过 FULL_SYNC_MS 时全部重取），分批、边取边显示；
   * 4. 最后补应用市场图标。
   */
  async refreshApps(full: boolean = false): Promise<void> {
    const id: string = this.currentDeviceId;
    const target: string = this.currentTarget;
    if (target.length === 0) {
      return;
    }
    if (this.appsSyncing.length > 0 && !full) {
      return;
    }
    const token: number = ++this.appsSyncToken;
    const alive = (): boolean => token === this.appsSyncToken && this.currentDeviceId === id;
    if (this.appsTarget !== id) {
      const cached: CachedApps = DeviceCache.loadApps(id);
      this.apps = cached.apps.map((app: AppInfo) => ShellStore.withStore(app));
      this.appsFullSyncAt = cached.fullSyncAt;
      this.appsTarget = id;
    }
    this.appsError = '';
    this.appsState = this.apps.length > 0 ? LoadState.READY : LoadState.LOADING;
    this.appsSyncing = '正在比对应用列表';
    try {
      const listed: AppInfo[] = await AppService.list(target);
      if (!alive()) {
        return;
      }
      const previous: Map<string, AppInfo> = new Map<string, AppInfo>();
      this.apps.forEach((app: AppInfo) => previous.set(app.bundleName, app));
      this.apps = listed.map((item: AppInfo) => {
        const old: AppInfo | undefined = previous.get(item.bundleName);
        if (old === undefined) {
          return ShellStore.withStore(item);
        }
        const merged: AppInfo = AppService.copy(old);
        merged.label = item.label;
        return merged;
      });
      this.appsState = LoadState.READY;
      if (this.currentBundle.length > 0 && this.currentApp === undefined) {
        this.currentBundle = '';
      }
      this.saveAppsCache();

      const startedAt: number = Date.now();
      const fullDue: boolean = full || startedAt - this.appsFullSyncAt > FULL_SYNC_MS;
      // 用户应用优先
      const pending: string[] = this.apps
        .filter((app: AppInfo) => fullDue || !app.summaryLoaded)
        .sort((a: AppInfo, b: AppInfo) => Number(a.isSystem) - Number(b.isSystem))
        .map((app: AppInfo) => app.bundleName);
      for (let i = 0; i < pending.length; i += SUMMARY_BATCH) {
        this.appsSyncing = `正在同步应用信息 ${i}/${pending.length}`;
        const summaries: AppSummary[] = await AppService.fetchSummaries(target, pending.slice(i, i + SUMMARY_BATCH));
        if (!alive()) {
          return;
        }
        this.applySummaries(summaries);
        this.saveAppsCache();
      }
      if (fullDue) {
        this.appsFullSyncAt = startedAt;
        this.saveAppsCache();
      }

      this.appsSyncing = '正在获取应用图标';
      const storeTargets: string[] = this.apps
        .filter((app: AppInfo) => app.signType !== SignType.DEBUG)
        .map((app: AppInfo) => app.bundleName);
      await StoreInfoService.getInstance().refresh(storeTargets, (bundleName: string, info: StoreInfo) => {
        if (alive()) {
          this.queueStoreInfo(bundleName, info);
        }
      });
      if (alive()) {
        this.flushStoreInfo();
        this.saveAppsCache();
      }
    } catch (err) {
      if (alive()) {
        const message: string = (err as Error).message ?? String(err);
        hilog.warn(DOMAIN, TAG, 'apps sync %{public}s failed: %{public}s', target, message);
        if (this.apps.length === 0) {
          this.appsError = message;
          this.appsState = LoadState.ERROR;
        } else {
          this.toast = `刷新应用列表失败：${message}`;
        }
      }
    } finally {
      if (token === this.appsSyncToken) {
        this.appsSyncing = '';
      }
    }
  }

  private async onInstalled(bundleName: string): Promise<void> {
    if (this.currentDeviceId.startsWith('127.0.0.1:') && this.appsTarget === this.currentDeviceId) {
      await this.refreshApps();
      if (bundleName.length > 0) {
        void this.refreshBundles([bundleName]);
      }
    }
  }

  /** 只刷新指定应用的摘要（安装 / 卸载后） */
  async refreshBundles(bundles: string[]): Promise<void> {
    const id: string = this.currentDeviceId;
    try {
      const summaries: AppSummary[] = await AppService.fetchSummaries(this.currentTarget, bundles);
      if (this.currentDeviceId === id) {
        this.applySummaries(summaries);
        this.saveAppsCache();
      }
    } catch (_) {
      // 下次刷新再补
    }
  }

  selectApp(bundleName: string): void {
    this.currentBundle = bundleName;
    void this.loadDetail(bundleName);
  }

  async loadDetail(bundleName: string): Promise<void> {
    const target: string = this.currentTarget;
    const app: AppInfo | undefined = this.apps.find((item: AppInfo) => item.bundleName === bundleName);
    if (app === undefined || app.detailLoaded) {
      this.detailState = LoadState.READY;
      return;
    }
    this.detailState = LoadState.LOADING;
    this.detailError = '';
    try {
      const detail: AppInfo = await AppService.loadDetail(target, app);
      this.replaceApp(detail);
      if (this.currentBundle === bundleName) {
        this.detailState = LoadState.READY;
      }
    } catch (err) {
      if (this.currentBundle === bundleName) {
        this.detailError = (err as Error).message ?? String(err);
        this.detailState = LoadState.ERROR;
      }
    }
  }

  async launch(app: AppInfo): Promise<void> {
    await this.runAction('启动', async () => {
      await AppService.launch(this.currentTarget, app);
    });
    void this.reloadDetail(app.bundleName);
  }

  async forceStop(app: AppInfo): Promise<void> {
    await this.runAction('强制停止', async () => {
      await AppService.forceStop(this.currentTarget, app.bundleName);
      this.toast = `已停止 ${app.label}`;
    });
    void this.reloadDetail(app.bundleName);
  }

  /** 重新读取详情（运行状态等） */
  async reloadDetail(bundleName: string): Promise<void> {
    const app: AppInfo | undefined = this.apps.find((item: AppInfo) => item.bundleName === bundleName);
    if (app === undefined) {
      return;
    }
    const stale: AppInfo = AppService.copy(app);
    stale.detailLoaded = false;
    this.replaceApp(stale);
    await this.loadDetail(bundleName);
  }

  /** 概览「快速访问」：在文件页打开指定目录 */
  openFolder(path: string): void {
    this.files.attach(this.currentTarget);
    void this.files.open(path);
    this.selectSection(Feature.FILES);
  }

  // ---- 调试应用的数据 ----

  async loadAppDataSize(bundleName: string): Promise<void> {
    try {
      const size: string = await AppDataService.size(this.currentTarget, bundleName);
      const next: Map<string, string> = new Map<string, string>(this.appDataSizes);
      next.set(bundleName, size.length > 0 ? size : '—');
      this.appDataSizes = next;
    } catch (_) {
      // 不是调试应用 / 设备断开
    }
  }

  openAppFiles(app: AppInfo): void {
    this.appFiles.attachApp(this.currentTarget, app.bundleName);
    this.appFilesVisible = true;
  }

  async exportAppData(app: AppInfo): Promise<void> {
    await this.runAction('导出数据', async () => {
      const path: string = await AppDataService.exportAll(this.currentTarget, app.bundleName, this.cacheDir);
      this.toast = `已导出到「下载/鸿蒙调试助手/${path.substring(path.lastIndexOf('/') + 1)}」`;
    });
  }

  /** localTgz：已复制进本应用沙箱的数据包 */
  async importAppData(app: AppInfo, localTgz: string): Promise<void> {
    await this.runAction('导入数据', async () => {
      await AppDataService.importAll(this.currentTarget, app.bundleName, localTgz);
      this.toast = `已导入 ${app.label} 的数据`;
    });
    void this.loadAppDataSize(app.bundleName);
  }

  async cleanCache(app: AppInfo): Promise<void> {
    await this.runAction('清除缓存', async () => {
      await AppService.cleanCache(this.currentTarget, app.bundleName);
      this.toast = `已清除 ${app.label} 的缓存`;
    });
  }

  async uninstall(app: AppInfo, keepData: boolean): Promise<void> {
    await this.runAction('卸载', async () => {
      await AppService.uninstall(this.currentTarget, app.bundleName, keepData);
      this.apps = this.apps.filter((item: AppInfo) => item.bundleName !== app.bundleName);
      if (this.currentBundle === app.bundleName) {
        this.currentBundle = '';
      }
      this.toast = `已卸载 ${app.label}`;
    });
  }

  private applySummaries(summaries: AppSummary[]): void {
    if (summaries.length === 0) {
      return;
    }
    const byName: Map<string, AppSummary> = new Map<string, AppSummary>();
    summaries.forEach((item: AppSummary) => byName.set(item.bundleName, item));
    this.apps = this.apps.map((app: AppInfo) => {
      const summary: AppSummary | undefined = byName.get(app.bundleName);
      if (summary === undefined) {
        return app;
      }
      const next: AppInfo = AppService.copy(app);
      next.summaryLoaded = true;
      next.versionName = summary.versionName;
      next.versionCode = summary.versionCode;
      next.vendor = summary.vendor;
      next.installSource = summary.installSource;
      next.removable = summary.removable;
      // 不可卸载的都按系统应用处理（预装但可卸载的，例如浏览器，算用户应用）
      next.isSystem = summary.isSystem || !summary.removable;
      next.signType = summary.signType;
      next.installTime = summary.installTime;
      next.updateTime = summary.updateTime;
      // 版本变了，旧详情作废
      if (app.detailLoaded && app.versionCode !== summary.versionCode) {
        next.detailLoaded = false;
      }
      return next;
    });
  }

  /** 应用市场信息逐个返回，攒一会儿再一次性更新列表，避免频繁重绘 */
  private queueStoreInfo(bundleName: string, info: StoreInfo): void {
    this.pendingStore.set(bundleName, info);
    if (this.storeFlushTimer < 0) {
      this.storeFlushTimer = setTimeout(() => {
        this.flushStoreInfo();
      }, STORE_FLUSH_MS);
    }
  }

  private flushStoreInfo(): void {
    if (this.storeFlushTimer >= 0) {
      clearTimeout(this.storeFlushTimer);
      this.storeFlushTimer = -1;
    }
    if (this.pendingStore.size === 0) {
      return;
    }
    const pending: Map<string, StoreInfo> = this.pendingStore;
    this.pendingStore = new Map<string, StoreInfo>();
    this.apps = this.apps.map((app: AppInfo) => {
      const info: StoreInfo | undefined = pending.get(app.bundleName);
      return info === undefined ? app : ShellStore.applyStore(app, info);
    });
  }

  private saveAppsCache(): void {
    if (this.appsTarget.length > 0) {
      DeviceCache.saveApps(this.appsTarget, this.apps, this.appsFullSyncAt);
    }
  }

  private static matchesFilter(app: AppInfo, filter: AppFilter): boolean {
    switch (filter) {
      case AppFilter.USER:
        return !app.isSystem;
      case AppFilter.DEBUG:
        return app.signType === SignType.DEBUG;
      case AppFilter.SYSTEM:
        return app.isSystem;
      default:
        return true;
    }
  }

  /** 套用已缓存的应用市场信息（不发请求） */
  private static withStore(app: AppInfo): AppInfo {
    const info: StoreInfo | undefined = StoreInfoService.getInstance().get(app.bundleName);
    return info === undefined ? app : ShellStore.applyStore(app, info);
  }

  private static applyStore(app: AppInfo, info: StoreInfo): AppInfo {
    const next: AppInfo = AppService.copy(app);
    next.iconUrl = info.found ? info.iconUrl : '';
    next.developer = info.found ? info.developer : '';
    next.category = info.found ? info.category : '';
    next.storeVersion = info.found ? info.version : '';
    return next;
  }

  // ---- 设备控制 ----

  /** 截图按设备 id 归类（Screenshot.target 存的是设备 id） */
  latestShot(id: string): Screenshot | undefined {
    if (this.screenUnavailable.has(id)) {
      return undefined;
    }
    return this.previewShots.get(id) ?? this.screenshots.find((shot: Screenshot) => shot.target === id);
  }

  async captureScreenshot(id: string = this.currentDeviceId, previewOnly: boolean = false): Promise<Screenshot | undefined> {
    const target: string = this.targetOf(id);
    if (target.length === 0 || this.shooting) {
      return undefined;
    }
    this.shooting = true;
    try {
      const shot: Screenshot = await DeviceControl.screenshot(target, this.cacheDir);
      this.screenUnavailable.delete(id);
      shot.target = id;
      const previous: Screenshot | undefined = this.previewShots.get(id);
      if (previous !== undefined && !this.screenshots.some((item: Screenshot) => item.path === previous.path)) {
        JsonFile.remove(previous.path);
      }
      this.previewShots.set(id, shot);
      if (!previewOnly) {
        this.screenshots = [shot].concat(this.screenshots);
      }
      return shot;
    } catch (err) {
      const message: string = (err as Error).message ?? String(err);
      hilog.warn(DOMAIN, TAG, 'screenshot %{public}s failed: %{public}s', target, message);
      const connected: boolean = this.devices.find((device: DeviceInfo) => device.id === id)?.state === ConnState.CONNECTED;
      const hint: string = connected ? '请解锁设备后重新获取屏幕' : '设备已断开，请重新连接后获取屏幕';
      this.screenUnavailable.set(id, hint);
      this.toast = hint;
      return undefined;
    } finally {
      this.shooting = false;
    }
  }

  removeScreenshot(shot: Screenshot): void {
    if (this.previewShots.get(shot.target)?.path === shot.path) {
      this.previewShots.delete(shot.target);
    }
    this.screenshots = this.screenshots.filter((item: Screenshot) => item.path !== shot.path);
    JsonFile.remove(shot.path);
  }

  async reboot(id: string): Promise<void> {
    await this.runAction('重启', async () => {
      await DeviceControl.reboot(this.targetOf(id));
      this.toast = '设备正在重启，稍后会自动重新连接';
    });
  }

  async shutdown(id: string): Promise<void> {
    await this.runAction('关机', async () => {
      await DeviceControl.shutdown(this.targetOf(id));
      this.toast = '已发送关机指令';
    });
  }

  notImplemented(action: string): void {
    this.toast = `${action}：将在后续阶段接入`;
  }

  // ---- 内部 ----

  /** 进入分区时按需加载数据 */
  private onSectionShown(): void {
    if (!this.availableNow()) {
      return;
    }
    if (this.section === Feature.OVERVIEW && !this.overviewFresh.has(this.currentDeviceId) &&
      this.overviewState !== LoadState.LOADING) {
      void this.loadOverview(this.currentDeviceId);
    } else if (this.section === Feature.APPS) {
      // 差量比对很便宜（约 0.4 秒），每次进入都做；正在同步时自动跳过
      void this.refreshApps();
    }
  }

  /**
   * 同步设备状态（启动时自动连接、掉线后自动重连、USB 插拔都靠这里）：
   * - 新出现的 USB 设备按 UDID 并入已有设备（同一台手机的无线连接），否则作为新设备加入；
   * - 无线连接掉线时重新 tconn（USB 在线时不必）；未授权的只等用户在设备上点「信任」；
   * - 每台设备的连接目标：USB 在线优先 USB，否则无线。
   */
  private async pollStates(): Promise<void> {
    if (this.polling) {
      return;
    }
    this.polling = true;
    try {
      const hdc: HdcService = HdcService.getInstance();
      const states: Map<string, ConnState> = await hdc.targets();
      this.lastStates = states;
      const usbKeys: string[] = Array.from(states.keys()).filter((key: string) => HdcService.isUsbTarget(key));
      for (const serial of usbKeys) {
        const state: ConnState = states.get(serial) ?? ConnState.OFFLINE;
        if (!this.devices.some((device: DeviceInfo) => device.usb === serial)) {
          await this.attachUsb(serial, state);
        } else if (state === ConnState.CONNECTED && (this.usbPendingUdid.has(serial) ||
          !this.udids.has(this.devices.find((device: DeviceInfo) => device.usb === serial)?.id ?? serial))) {
          await this.matchPendingUsb(serial);
        }
      }
      for (const device of this.devices.slice()) {
        const usbUp: boolean = device.usb.length > 0 && states.get(device.usb) === ConnState.CONNECTED;
        if (device.wifi.length === 0 || usbUp || states.has(device.wifi)) {
          continue;
        }
        try {
          const nextState: ConnState = await hdc.connect(device.wifi);
          const stillUsingWifi: boolean = this.devices.some((item: DeviceInfo) =>
            item.id === device.id && item.wifi === device.wifi);
          if (!stillUsingWifi) {
            if (nextState !== ConnState.OFFLINE) {
              void this.disconnectStaleWifi(device.wifi);
            }
            continue;
          }
          states.set(device.wifi, nextState);
        } catch (err) {
          hilog.warn(DOMAIN, TAG, 'reconnect %{public}s failed: %{public}s', device.wifi, (err as Error).message);
        }
      }
      this.applyStates();
      // 首次识别失败的连接会继续重试，不依赖用户点开概览才能合并。
      for (const device of this.devices.slice()) {
        if (device.state === ConnState.CONNECTED && !this.udids.has(device.id)) {
          this.mergeSameDevice(device.id, await this.fetchUdid(device.target));
        }
      }
      const current: DeviceInfo | undefined = this.currentDevice;
      if (current !== undefined && current.kind !== DeviceKind.PC && current.state === ConnState.CONNECTED &&
        (this.section === Feature.OVERVIEW || this.section === Feature.SCREENSHOT)) {
        await this.captureScreenshot(current.id, true);
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'poll states failed: %{public}s', (err as Error).message);
    } finally {
      this.polling = false;
      this.writeTrayState();
    }
  }

  /** 按最近的 hdc 目标状态更新各设备的状态与连接目标 */
  private applyStates(): void {
    const states: Map<string, ConnState> = this.lastStates;
    let changed: boolean = false;
    let currentChanged: boolean = false;
    const next: DeviceInfo[] = this.devices.map((device: DeviceInfo) => {
      const usbState: ConnState = device.usb.length > 0 ? states.get(device.usb) ?? ConnState.OFFLINE : ConnState.OFFLINE;
      const wifiState: ConnState = device.wifi.length > 0 ? states.get(device.wifi) ?? ConnState.OFFLINE :
        ConnState.OFFLINE;
      const state: ConnState = usbState === ConnState.CONNECTED || wifiState === ConnState.CONNECTED ?
        ConnState.CONNECTED :
        (usbState === ConnState.UNAUTHORIZED || wifiState === ConnState.UNAUTHORIZED ? ConnState.UNAUTHORIZED :
          ConnState.OFFLINE);
      const updated: DeviceInfo = ShellStore.deviceOf(device.id, device.usb, device.wifi, device.name, device.kind,
        state, usbState === ConnState.CONNECTED);
      if (updated.state === ConnState.CONNECTED && device.state !== ConnState.CONNECTED) {
        this.screenUnavailable.delete(device.id);
      }
      if (updated.state === device.state && updated.target === device.target &&
        updated.transport === device.transport) {
        return device;
      }
      changed = true;
      if (device.id === this.currentDeviceId && updated.state === ConnState.CONNECTED) {
        currentChanged = true;
      }
      return updated;
    });
    if (changed) {
      this.devices = next;
    }
    if (currentChanged) {
      this.onSectionShown();
    }
  }

  /** 新插入的 USB 设备：已授权就取 UDID 找对应的已有设备，找不到（或未授权）先作为独立设备加入 */
  private async attachUsb(serial: string, state: ConnState): Promise<void> {
    const udid: string = state === ConnState.CONNECTED ? await this.fetchUdid(serial) : '';
    const owner: DeviceInfo | undefined = udid.length > 0 ? this.devices.find((device: DeviceInfo) =>
      device.usb.length === 0 && this.udids.get(device.id) === udid) : undefined;
    if (owner !== undefined) {
      hilog.info(DOMAIN, TAG, 'usb %{public}s attached to %{public}s', serial, owner.id);
      this.devices = this.devices.map((device: DeviceInfo) => device.id === owner.id ? ShellStore.deviceOf(device.id,
        serial, device.wifi, device.name, device.kind, device.state, false) : device);
    } else {
      this.devices = this.devices.concat([ShellStore.deviceOf(serial, serial, '', serial, DeviceKind.PHONE,
        state, false)]);
      if (udid.length > 0) {
        this.udids.set(serial, udid);
      } else {
        this.usbPendingUdid.add(serial);
      }
      if (this.currentDeviceId.length === 0) {
        this.selectDevice(serial);
      }
    }
    this.persistDevices();
  }

  /** 先以未授权状态加入的 USB 设备授权后：取 UDID，是已有设备的就合并过去 */
  private async matchPendingUsb(serial: string): Promise<void> {
    const udid: string = await this.fetchUdid(serial);
    if (udid.length === 0) {
      return;
    }
    this.usbPendingUdid.delete(serial);
    const device: DeviceInfo | undefined = this.devices.find((item: DeviceInfo) => item.usb === serial);
    if (device !== undefined) {
      this.mergeSameDevice(device.id, udid);
    }
  }

  private async fetchUdid(target: string): Promise<string> {
    try {
      return await DeviceService.fetchUdid(target);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'udid %{public}s failed: %{public}s', target, (err as Error).message);
      return '';
    }
  }

  /** 记下设备的 UDID；同一 UDID 的多条设备合并到列表里靠前的那条（保留它的 id，优先保留在线的连接端点与较新的概览） */
  private mergeSameDevice(id: string, udid: string): void {
    if (udid.length === 0 || !this.devices.some((device: DeviceInfo) => device.id === id)) {
      return;
    }
    this.udids.set(id, udid);
    const same: DeviceInfo[] = this.devices.filter((device: DeviceInfo) => this.udids.get(device.id) === udid);
    if (same.length < 2) {
      this.persistDevices();
      return;
    }
    const keep: DeviceInfo = same[0];
    const usb: string = this.pickEndpoint(same, id, (device: DeviceInfo) => device.usb);
    const wifi: string = this.pickEndpoint(same, id, (device: DeviceInfo) => device.wifi);
    const source: DeviceInfo | undefined = same.find((device: DeviceInfo) => device.id === id);
    const useSourceMeta: boolean = source !== undefined && source.id !== keep.id && this.overviews.has(source.id);
    const nextName: string = useSourceMeta && source !== undefined && source.name.length > 0 ? source.name : keep.name;
    const nextKind: DeviceKind = useSourceMeta && source !== undefined ? source.kind : keep.kind;

    const nextOverviews: Map<string, DeviceOverview> = new Map<string, DeviceOverview>(this.overviews);
    let overviewsChanged: boolean = false;
    const sourceOverview: DeviceOverview | undefined = source !== undefined ? nextOverviews.get(source.id) : undefined;
    if (useSourceMeta && sourceOverview !== undefined) {
      nextOverviews.set(keep.id, sourceOverview);
      DeviceCache.saveOverview(keep.id, sourceOverview);
      if (source !== undefined && this.overviewFresh.has(source.id)) {
        this.overviewFresh.add(keep.id);
      }
      overviewsChanged = true;
    }

    const staleWifis: string[] = [];
    if (keep.wifi.length > 0 && keep.wifi !== wifi) {
      staleWifis.push(keep.wifi);
      this.lastStates.delete(keep.wifi);
    }
    const removed: Set<string> = new Set<string>();
    same.slice(1).forEach((device: DeviceInfo) => {
      if (device.wifi.length > 0 && device.wifi !== wifi && !staleWifis.includes(device.wifi)) {
        staleWifis.push(device.wifi);
        this.lastStates.delete(device.wifi);
      }
      if (!this.previewShots.has(keep.id)) {
        const shot: Screenshot | undefined = this.previewShots.get(device.id);
        if (shot !== undefined) {
          shot.target = keep.id;
          this.previewShots.set(keep.id, shot);
          this.previewShots.delete(device.id);
        }
      }
      this.discardPreviewShot(device.id);
      this.overviewFresh.delete(device.id);
      this.screenUnavailable.delete(device.id);
      if (nextOverviews.delete(device.id)) {
        overviewsChanged = true;
      }
      removed.add(device.id);
      this.udids.delete(device.id);
      DeviceCache.remove(device.id);
    });
    if (overviewsChanged) {
      this.overviews = nextOverviews;
    }
    hilog.info(DOMAIN, TAG, 'merged %{public}d connection(s) into %{public}s', removed.size, keep.id);
    this.devices = this.devices
      .filter((device: DeviceInfo) => !removed.has(device.id))
      .map((device: DeviceInfo) => device.id === keep.id ?
        ShellStore.deviceOf(keep.id, usb, wifi, nextName, nextKind, keep.state, false) : device);
    this.applyStates();
    this.persistDevices();
    this.writeTrayState();
    if (removed.has(this.currentDeviceId)) {
      this.selectDevice(keep.id);
    }
    staleWifis.forEach((oldWifi: string) => {
      void this.disconnectStaleWifi(oldWifi);
    });
  }

  /** 给托盘面板（扩展进程）和安装器的共享状态 */
  private writeTrayState(): void {
    if (this.filesDir.length === 0) {
      return;
    }
    TrayState.write(this.filesDir, {
      updatedAt: Date.now(),
      hdcReady: HdcService.getInstance().serverReady,
      hdcPort: SERVER_PORT,
      devices: this.devices.map((device: DeviceInfo): TrayDevice => {
        const overview: DeviceOverview | undefined = this.overviews.get(device.id);
        return {
          id: device.id,
          target: device.target,
          name: device.name,
          kind: device.kind,
          state: device.state,
          udid: overview?.udid ?? this.udids.get(device.id) ?? '',
          apiVersion: Number(overview?.apiVersion ?? '0') || 0
        };
      })
    });
  }

  /** 手动连接的无线 / 本机目标：已在某台设备上（同地址或同 UDID）就沿用并更新无线地址，否则新建；返回设备 id */
  private upsertWifi(target: string, state: ConnState, udid: string = ''): string {
    this.lastStates.set(target, state);
    let existing: DeviceInfo | undefined = this.devices.find((device: DeviceInfo) => device.wifi === target);
    if (existing === undefined && udid.length > 0) {
      existing = this.devices.find((device: DeviceInfo) => this.udids.get(device.id) === udid);
    }
    if (existing === undefined) {
      const local: boolean = target.startsWith('127.0.0.1:');
      this.devices = this.devices.concat([ShellStore.deviceOf(target, '', target, local ? '本机' : target,
        local ? DeviceKind.PC : DeviceKind.PHONE, state, false)]);
      if (udid.length > 0) {
        this.udids.set(target, udid);
      }
    } else {
      if (udid.length > 0) {
        this.udids.set(existing.id, udid);
      }
      if (existing.wifi !== target) {
        const oldWifi: string = existing.wifi;
        const ownerId: string = existing.id;
        this.devices = this.devices.map((device: DeviceInfo) => device.id === ownerId ?
          ShellStore.deviceOf(device.id, device.usb, target, device.name, device.kind, device.state,
            device.usb.length > 0 && device.target === device.usb) : device);
        if (oldWifi.length > 0) {
          this.lastStates.delete(oldWifi);
          void this.disconnectStaleWifi(oldWifi);
        }
      }
    }
    this.applyStates();
    this.persistDevices();
    this.writeTrayState();
    return existing?.id ?? target;
  }

  private pickEndpoint(same: DeviceInfo[], preferredId: string, getter: (device: DeviceInfo) => string): string {
    let best: string = '';
    let bestScore: number = -1;
    for (const device of same) {
      const endpoint: string = getter(device);
      if (endpoint.length === 0) {
        continue;
      }
      const state: ConnState = this.lastStates.get(endpoint) ?? ConnState.OFFLINE;
      let score: number = state === ConnState.CONNECTED ? 4 : (state === ConnState.UNAUTHORIZED ? 2 : 0);
      if (device.id === preferredId) {
        score += 1;
      }
      if (score > bestScore) {
        bestScore = score;
        best = endpoint;
      }
    }
    return best;
  }

  private async disconnectStaleWifi(target: string): Promise<void> {
    try {
      await HdcService.getInstance().disconnect(target);
    } catch (_) {
      // 断开失败不影响设备列表更新
    }
  }

  private clearCurrentDevice(): void {
    this.currentDeviceId = '';
    this.currentBundle = '';
    this.query = '';
    this.apps = [];
    this.appsState = LoadState.IDLE;
    this.appsTarget = '';
    this.appsSyncToken++;
    this.appsSyncing = '';
    this.overviewState = LoadState.IDLE;
    this.overviewError = '';
    this.logs.stop();
  }

  private discardPreviewShot(id: string): void {
    const shot: Screenshot | undefined = this.previewShots.get(id);
    if (shot !== undefined) {
      this.previewShots.delete(id);
      if (!this.screenshots.some((item: Screenshot) => item.path === shot.path)) {
        JsonFile.remove(shot.path);
      }
    }
  }

  private persistDevices(): void {
    if (this.filesDir.length === 0) {
      return;
    }
    DeviceService.save(this.filesDir, this.devices.map((device: DeviceInfo): SavedDevice => {
      return {
        id: device.id,
        usb: device.usb,
        wifi: device.wifi,
        name: device.name,
        kind: device.kind,
        udid: this.udids.get(device.id) ?? ''
      };
    }));
  }

  private async runAction(name: string, action: () => Promise<void>): Promise<void> {
    if (this.busyAction.length > 0) {
      return;
    }
    this.busyAction = name;
    try {
      await action();
    } catch (err) {
      this.toast = `${name}失败：${(err as Error).message ?? String(err)}`;
    } finally {
      this.busyAction = '';
    }
  }

  private replaceApp(detail: AppInfo): void {
    this.apps = this.apps.map((app: AppInfo) => app.bundleName === detail.bundleName ? detail : app);
  }

  private withTimeout<T>(task: Promise<T>, ms: number, message: string): Promise<T> {
    let timer: number = -1;
    const timeout: Promise<T> = new Promise<T>((_resolve: (value: T) => void, reject: (reason?: Error) => void) => {
      timer = setTimeout(() => {
        reject(new Error(message));
      }, ms);
    });
    return Promise.race([task, timeout]).finally(() => {
      if (timer >= 0) {
        clearTimeout(timer);
      }
    });
  }

  private static normalizeTarget(input: string): string {
    const value: string = input.trim();
    if (/^\d{1,5}$/.test(value)) {
      const port: number = Number(value);
      return port >= 1 && port <= 65535 ? `127.0.0.1:${port}` : '';
    }
    if (!/^[A-Za-z0-9.\-]+:\d{1,5}$/.test(value)) {
      return '';
    }
    const sep: number = value.lastIndexOf(':');
    const port: number = Number(value.substring(sep + 1));
    return port >= 1 && port <= 65535 ? value : '';
  }

  /** usbUp：USB 连接在线，此时连接目标用 USB；否则用无线（没有无线时仍记 USB 序列号） */
  private static deviceOf(id: string, usb: string, wifi: string, name: string, kind: DeviceKind, state: ConnState,
    usbUp: boolean): DeviceInfo {
    const target: string = usb.length > 0 && (usbUp || wifi.length === 0) ? usb : (wifi.length > 0 ? wifi : id);
    let transport: string = `无线 ${wifi}`;
    if (wifi.startsWith('127.0.0.1:')) {
      transport = `本机 · 端口 ${wifi.substring(wifi.indexOf(':') + 1)}`;
    } else if (target === usb) {
      transport = wifi.length > 0 ? `USB（另有无线 ${wifi}）` : 'USB';
    }
    return {
      id: id,
      target: target,
      usb: usb,
      wifi: wifi,
      name: name,
      kind: kind,
      state: state,
      transport: transport,
      model: '',
      osVersion: '',
      apiVersion: 0
    };
  }

}
