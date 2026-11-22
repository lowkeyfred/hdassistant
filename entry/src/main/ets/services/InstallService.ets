import { coreAppModulesAsync, coreHapMetaAsync, corePackAppAsync, execFileOnceAsync } from 'libhdc_napi.so';
import { deviceInfo } from '@kit.BasicServicesKit';
import { Environment, fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { JsonFile } from '../common/JsonFile';
import { AccountService, DevEcoSession, LoginPresenter } from './AccountService';
import { HdcService } from './HdcService';
import { LocalShell, ShellResult } from './LocalShell';
import { SigningMaterial, SigningService, TargetDevice } from './SigningService';
import { TrayDevice, TrayState } from './TrayState';

const DOMAIN: number = 0x0000;
const TAG: string = 'InstallService';
const SELF_BUNDLE: string = 'com.hdassistant.app';
const TOYBOX: string = '/system/bin/toybox';
const BM_INSTALL_TIMEOUT_MS: number = 300000;

/** hnp 包里的一个文件（已去掉第一级 <名字>_<版本>/ 目录） */
export interface HnpFileInfo {
  path: string;
  size: number;
  /** unix 权限位，如 0o755 */
  mode: number;
}

/** HAP 携带的 Native 软件包（hnp/<abi>/<package>） */
export interface HnpPackageInfo {
  package: string;
  /** public：命令装到 /data/service/hnp/bin，终端可直接使用；private：仅本应用使用 */
  type: string;
  /** .hnp 压缩包大小；HAP 里缺失时为 0 */
  size: number;
  name: string;
  version: string;
  /** 「命令 -> 源文件」 */
  links: string[];
  files: HnpFileInfo[];
}

/** coreHapMetaAsync 的结果 */
export interface HapMeta {
  /** 携带的 Native 软件包 */
  hnp: HnpPackageInfo[];
  bundleName: string;
  versionName: string;
  versionCode: number;
  minApiVersion: number;
  targetApiVersion: number;
  /** 入口 Ability，安装后「打开」用 */
  mainElement: string;
  permissions: string[];
  /** 需要写进 profile 的受限权限 */
  acl: string[];
  /** 解析出的应用名（取不到为空） */
  label: string;
  /** 解出到工作目录的图标文件（单层 / 分层），取不到为空 */
  icon: string;
  foreground: string;
  background: string;
}

/** 安装包里的一个模块：HAP（entry / feature）或应用内 HSP（shared） */
export interface AppModuleInfo {
  name: string;
  moduleType: string;
  path: string;
  /** 支持的设备类型（phone / tablet / 2in1…）；单个 HAP 时为空 = 不限 */
  deviceTypes: string[];
}

interface AppModulesResult {
  isApp: boolean;
  hasSignature: boolean;
  modules: AppModuleInfo[];
}

/** 已复制到沙箱并解析过的安装包（.hap 或拆开的 .app） */
export interface PreparedHap {
  hasSignature: boolean;
  workDir: string;
  /** 复制进沙箱的原始文件 */
  input: string;
  /** 要签名安装的模块，entry 在前；单个 HAP 时只有它自己 */
  modules: AppModuleInfo[];
  isApp: boolean;
  /** 用户目录里的原始路径（暂存签名包时优先放回同目录），不是用户目录则为空 */
  sourcePath: string;
  fileName: string;
  size: number;
  meta: HapMeta;
}

/** 安装目标：本机（bm）或经 hdc 连接的设备 */
export interface InstallTarget {
  /** 空 = 本机 */
  connectKey: string;
  name: string;
  /** 远程设备的 UDID（来自概览）；本机为空，自动获取 */
  udid: string;
  /** 远程设备的 API 版本；本机为 0 */
  apiVersion: number;
  /** 设备类型（phone / tablet / 2in1），.app 按它挑模块；空 = 不筛选 */
  deviceType: string;
}

export const LOCAL_TARGET: InstallTarget = {
  connectKey: '', name: '本机', udid: '', apiVersion: 0, deviceType: '2in1'
};

export interface InstallContext {
  resign?: boolean;
  filesDir: string;
  target: InstallTarget;
  /** 已连接的本机 hdc 目标（127.0.0.1:<端口>），读不到本机 UDID 时备用；没有则为空 */
  localTarget: string;
  /** 需要登录时显示登录界面 */
  presenter: LoginPresenter;
  /** 进度（一行一步） */
  log: (line: string) => void;
}

interface LocalDeviceRecord {
  udid: string;
  name: string;
}

/**
 * 在本机（PC）安装 HAP：解析 → 登录 → 签名材料 → 签名 → 暂存到用户目录 → 本机 bm install。
 *
 * bm 把路径交给系统包管理服务，它看不到应用沙箱，所以签名后的包必须暂存到用户目录（装完即删）：
 * 优先放在所选 HAP 的同目录，其次 <下载>/com.hdassistant.app。
 */
export class InstallService {
  /**
   * 立刻把文件复制进沙箱：文件管理器给的 URI 读权限只在本次拉起期间有效。
   */
  static async prepare(uri: string, cacheDir: string): Promise<PreparedHap> {
    const workDir: string = `${cacheDir}/install-${Date.now()}-${Math.floor(Math.random() * 1e6)}`;
    JsonFile.ensureDir(`${workDir}/icon`);
    try {
      const path: string = InstallService.pathOf(uri);
      // 签名工具按"输入文件后缀"决定要不要做代码签名（只认 hap / hsp / hqf，见
      // hapsigntool_cpp 的 CodeSigning::SUPPORT_FILE_FORM）。复制成 input.pkg 会让带原生库的
      // 包静默跳过代码签名，安装时报 9568393，所以保留原后缀。
      const lower: string = path.toLowerCase();
      const suffix: string = lower.endsWith('.hsp') ? '.hsp' : (lower.endsWith('.app') ? '.app' : '.hap');
      const input: string = `${workDir}/input${suffix}`;
      const size: number = InstallService.copyFromUri(uri, input);
      // .app：拆出各模块（HAP / 应用内 HSP）；应用名、图标、版本取 entry，权限、受限权限、hnp 合并所有模块
      const app: AppModulesResult = JSON.parse(await coreAppModulesAsync(input, `${workDir}/modules`)) as AppModulesResult;
      const modules: AppModuleInfo[] = app.isApp ? app.modules :
        [{ name: 'hap', moduleType: 'entry', path: input, deviceTypes: [] }];
      const meta: HapMeta = JSON.parse(await coreHapMetaAsync(modules[0].path, `${workDir}/icon`)) as HapMeta;
      for (const module of modules.slice(1)) {
        const other: HapMeta = JSON.parse(await coreHapMetaAsync(module.path, '')) as HapMeta;
        other.permissions.forEach((perm: string) => {
          if (!meta.permissions.includes(perm)) {
            meta.permissions.push(perm);
          }
        });
        other.acl.forEach((perm: string) => {
          if (!meta.acl.includes(perm)) {
            meta.acl.push(perm);
          }
        });
        meta.hnp = meta.hnp.concat(other.hnp);
      }
      return {
        hasSignature: app.hasSignature,
        workDir: workDir,
        input: input,
        modules: modules,
        isApp: app.isApp,
        sourcePath: path.startsWith('/storage/Users/') ? path : '',
        fileName: path.substring(path.lastIndexOf('/') + 1),
        size: size,
        meta: meta
      };
    } catch (err) {
      InstallService.removeTree(workDir);
      throw new Error(`无法读取安装包：${(err as Error).message ?? String(err)}`);
    }
  }

  static async install(hap: PreparedHap, ctx: InstallContext): Promise<void> {
    const log = (line: string): void => {
      hilog.info(DOMAIN, TAG, 'install %{public}s: %{public}s', hap.meta.bundleName, line);
      ctx.log(line);
    };
    const remote: boolean = ctx.target.connectKey.length > 0;
    if (hap.hasSignature && !ctx.resign) {
      log('检测到已有签名，直接安装（由设备校验签名，不登录、不重新签名）');
      await InstallService.installPackage(hap.input, hap, ctx);
      return;
    }
    const device: TargetDevice | undefined = remote ?
      { udid: ctx.target.udid, name: InstallService.agcDeviceName(ctx.target.name, ctx.target.udid) } :
      await InstallService.localDevice(ctx.filesDir, ctx.localTarget);
    if (device === undefined || device.udid.length === 0) {
      throw new Error(remote ? '没有目标设备的 UDID：请先在概览页刷新一次设备信息' :
        '无法获取本机 UDID：请开启无线调试，在主窗口点击「连接本机」并确认信任后重试');
    }
    const cached: SigningMaterial | undefined = SigningService.cachedMaterial(ctx.filesDir,
      hap.meta.bundleName, hap.meta.acl, device.udid);
    if (cached !== undefined) {
      log('使用有效期内的本地签名配置，无需登录');
      try {
        await InstallService.signAndInstall(hap, ctx, cached, log);
        return;
      } catch (err) {
        const message: string = err instanceof Error ? err.message : String(err);
        if (!InstallService.signatureFailure(message)) {
          throw err instanceof Error ? err : new Error(message);
        }
        log('本地签名配置被拒绝，重新申请配置后重试一次');
        const current: DevEcoSession | undefined = AccountService.getInstance().current;
        if (current !== undefined) {
          SigningService.deleteProfile(ctx.filesDir, current.userId, hap.meta.bundleName);
        }
      }
    }
    log('需要新的签名配置，检查华为开发者账号');
    const session: DevEcoSession = await AccountService.getInstance().ensure(ctx.presenter);
    const material: SigningMaterial = await SigningService.ensureMaterial(ctx.filesDir, session,
      hap.meta.bundleName, hap.meta.acl, device, log);
    await InstallService.signAndInstall(hap, ctx, material, log);
  }

  static signatureFailure(message: string): boolean {
    return /签名|证书|[Pp]rofile|[Pp]rovision|[Ss]ignature|[Cc]ertificate|9568320|9568393|9568448/.test(message);
  }

  private static async signAndInstall(hap: PreparedHap, ctx: InstallContext, material: SigningMaterial,
    log: (line: string) => void): Promise<void> {
    const modules: AppModuleInfo[] = InstallService.modulesFor(hap, ctx.target.deviceType);
    const signedDir: string = `${hap.workDir}/signed`;
    JsonFile.ensureDir(signedDir);
    const signed: string[] = [];
    for (const module of modules) {
      const name: string = module.path.substring(module.path.lastIndexOf('/') + 1);
      log(modules.length > 1 ? `签名 ${name}` : '签名');
      const output: string = `${signedDir}/${hap.isApp ? name : 'signed.hap'}`;
      await SigningService.sign(material, module.path, output);
      signed.push(output);
    }
    // .app：签完各模块后按 pack.info 回包，再对 APP 整包签一次（bm 安装 .app 会校验 APP 签名）
    let pkg: string = signed[0];
    if (hap.isApp) {
      const packed: string = `${signedDir}/app-unsigned.app`;
      await corePackAppAsync(hap.input, signed, packed);
      pkg = `${signedDir}/signed.app`;
      log('签名 APP 包');
      await SigningService.sign(material, packed, pkg);
    }
    await InstallService.installPackage(pkg, hap, ctx);
  }

  private static async installPackage(pkg: string, hap: PreparedHap, ctx: InstallContext): Promise<void> {
    if (ctx.target.connectKey.length > 0) {
      ctx.log(`安装到 ${ctx.target.name}`);
      await InstallService.hdcInstall([pkg], ctx.target.connectKey);
    } else {
      ctx.log('安装到本机');
      await InstallService.bmInstall([pkg], hap.sourcePath, hap.meta.bundleName);
    }
  }

  /** .app 只装支持目标设备类型的模块；没有适用的 entry 时报错 */
  static modulesFor(hap: PreparedHap, deviceType: string): AppModuleInfo[] {
    if (!hap.isApp || deviceType.length === 0) {
      return hap.modules;
    }
    const fit: AppModuleInfo[] = hap.modules.filter((module: AppModuleInfo) =>
      module.deviceTypes.length === 0 || module.deviceTypes.includes(deviceType));
    if (fit.length === 0 || fit[0].moduleType !== 'entry') {
      throw new Error(`这个安装包没有适用于 ${deviceType} 设备的模块`);
    }
    return fit;
  }

  /** 经 hdc 安装：hdc server 子进程与本应用同沙箱，直接读工作目录里的签名包 */
  private static async hdcInstall(signed: string[], connectKey: string): Promise<void> {
    const output: string = await HdcService.getInstance().install(connectKey, signed);
    hilog.info(DOMAIN, TAG, 'hdc install: %{public}s', output);
    const text: string = output.toLowerCase();
    if (text.includes('successfully') && !text.includes('[fail]')) {
      return;
    }
    throw new Error(InstallService.explainBmError(output, -1));
  }

  /** AGC 设备名只接受字母数字等：用设备名 + UDID 前缀 */
  private static agcDeviceName(name: string, udid: string): string {
    const safe: string = name.replace(/[^A-Za-z0-9_-]/g, '-').replace(/-+/g, '-').replace(/^-|-$/g, '');
    return `hda-${safe.length > 0 ? safe.substring(0, 24) : 'device'}-${udid.substring(0, 6)}`;
  }

  static cleanup(hap: PreparedHap): void {
    InstallService.removeTree(hap.workDir);
  }

  /** 清理上次中断（例如崩溃）留下的工作目录；只在没有安装任务时调用 */
  static sweepStale(cacheDir: string): void {
    try {
      for (const name of fs.listFileSync(cacheDir)) {
        if (name.startsWith('install-')) {
          InstallService.removeTree(`${cacheDir}/${name}`);
        }
      }
    } catch (_) {
      // 缓存目录不可读：忽略
    }
  }

  /**
   * 本机 UDID 与设备名：读到后永久缓存；拿不到返回 undefined。
   * 应用读不到本机 UDID（bm get --udid 要系统权限）时，用主窗口连接的本机：概览里已有的 UDID，
   * 或经它的 hdc 连接再取一次（安装器、CLI 通道与主窗口不同进程，靠 tray-state.json 共享）。
   */
  static async localDevice(filesDir: string, localTarget: string = ''): Promise<TargetDevice | undefined> {
    const recordPath: string = `${filesDir}/local-device.json`;
    const saved: LocalDeviceRecord | undefined = JsonFile.read<LocalDeviceRecord>(recordPath);
    if (saved !== undefined && saved.udid.length > 0) {
      return saved;
    }
    const local: TrayDevice | undefined = TrayState.read(filesDir)?.devices.find((device: TrayDevice) =>
      device.id.startsWith('127.0.0.1:'));
    if (localTarget.length === 0 && local !== undefined && local.state === 'connected') {
      localTarget = local.target;
    }
    let udid: string = local?.udid ?? '';
    if (udid.length === 0) {
      udid = InstallService.findUdid((await LocalShell.bm(['get', '--udid'])).output);
    }
    if (udid.length === 0) {
      try {
        localTarget = await LocalShell.localDebugTarget();
        await HdcService.getInstance().connect(localTarget);
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'local debug discovery failed: %{public}s', JSON.stringify(err));
      }
    }
    if (udid.length === 0 && localTarget.length > 0) {
      try {
        udid = InstallService.findUdid(await HdcService.getInstance().shell(localTarget, 'bm get --udid'));
      } catch (_) {
        // hdc 不可用
      }
    }
    if (udid.length === 0) {
      return undefined;
    }
    const model: string = (deviceInfo.productModel ?? '').replace(/[^A-Za-z0-9_-]/g, '-');
    const record: LocalDeviceRecord = {
      udid: udid,
      name: model.length > 0 ? `hda-${model}` : `hda-${udid.substring(0, 8)}`
    };
    try {
      JsonFile.write(recordPath, record);
    } catch (_) {
      // 下次再存
    }
    return record;
  }

  /**
   * 签名包暂存到用户目录（系统安装服务看不到应用沙箱），再 bm install -p <文件> [<文件>...]。
   * bm 不认"目录"形态（目录会报 9568269 文件路径无效），所以逐个包文件传；暂存文件名保留
   * .hap / .app 后缀，bm 靠它区分包类型。
   */
  private static async bmInstall(signed: string[], sourcePath: string, bundleName: string): Promise<void> {
    const dirs: string[] = [];
    if (sourcePath.length > 0 && sourcePath.lastIndexOf('/') > 0) {
      dirs.push(sourcePath.substring(0, sourcePath.lastIndexOf('/')));
    }
    try {
      dirs.push(`${Environment.getUserDownloadDir()}/${SELF_BUNDLE}`);
    } catch (_) {
      // 没有下载目录权限
    }
    const errors: string[] = [];
    for (const dir of dirs) {
      const staged: string[] = [];
      try {
        JsonFile.ensureDir(dir);
        signed.forEach((file: string, index: number) => {
          const name: string = file.substring(file.lastIndexOf('/') + 1);
          const target: string = `${dir}/.hda-install-${Date.now()}-${index}-${bundleName}-${name}`;
          fs.copyFileSync(file, target);
          staged.push(target);
        });
      } catch (err) {
        InstallService.removeStaged(staged);
        errors.push(`${dir}：${(err as Error).message}`);
        continue;
      }
      try {
        // bm 进程与本应用视角不同，放宽为可读
        await execFileOnceAsync(TOYBOX, ['chmod', '644'].concat(staged), 10000);
        const result: ShellResult = await LocalShell.bm(['install', '-r', '-p'].concat(staged), BM_INSTALL_TIMEOUT_MS);
        hilog.info(DOMAIN, TAG, 'bm install code=%{public}d: %{public}s', result.code, result.output);
        const text: string = result.output.toLowerCase();
        if (text.includes('success') && !text.includes('fail') && !text.includes('error')) {
          return;
        }
        // 只有路径不可见才换下一个目录，其他错误直接报告
        if (!text.includes('9568269') && !text.includes('file path invalid')) {
          throw new Error(InstallService.explainBmError(result.output, result.code));
        }
        errors.push(`${dir}：${result.output}`);
      } finally {
        InstallService.removeStaged(staged);
      }
    }
    throw new Error(`没有可供系统安装服务读取的暂存目录：\n${errors.join('\n')}`);
  }

  /** 常见 bm 错误给出可操作的说明，原始输出附在后面 */
  private static explainBmError(output: string, code: number): string {
    const text: string = output.toLowerCase();
    let hint: string = '';
    if (text.includes('sign info inconsistent') || text.includes('signature') && text.includes('inconsistent')) {
      hint = '本机已安装同包名、但签名不同的应用（例如应用市场版本或其他电脑签名的版本），需要先卸载它';
    } else if (text.includes('downgrade') || text.includes('version code')) {
      hint = '安装包的版本号低于已安装的版本，不能降级安装';
    } else if (text.includes('permission') && text.includes('grant')) {
      hint = '应用申请的权限无法授予，可能用到了需要特殊审批的权限';
    } else if (text.includes('developer mode') || text.includes('developermode')) {
      hint = '需要在设置中打开开发者模式';
    } else if (text.includes('older sdk') || text.includes('9568297') || text.includes('api version') ||
      text.includes('compatible')) {
      hint = '安装包要求的系统版本高于本机';
    }
    const raw: string = output.length > 0 ? output : `bm 退出码 ${code}`;
    return hint.length > 0 ? `${hint}\n${raw}` : raw;
  }

  /** 返回复制的字节数 */
  private static copyFromUri(uri: string, dest: string): number {
    const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      fs.copyFileSync(file.fd, dest);
      return fs.statSync(file.fd).size;
    } finally {
      fs.closeSync(file);
    }
  }

  private static pathOf(uri: string): string {
    try {
      return uri.startsWith('file://') ? new fileUri.FileUri(uri).path : uri;
    } catch (_) {
      return uri;
    }
  }

  private static findUdid(output: string): string {
    const match: RegExpMatchArray | null = output.match(/\b[0-9A-Fa-f]{64}\b/);
    return match !== null ? match[0] : '';
  }

  private static removeTree(path: string): void {
    try {
      fs.rmdirSync(path);
    } catch (_) {
      // 缓存目录，系统也会清理
    }
  }

  /** 删除暂存的包文件（removeTree 是 rmdir，删不掉有内容的文件） */
  private static removeStaged(files: string[]): void {
    files.forEach((file: string) => {
      try {
        fs.unlinkSync(file);
      } catch (_) {
        // 装完即删，失败留给系统清理
      }
    });
  }
}
