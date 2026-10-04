import { abilityAccessCtrl, common, Permissions, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'PermissionService';

/** 权限的授权方式决定界面上能做什么 */
export enum GrantMode {
  /** 系统授权：签名 profile 的 ACL 带上即生效，用户无需操作 */
  SYSTEM = 'system',
  /** 用户授权：可以在应用内弹窗申请 */
  USER = 'user',
  /** 手动设置授权：只能引导到系统设置里打开 */
  MANUAL = 'manual'
}

export interface PermissionItem {
  name: Permissions;
  title: string;
  /** 为什么需要它（用户可读） */
  purpose: string;
  mode: GrantMode;
}

/** 与 module.json5 的 requestPermissions 对应；顺序即设置页展示顺序 */
export const PERMISSION_ITEMS: PermissionItem[] = [
  {
    name: 'ohos.permission.ALLOW_USE_BM',
    title: '调用 bm 工具',
    purpose: '在本机安装、卸载、查询应用（需开发者模式）',
    mode: GrantMode.SYSTEM
  },
  {
    name: 'ohos.permission.GET_BUNDLE_INFO',
    title: '查询应用信息',
    purpose: '读取已安装应用的列表与详情',
    mode: GrantMode.SYSTEM
  },
  {
    name: 'ohos.permission.CUSTOM_SANDBOX',
    title: '动态沙箱',
    purpose: '让 bm 等系统工具在应用内可用',
    mode: GrantMode.SYSTEM
  },
  {
    name: 'ohos.permission.READ_WRITE_USER_FILE',
    title: '读写用户文件',
    purpose: '把签名后的安装包暂存到用户目录，供系统安装服务读取',
    mode: GrantMode.SYSTEM
  },
  {
    name: 'ohos.permission.ACCESS_USER_FULL_DISK',
    title: '访问用户公共路径',
    purpose: '读取任意位置的安装包；需在系统设置中手动开启',
    mode: GrantMode.MANUAL
  },
  {
    name: 'ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY',
    title: '读写下载目录',
    purpose: '安装包不在用户目录时，暂存到「下载 / 鸿蒙调试助手」',
    mode: GrantMode.USER
  },
  {
    name: 'ohos.permission.PREPARE_APP_TERMINATE',
    title: '关闭时最小化到托盘',
    purpose: '点击关闭按钮时隐藏到托盘而不是退出',
    mode: GrantMode.USER
  }
];

/** 启动时主动申请的用户授权权限 */
export const STARTUP_PERMISSIONS: Permissions[] = PERMISSION_ITEMS
  .filter((item: PermissionItem) => item.mode === GrantMode.USER)
  .map((item: PermissionItem) => item.name);

export class PermissionService {
  static isGranted(context: common.Context, name: Permissions): boolean {
    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const status: abilityAccessCtrl.GrantStatus =
        atManager.checkAccessTokenSync(context.applicationInfo.accessTokenId, name);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'check %{public}s failed: %{public}s', name, JSON.stringify(err));
      return false;
    }
  }

  /** 申请用户授权权限；已拒绝过的会改为打开系统的二次授权弹窗 */
  static async request(context: common.UIAbilityContext, names: Permissions[]): Promise<void> {
    if (names.length === 0) {
      return;
    }
    const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
    try {
      const result = await atManager.requestPermissionsFromUser(context, names);
      const denied: Permissions[] = [];
      result.permissions.forEach((name: string, index: number) => {
        // dialogShownResults=false 表示这次没有弹窗（之前被拒绝过），需要走设置页弹窗
        if (result.authResults[index] !== 0 && result.dialogShownResults?.[index] === false) {
          denied.push(name as Permissions);
        }
      });
      if (denied.length > 0) {
        await atManager.requestPermissionOnSetting(context, denied);
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(DOMAIN, TAG, 'request failed. code=%{public}s message=%{public}s',
        String(err.code ?? ''), err.message ?? '');
    }
  }

  /** 打开系统设置中本应用的详情页（手动设置授权的权限只能在这里开）；打不开返回 false */
  static async openAppSettings(context: common.UIAbilityContext): Promise<boolean> {
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'application_info_entry',
      parameters: {
        'pushParams': context.abilityInfo.bundleName
      }
    };
    try {
      await context.startAbility(want);
      return true;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'open app settings failed: %{public}s', JSON.stringify(err));
      return false;
    }
  }
}
