/** 设备类型：决定图标与可用功能（PC 本机只承担安装 HAP） */
export enum DeviceKind {
  PC = 'pc',
  PHONE = 'phone',
  TABLET = 'tablet'
}

/** 连接状态：所有设备（含本机 127.0.0.1:<端口>）都经 hdc 连接 */
export enum ConnState {
  CONNECTED = 'connected',
  UNAUTHORIZED = 'unauthorized',
  OFFLINE = 'offline'
}

export interface DeviceInfo {
  /** 设备标识：首次出现时的连接目标（无线 ip:port、本机 127.0.0.1:port 或 USB 序列号），之后不变 */
  id: string;
  /** 当前用于 hdc 的连接目标：USB 在线时优先 USB，否则无线 */
  target: string;
  /** USB 连接（hdc 连接键 = 设备序列号），没有为空 */
  usb: string;
  /** 无线 / 本机连接（ip:port），没有为空 */
  wifi: string;
  name: string;
  kind: DeviceKind;
  state: ConnState;
  /** 连接方式说明，如「本机」「USB」「无线 192.168.1.8:5555」 */
  transport: string;
  model: string;
  osVersion: string;
  apiVersion: number;
}

/** 概览页数据：来自 hdc shell 的 param get / meminfo / df */
export interface DeviceOverview {
  productName: string;
  model: string;
  brand: string;
  deviceType: string;
  softwareVersion: string;
  osFullName: string;
  apiVersion: string;
  cpuAbi: string;
  /** CPU 核心数，取不到为 0 */
  cpuCores: number;
  manufacturer: string;
  /** 安全补丁日期 */
  securityPatch: string;
  kernel: string;
  hardwareVersion: string;
  udid: string;
  memTotalKb: number;
  memAvailableKb: number;
  storageTotal: string;
  storageUsed: string;
  storagePercent: number;
}

/** A 栏的功能分区 */
export enum Feature {
  OVERVIEW = 'overview',
  APPS = 'apps',
  FILES = 'files',
  SCREENSHOT = 'screenshot',
  LOGS = 'logs',
  SIGNING = 'signing',
  SETTINGS = 'settings'
}

export interface FeatureInfo {
  section: Feature;
  title: string;
  symbol: Resource;
  /** PC 本机是否提供该功能（本机只做安装与签名，其余在文件管理等系统应用里完成） */
  availableOnPc: boolean;
}

export const FEATURES: FeatureInfo[] = [
  { section: Feature.OVERVIEW, title: '概览', symbol: $r('sys.symbol.info_circle'), availableOnPc: true },
  { section: Feature.APPS, title: '应用', symbol: $r('sys.symbol.square_grid_2x2'), availableOnPc: true },
  { section: Feature.FILES, title: '文件', symbol: $r('sys.symbol.folder'), availableOnPc: false },
  { section: Feature.SCREENSHOT, title: '截图与录屏', symbol: $r('sys.symbol.camera'), availableOnPc: false },
  { section: Feature.LOGS, title: '日志', symbol: $r('sys.symbol.doc_text'), availableOnPc: true },
  { section: Feature.SIGNING, title: '签名', symbol: $r('sys.symbol.key'), availableOnPc: true },
  { section: Feature.SETTINGS, title: '设置', symbol: $r('sys.symbol.gearshape'), availableOnPc: true }
];

export enum SignType {
  DEBUG = 'debug',
  RELEASE = 'release'
}

export interface AppInfo {
  bundleName: string;
  label: string;
  signType: SignType;
  /** 是否系统应用：列表阶段按包名粗判，摘要加载后以 bm dump 为准 */
  isSystem: boolean;

  /** 摘要（后台批量同步，随列表缓存）*/
  summaryLoaded: boolean;
  versionName: string;
  versionCode: number;
  vendor: string;
  installSource: string;
  removable: boolean;
  installTime: number;
  updateTime: number;

  /** 应用市场信息（按包名查询，永久缓存；系统内置 / 调试应用通常查不到）*/
  iconUrl: string;
  developer: string;
  category: string;
  /** 市场上的最新版本，与 versionName 不同即「可更新」*/
  storeVersion: string;

  /** 以下字段在详情加载（bm dump -n）后才有 */
  detailLoaded: boolean;
  /** AGC 分配的 appIdentifier；系统应用可能为空 */
  appIdentifier: string;
  permissions: string[];
  mainModule: string;
  mainAbility: string;
  targetVersion: number;
  /** 最低兼容 API（同 targetVersion 的编码） */
  minApiVersion: number;
  /** 如 "HarmonyOS 5.1.0.53" */
  compileSdk: string;
  cpuAbi: string;
  /** 以调试模式构建（debug 包） */
  debuggable: boolean;
  uid: number;
  modules: string[];
  abilityCount: number;
  extensionCount: number;
  /** 运行中的进程号，未运行为 0（随详情刷新） */
  pid: number;
}
