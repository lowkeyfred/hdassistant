import { AppInfo, SignType } from '../model/Models';
import { HdcService } from './HdcService';

/** `bm dump -a -l` 的一项 */
interface LabelEntry {
  bundleName?: string;
  label?: string;
}

interface DumpApplicationInfo {
  appProvisionType?: string;
  isSystemApp?: boolean;
  removable?: boolean;
  installSource?: string;
  apiCompatibleVersion?: number;
  compileSdkType?: string;
  compileSdkVersion?: string;
  cpuAbi?: string;
  debug?: boolean;
  uid?: number;
}

interface DumpHapModule {
  moduleName?: string;
  mainElementName?: string;
  abilityInfos?: Object[];
  extensionInfos?: Object[];
}

/** `bm dump -n <bundle>` 中用到的字段 */
interface DumpBundle {
  appIdentifier?: string;
  applicationInfo?: DumpApplicationInfo;
  entryModuleName?: string;
  hapModuleInfos?: DumpHapModule[];
  installTime?: number;
  updateTime?: number;
  isPreInstallApp?: boolean;
  reqPermissions?: string[];
  targetVersion?: number;
  versionCode?: number;
  versionName?: string;
}

const PID_MARK: string = '@@HDA_PID';
const BUNDLE_NAME_PATTERN: RegExp = /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/;

/** 列表阶段判断系统应用的包名前缀（粗判，详情以 isSystemApp / removable 为准） */
const SYSTEM_PREFIXES: string[] = ['com.huawei.', 'com.ohos.', 'ohos.', 'com.hmos.'];

export class AppServiceError extends Error {
  constructor(message: string) {
    super(message);
  }
}

/** 批量摘要的一项（bm dump -n 中挑出的字段） */
export interface AppSummary {
  bundleName: string;
  versionName: string;
  versionCode: number;
  vendor: string;
  installSource: string;
  removable: boolean;
  isSystem: boolean;
  signType: SignType;
  installTime: number;
  updateTime: number;
}

/** 摘要要的字段；grep 不用引号和正则（hdc 会改写引号），按缩进区分顶层 / applicationInfo */
const SUMMARY_KEYS: string[] = ['versionName', 'versionCode', 'vendor', 'installSource', 'removable', 'isSystemApp',
  'appProvisionType', 'installTime', 'updateTime'];

/**
 * 设备上的应用（经 hdc shell，以 shell 身份执行 bm / aa，权限完整）。
 *
 * 应用内直接调 bm 只能安装：dump -a / -l 会被拒（"failed to get information…"），所以列表与管理一律走 hdc。
 * - 列表：`bm dump -a -l` 一次拿到全部包名 + 应用名（约 0.4 秒），用于差量比对；`bm dump -g` 给出调试应用。
 * - 摘要：版本 / 时间等需要逐个 `bm dump -n`（设备端约 60ms 一个），在一条 shell 里批量执行并只取需要的字段。
 * - 详情：选中时再完整 `bm dump -n`。
 */
export class AppService {
  static async list(target: string): Promise<AppInfo[]> {
    const labels: string = await AppService.shell(target, 'bm dump -a -l');
    const entries: LabelEntry[] = AppService.parseJsonArray(labels);
    const debug: Set<string> = AppService.parseBundleList(await AppService.shell(target, 'bm dump -g'));
    const apps: AppInfo[] = [];
    for (const entry of entries) {
      const bundleName: string = entry.bundleName ?? '';
      if (!BUNDLE_NAME_PATTERN.test(bundleName)) {
        continue;
      }
      const isDebug: boolean = debug.has(bundleName);
      apps.push(AppService.emptyApp(bundleName, entry.label ?? '', isDebug,
        !isDebug && SYSTEM_PREFIXES.some((prefix: string) => bundleName.startsWith(prefix))));
    }
    apps.sort((a: AppInfo, b: AppInfo) => a.label.localeCompare(b.label));
    return apps;
  }

  /** 在列表项基础上补齐详情 */
  static async loadDetail(target: string, app: AppInfo): Promise<AppInfo> {
    // 同一次 shell 顺带取运行状态（pidof 按进程名，主进程名即包名）
    const raw: string = await AppService.shell(target,
      `bm dump -n ${app.bundleName}; echo ${PID_MARK}; pidof ${app.bundleName}`);
    const mark: number = raw.lastIndexOf(PID_MARK);
    const output: string = mark >= 0 ? raw.substring(0, mark) : raw;
    const pidText: string = mark >= 0 ? raw.substring(mark + PID_MARK.length).trim() : '';
    const start: number = output.indexOf('{');
    if (start < 0) {
      throw new AppServiceError(AppService.firstLine(output));
    }
    let dump: DumpBundle;
    try {
      dump = JSON.parse(output.substring(start)) as DumpBundle;
    } catch (_) {
      throw new AppServiceError('无法解析 bm dump 输出');
    }
    const info: DumpApplicationInfo = dump.applicationInfo ?? {};
    const entryModule: string = dump.entryModuleName ?? '';
    const modules: DumpHapModule[] = dump.hapModuleInfos ?? [];
    const entry: DumpHapModule | undefined =
      modules.find((module: DumpHapModule) => module.moduleName === entryModule) ?? modules[0];
    const isSystem: boolean = info.isSystemApp === true || (dump.isPreInstallApp === true && info.removable === false);
    const detail: AppInfo = AppService.copy(app);
    detail.signType = info.appProvisionType === 'debug' ? SignType.DEBUG : SignType.RELEASE;
    detail.isSystem = isSystem;
    detail.summaryLoaded = true;
    detail.versionName = dump.versionName ?? '';
    detail.versionCode = dump.versionCode ?? 0;
    detail.installSource = info.installSource ?? '';
    detail.removable = info.removable !== false;
    detail.installTime = dump.installTime ?? 0;
    detail.updateTime = dump.updateTime ?? 0;
    detail.detailLoaded = true;
    detail.appIdentifier = dump.appIdentifier ?? '';
    detail.permissions = (dump.reqPermissions ?? []).slice().sort();
    detail.mainModule = entry?.moduleName ?? entryModule;
    detail.mainAbility = entry?.mainElementName ?? '';
    detail.targetVersion = dump.targetVersion ?? 0;
    detail.minApiVersion = info.apiCompatibleVersion ?? 0;
    detail.compileSdk = [info.compileSdkType ?? '', info.compileSdkVersion ?? ''].filter((p: string) => p.length > 0).join(' ');
    detail.cpuAbi = info.cpuAbi ?? '';
    detail.debuggable = info.debug === true;
    detail.uid = info.uid ?? 0;
    detail.modules = modules.map((module: DumpHapModule) => module.moduleName ?? '').filter((n: string) => n.length > 0);
    detail.abilityCount = modules.reduce((sum: number, module: DumpHapModule) => sum + (module.abilityInfos?.length ?? 0), 0);
    detail.extensionCount =
      modules.reduce((sum: number, module: DumpHapModule) => sum + (module.extensionInfos?.length ?? 0), 0);
    detail.pid = Number(pidText.split(/\s+/)[0]) || 0;
    return detail;
  }

  /** 浅拷贝（ArkTS 不支持对象展开）；数组字段重新生成 */
  static copy(app: AppInfo): AppInfo {
    return {
      bundleName: app.bundleName,
      label: app.label,
      signType: app.signType,
      isSystem: app.isSystem,
      summaryLoaded: app.summaryLoaded,
      versionName: app.versionName,
      versionCode: app.versionCode,
      vendor: app.vendor,
      installSource: app.installSource,
      removable: app.removable,
      installTime: app.installTime,
      updateTime: app.updateTime,
      iconUrl: app.iconUrl,
      developer: app.developer,
      category: app.category,
      storeVersion: app.storeVersion,
      detailLoaded: app.detailLoaded,
      appIdentifier: app.appIdentifier,
      permissions: app.permissions.slice(),
      mainModule: app.mainModule,
      mainAbility: app.mainAbility,
      targetVersion: app.targetVersion,
      minApiVersion: app.minApiVersion ?? 0,
      compileSdk: app.compileSdk ?? '',
      cpuAbi: app.cpuAbi ?? '',
      debuggable: app.debuggable ?? false,
      uid: app.uid ?? 0,
      modules: (app.modules ?? []).slice(),
      abilityCount: app.abilityCount ?? 0,
      extensionCount: app.extensionCount ?? 0,
      pid: app.pid ?? 0
    };
  }

  static async launch(target: string, app: AppInfo): Promise<void> {
    const output: string =
      await AppService.shell(target, `aa start -b ${app.bundleName} -m ${app.mainModule} -a ${app.mainAbility}`);
    // aa 失败时可能无输出且退出码为 0，这里只认明确的成功提示
    if (!output.toLowerCase().includes('successfully')) {
      throw new AppServiceError(output.length > 0 ? AppService.firstLine(output) : '设备未返回结果');
    }
  }

  static async forceStop(target: string, bundleName: string): Promise<void> {
    const output: string = await AppService.shell(target, `aa force-stop ${bundleName}`);
    if (!output.toLowerCase().includes('successfully')) {
      throw new AppServiceError(output.length > 0 ? AppService.firstLine(output) : '设备未返回结果');
    }
  }

  /** 卸载；keepData = 保留应用数据（bm uninstall -k） */
  static async uninstall(target: string, bundleName: string, keepData: boolean): Promise<void> {
    const output: string = await AppService.shell(target, `bm uninstall -n ${bundleName}${keepData ? ' -k' : ''}`);
    AppService.expectSuccess(output);
  }

  static async cleanCache(target: string, bundleName: string): Promise<void> {
    AppService.expectSuccess(await AppService.shell(target, `bm clean -n ${bundleName} -c`));
  }

  private static async shell(target: string, command: string): Promise<string> {
    return HdcService.getInstance().shell(target, command);
  }

  static emptyApp(bundleName: string, label: string, isDebug: boolean, isSystem: boolean): AppInfo {
    return {
      bundleName: bundleName,
      label: label.length > 0 ? label : bundleName,
      signType: isDebug ? SignType.DEBUG : SignType.RELEASE,
      isSystem: isSystem,
      summaryLoaded: false,
      versionName: '',
      versionCode: 0,
      vendor: '',
      installSource: '',
      removable: true,
      installTime: 0,
      updateTime: 0,
      iconUrl: '',
      developer: '',
      category: '',
      storeVersion: '',
      detailLoaded: false,
      appIdentifier: '',
      permissions: [],
      mainModule: '',
      mainAbility: '',
      targetVersion: 0,
      minApiVersion: 0,
      compileSdk: '',
      cpuAbi: '',
      debuggable: false,
      uid: 0,
      modules: [],
      abilityCount: 0,
      extensionCount: 0,
      pid: 0
    };
  }

  /** 批量取摘要：一次 shell 处理 bundles 里的全部应用 */
  static async fetchSummaries(target: string, bundles: string[]): Promise<AppSummary[]> {
    const names: string[] = bundles.filter((name: string) => BUNDLE_NAME_PATTERN.test(name));
    if (names.length === 0) {
      return [];
    }
    const grep: string = SUMMARY_KEYS.map((key: string) => `-e ${key}`).join(' ');
    const output: string = await AppService.shell(target,
      `for b in ${names.join(' ')}; do echo @@ $b; bm dump -n $b | grep ${grep}; done`);
    const result: AppSummary[] = [];
    for (const block of output.split('@@ ')) {
      const newline: number = block.indexOf('\n');
      if (newline < 0) {
        continue;
      }
      const name: string = block.substring(0, newline).trim();
      if (!names.includes(name)) {
        continue;
      }
      const top: Map<string, string> = new Map<string, string>();
      const info: Map<string, string> = new Map<string, string>();
      for (const line of block.substring(newline + 1).split('\n')) {
        const match: RegExpExecArray | null = /^( *)"(\w+)": *"?([^",]*)"?,?$/.exec(line.trimEnd());
        if (match === null) {
          continue;
        }
        // 顶层字段缩进 4，applicationInfo 里的缩进 8；更深的是模块信息，忽略
        const map: Map<string, string> | undefined = match[1].length === 4 ? top : match[1].length === 8 ? info : undefined;
        if (map !== undefined && !map.has(match[2])) {
          map.set(match[2], match[3]);
        }
      }
      if (top.size === 0 && info.size === 0) {
        continue;
      }
      const field = (key: string): string => top.get(key) ?? info.get(key) ?? '';
      result.push({
        bundleName: name,
        versionName: field('versionName'),
        versionCode: Number(field('versionCode')) || 0,
        vendor: field('vendor'),
        installSource: info.get('installSource') ?? '',
        removable: info.get('removable') !== 'false',
        isSystem: info.get('isSystemApp') === 'true',
        signType: info.get('appProvisionType') === 'debug' ? SignType.DEBUG : SignType.RELEASE,
        installTime: Number(top.get('installTime') ?? '0') || 0,
        updateTime: Number(top.get('updateTime') ?? '0') || 0
      });
    }
    return result;
  }

  private static parseJsonArray(output: string): LabelEntry[] {
    const start: number = output.indexOf('[');
    const end: number = output.lastIndexOf(']');
    if (start < 0 || end <= start) {
      throw new AppServiceError(AppService.firstLine(output));
    }
    try {
      return JSON.parse(output.substring(start, end + 1)) as LabelEntry[];
    } catch (_) {
      throw new AppServiceError('无法解析 bm dump -a -l 输出');
    }
  }

  /** `ID: 100:` 之后每行一个包名；只接受形如 a.b.c 的行 */
  private static parseBundleList(output: string): Set<string> {
    const names: Set<string> = new Set<string>();
    for (const line of output.split('\n')) {
      const name: string = line.trim();
      if (BUNDLE_NAME_PATTERN.test(name)) {
        names.add(name);
      }
    }
    return names;
  }

  private static expectSuccess(output: string): void {
    const text: string = output.toLowerCase();
    if (!text.includes('success') || text.includes('error') || text.includes('fail')) {
      throw new AppServiceError(output.length > 0 ? AppService.firstLine(output) : '设备未返回结果');
    }
  }

  private static firstLine(output: string): string {
    const text: string = output.trim();
    return text.length > 0 ? text.split('\n')[0] : '设备未返回结果';
  }
}
