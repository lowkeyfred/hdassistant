import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AccountService } from '../services/AccountService';
import { CrashReporter } from '../services/CrashReporter';
import { CredentialStore } from '../services/CredentialStore';
import { IconCache } from '../services/IconCache';
import { InstallerStore } from '../viewmodel/InstallerStore';
import { HdcService } from '../services/HdcService';
import { appSettings } from '../services/AppSettings';
import { TrayDevice, TrayState, TrayStateFile } from '../services/TrayState';
import { InstallTarget, LOCAL_TARGET } from '../services/InstallService';
import {
  deviceTypeOf, PARAM_TARGET, PARAM_TARGET_API, PARAM_TARGET_NAME, PARAM_TARGET_TYPE, PARAM_TARGET_UDID
} from '../view/InstallLauncher';
import { installerImmersive } from './InstallerWindow';

const DOMAIN: number = 0x0000;
const TAG: string = 'InstallerAbility';

/**
 * 双击 .hap / 主窗口「安装 HAP」打开的安装器（本机）。
 *
 * 设计上避开旧版的问题：
 * - singleton：再次双击只把文件追加到队列（onNewWant），不重置正在进行的安装；
 * - 状态归 InstallerStore，不经过全局 AppStorage，与主窗口互不影响；
 * - 不注册托盘、不拉起主窗口；沉浸式标题栏用独立的 WindowImmersive 实例；窗口大小与位置在 module.json5 的 metadata 中声明，
 *   系统创建时直接生效，不在运行时 resize / move（否则会先显示默认尺寸再跳变）；
 * - 窗口关闭即结束，清理临时文件、取消等待中的登录。
 */
export default class InstallerAbility extends UIAbility {
  /** InstallerStore 的所有权令牌：旧实例晚于新实例销毁时不会清掉新任务 */
  private owner: number = 0;

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    CrashReporter.start(this.context.cacheDir);
    CredentialStore.init(this.context.filesDir);
    IconCache.init(this.context.filesDir);
    AccountService.getInstance().init(this.context.filesDir);
    HdcService.getInstance().init(this.context);
    this.owner = InstallerStore.shared.attach(this.context);
    this.accept(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.accept(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Installer', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      // 隐藏系统标题栏，页面自己画标题栏（与主窗口一致的沉浸式）
      installerImmersive.attach(windowStage);
    });
  }

  onDestroy(): void {
    InstallerStore.shared.dispose(this.owner);
  }

  /** 托盘面板选的安装目标；设备不在线或缺 UDID 时退回本机 */
  private trayTarget(): InstallTarget {
    appSettings.load(this.context.filesDir);
    const id: string = appSettings.installTarget;
    if (id.length === 0) {
      return LOCAL_TARGET;
    }
    const state: TrayStateFile | undefined = TrayState.read(this.context.filesDir);
    const device: TrayDevice | undefined = state?.devices.find((item: TrayDevice) => item.id === id);
    if (device === undefined || device.state !== 'connected' || device.udid.length === 0) {
      return LOCAL_TARGET;
    }
    return {
      connectKey: device.target, name: device.name, udid: device.udid, apiVersion: device.apiVersion,
      deviceType: deviceTypeOf(device.kind)
    };
  }

  private accept(want: Want): void {
    const uri: string = want.uri ?? '';
    const params: Record<string, Object> = want.parameters ?? {};
    const connectKey: string = (params[PARAM_TARGET] as string | undefined) ?? '';
    // 主窗口为远程设备打开时带上目标；双击 .hap 没有参数：用托盘里选的安装目标（默认本机）
    const target: InstallTarget = connectKey.length > 0 ? {
      connectKey: connectKey,
      name: (params[PARAM_TARGET_NAME] as string | undefined) ?? connectKey,
      udid: (params[PARAM_TARGET_UDID] as string | undefined) ?? '',
      apiVersion: (params[PARAM_TARGET_API] as number | undefined) ?? 0,
      deviceType: (params[PARAM_TARGET_TYPE] as string | undefined) ?? ''
    } : this.trayTarget();
    hilog.info(DOMAIN, TAG, 'received %{public}s for %{public}s', uri.length > 0 ? 'file' : 'nothing',
      connectKey.length > 0 ? 'remote' : 'local');
    InstallerStore.shared.enqueue(uri, target);
  }
}
