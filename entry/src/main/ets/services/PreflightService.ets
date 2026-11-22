import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { AccountService, AccountState, AccountStatus } from './AccountService';
import { CredentialStore } from './CredentialStore';
import { InstallService, InstallTarget, PreparedHap } from './InstallService';
import { HdcService } from './HdcService';
import { ConnState } from '../model/Models';
import { LocalShell, ShellResult } from './LocalShell';
import { PermissionService } from './PermissionService';
import { MaterialStatus, SigningService, TargetDevice } from './SigningService';

export enum CheckState {
  RUNNING = 'running',
  OK = 'ok',
  /** 能继续，但需要注意（例如安装时会弹出登录） */
  NOTICE = 'notice',
  /** 无法安装 */
  FAIL = 'fail'
}

/** 检查项可附带的修复动作 */
export enum CheckAction {
  NONE = 'none',
  LOGIN = 'login',
  OPEN_SETTINGS = 'settings',
  RETRY = 'retry'
}

export interface CheckItem {
  id: string;
  title: string;
  state: CheckState;
  detail: string;
  action: CheckAction;
}

/**
 * 安装前检查（本机）。只读、不弹界面、不改任何材料；每项独立，单项出错不影响其他项。
 * FAIL 会阻止安装；NOTICE 表示安装过程中会自动处理（例如登录、重新申请签名配置）。
 */
export class PreflightService {
  static pending(target: InstallTarget): CheckItem[] {
    const running = (id: string, title: string): CheckItem =>
      PreflightService.item(id, title, CheckState.RUNNING, '正在检查…');
    const remote: CheckItem[] = [running('connection', '设备连接'), running('device', '设备标识')];
    const local: CheckItem[] = [running('bm', '本机安装服务'), running('storage', '用户文件读写'),
      running('device', '本机设备标识')];
    return [running('package', '安装包')]
      .concat(target.connectKey.length > 0 ? remote : local)
      .concat([running('account', '华为开发者账号'), running('signing', '签名配置')]);
  }

  /** 逐项检查，每完成一项回调一次 */
  static async run(context: common.UIAbilityContext, hap: PreparedHap, target: InstallTarget,
    onItem: (item: CheckItem) => void, resign: boolean = false): Promise<void> {
    const remote: boolean = target.connectKey.length > 0;
    onItem(PreflightService.checkPackage(hap, remote ? target.apiVersion : deviceInfo.sdkApiVersion));
    if (hap.hasSignature && !resign) {
      if (remote) {
        onItem(await PreflightService.checkConnection(target));
      } else {
        onItem(await PreflightService.checkBm());
        onItem(PreflightService.checkStorage(context));
      }
      onItem(PreflightService.item('device', remote ? '设备标识' : '本机设备标识', CheckState.OK,
        '直接安装无需申请设备 Profile'));
      onItem(PreflightService.item('account', '华为开发者账号', CheckState.OK, '直接安装无需登录'));
      onItem(PreflightService.item('signing', '签名配置', CheckState.OK,
        '检测到已有签名，将直接安装；有效性由设备校验，也可选择重新签名'));
      return;
    }
    let device: TargetDevice | undefined;
    if (remote) {
      onItem(await PreflightService.checkConnection(target));
      device = target.udid.length > 0 ? { udid: target.udid, name: target.name } : undefined;
      onItem(device !== undefined ?
        PreflightService.item('device', '设备标识', CheckState.OK, `UDID ${target.udid.substring(0, 12)}…`) :
        PreflightService.item('device', '设备标识', CheckState.FAIL, '没有设备 UDID：请先在主窗口的概览页刷新设备信息'));
    } else {
      onItem(await PreflightService.checkBm());
      onItem(PreflightService.checkStorage(context));
      device = await InstallService.localDevice(context.filesDir, '');
      onItem(device !== undefined ?
        PreflightService.item('device', '本机设备标识', CheckState.OK, `UDID ${device.udid.substring(0, 12)}…`) :
        PreflightService.item('device', '本机设备标识', CheckState.FAIL,
          '读不到本机 UDID：请开启无线调试并确认信任，再点击重新检查（端口自动识别）', CheckAction.RETRY));
    }
    const account: AccountStatus = await AccountService.getInstance().check(false);
    const cached: boolean = device !== undefined && SigningService.cachedMaterial(context.filesDir,
      hap.meta.bundleName, hap.meta.acl, device.udid) !== undefined;
    onItem(cached ? PreflightService.item('account', '华为开发者账号', CheckState.OK,
      '本地签名配置有效，无需登录或联网校验') : PreflightService.item('account', '华为开发者账号',
      CheckState.NOTICE, '需要申请签名配置时才检查登录'));
    onItem(PreflightService.signingItem(context.filesDir, hap, account, device));
  }

  static blocking(items: CheckItem[]): boolean {
    return items.some((item: CheckItem) => item.state === CheckState.FAIL);
  }

  private static checkPackage(hap: PreparedHap, api: number): CheckItem {
    const meta = hap.meta;
    const minApi: number = PreflightService.apiLevel(meta.minApiVersion);
    if (minApi > 0 && api > 0 && minApi > api) {
      return PreflightService.item('package', '安装包', CheckState.FAIL, `需要 API ${minApi}，目标设备为 API ${api}`);
    }
    const acl: string = meta.acl.length > 0 ? `，含 ${meta.acl.length} 项受限权限（自动写入签名配置）` : '';
    return PreflightService.item('package', '安装包', CheckState.OK,
      `${meta.versionName}（${meta.versionCode}），最低 API ${minApi > 0 ? minApi : '—'}${acl}`);
  }

  /**
   * 新格式 API 版本把系统版本与 API 号拼在一起，API 号是最后三位：
   * 6.1.1(24) → 60101024，26.0.0 → 260000026；旧格式直接是 API 号。
   * 系统只拦截 minAPIVersion 高于设备的包（9568297），targetAPIVersion 更高照常安装（已实测）。
   */
  static apiLevel(version: number): number {
    return version >= 1000 ? version % 1000 : version;
  }

  /** 远程设备：hdc 目标仍处于已连接（未授权 / 掉线都不能安装） */
  private static async checkConnection(target: InstallTarget): Promise<CheckItem> {
    try {
      const states: Map<string, ConnState> = await HdcService.getInstance().targets();
      const state: ConnState = states.get(target.connectKey) ?? ConnState.OFFLINE;
      if (state === ConnState.CONNECTED) {
        return PreflightService.item('connection', '设备连接', CheckState.OK, `${target.name}（${target.connectKey}）`);
      }
      return PreflightService.item('connection', '设备连接', CheckState.FAIL,
        state === ConnState.UNAUTHORIZED ? '设备未授权：请在设备上点击「信任」' : '设备已断开：请在主窗口重新连接',
        CheckAction.RETRY);
    } catch (err) {
      return PreflightService.item('connection', '设备连接', CheckState.FAIL, (err as Error).message ?? String(err),
        CheckAction.RETRY);
    }
  }

  /** bm 能执行：本应用有 ALLOW_USE_BM 且设备处于开发者模式 */
  private static async checkBm(): Promise<CheckItem> {
    const result: ShellResult = await LocalShell.bm(['help'], 10000);
    if (result.output.toLowerCase().includes('usage')) {
      return PreflightService.item('bm', '本机安装服务', CheckState.OK, '可用');
    }
    return PreflightService.item('bm', '本机安装服务', CheckState.FAIL,
      `无法调用 bm：请确认已打开开发者模式（${result.output.length > 0 ? result.output : `code ${result.code}`}）`);
  }

  /** 签名后的包要暂存到用户目录给系统安装服务读取 */
  private static checkStorage(context: common.UIAbilityContext): CheckItem {
    if (PermissionService.isGranted(context, 'ohos.permission.READ_WRITE_USER_FILE')) {
      return PreflightService.item('storage', '用户文件读写', CheckState.OK, '已授权');
    }
    return PreflightService.item('storage', '用户文件读写', CheckState.FAIL,
      '未授权：安装包需要暂存到用户目录，系统安装服务才能读取', CheckAction.OPEN_SETTINGS);
  }

  private static accountItem(status: AccountStatus): CheckItem {
    const name: string = status.nickName.length > 0 ? status.nickName : '华为开发者账号';
    switch (status.state) {
      case AccountState.VALID:
        return PreflightService.item('account', '华为开发者账号', CheckState.OK, `已登录：${name}`);
      case AccountState.REFRESHABLE:
        return PreflightService.item('account', '华为开发者账号', CheckState.OK, `${name}（登录将自动续期）`);
      case AccountState.UNKNOWN:
        return PreflightService.item('account', '华为开发者账号', CheckState.NOTICE,
          `无法连接华为服务：${status.message}`, CheckAction.RETRY);
      default: {
        const saved: boolean = CredentialStore.load() !== undefined;
        return PreflightService.item('account', '华为开发者账号', CheckState.NOTICE,
          saved ? '登录已失效，安装时将用保存的账号自动登录' : '未登录，安装时需要登录', CheckAction.LOGIN);
      }
    }
  }

  private static signingItem(filesDir: string, hap: PreparedHap, account: AccountStatus,
    device: TargetDevice | undefined): CheckItem {
    const session = AccountService.getInstance().current;
    if (session === undefined || account.state === AccountState.LOGIN || device === undefined) {
      return PreflightService.item('signing', '签名配置', CheckState.NOTICE, '登录后自动申请');
    }
    const status: MaterialStatus =
      SigningService.status(filesDir, session.userId, hap.meta.bundleName, hap.meta.acl.slice().sort(), device.udid);
    if (status.profileReusable) {
      return PreflightService.item('signing', '签名配置', CheckState.OK,
        `复用已有配置，有效期至 ${SigningService.formatDate(status.profileExpiresAt)}`);
    }
    return PreflightService.item('signing', '签名配置', CheckState.NOTICE, `将自动申请：${status.profileReason}`);
  }

  private static item(id: string, title: string, state: CheckState, detail: string,
    action: CheckAction = CheckAction.NONE): CheckItem {
    return { id: id, title: title, state: state, detail: detail, action: action };
  }
}
