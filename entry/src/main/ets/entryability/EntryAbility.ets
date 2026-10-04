import { AbilityConstant, ConfigurationConstant, Permissions, UIAbility, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { mainImmersive } from '../common/WindowImmersive';
import { appSettings } from '../services/AppSettings';
import { CliBridge } from '../services/CliBridge';
import { CrashReporter } from '../services/CrashReporter';
import { PermissionService, STARTUP_PERMISSIONS } from '../services/PermissionService';
import { TrayService, WANT_FROM_TRAY } from '../services/TrayService';

const DOMAIN: number = 0x0000;
const TAG: string = 'HDA';

export default class EntryAbility extends UIAbility {
  private windowStage: window.WindowStage | null = null;
  private closeListening: boolean = false;
  /** 用户从托盘选择「退出」后不再拦截关闭 */
  private quitting: boolean = false;
  /** 开机自启动且设置了「隐藏到托盘」：窗口加载完成后直接隐藏 */
  private hideOnStartup: boolean = false;

  /** 窗口关闭按钮：返回 true 表示拦截（隐藏到托盘），false 表示放行 */
  private readonly closeCallback: () => boolean = (): boolean => {
    if (this.quitting || !appSettings.closeToTray) {
      return false;
    }
    void this.hideToTray();
    return true;
  };

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    CrashReporter.start(this.context.cacheDir);
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'setColorMode failed: %{public}s', JSON.stringify(err));
    }
    appSettings.load(this.context.filesDir);
    TrayService.getInstance().init(this.context, () => {
      this.quit();
    });
    // 终端 CLI 取签名材料的通道：窗口隐藏到托盘时也在
    void CliBridge.getInstance().start(this.context.filesDir);
    const autoStarted: boolean = launchParam.launchReason === AbilityConstant.LaunchReason.AUTO_STARTUP &&
      want.parameters?.[WANT_FROM_TRAY] !== true;
    this.hideOnStartup = autoStarted && appSettings.startMinimizedToTray;
  }

  onNewWant(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    // 托盘或桌面再次拉起：用户要看窗口，取消任何待执行的启动隐藏
    this.hideOnStartup = false;
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.windowStage = windowStage;
    try {
      windowStage.on('windowStageClose', this.closeCallback);
      this.closeListening = true;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'windowStageClose unavailable: %{public}s', JSON.stringify(err));
    }
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      // 窗口句柄在内容加载完成后才可用：PC 自由窗口隐藏系统标题栏，进入一体化标题栏布局
      mainImmersive.attach(windowStage);
      void this.afterWindowReady();
    });
  }

  onWindowStageDestroy(): void {
    if (this.windowStage !== null && this.closeListening) {
      try {
        this.windowStage.off('windowStageClose', this.closeCallback);
      } catch (_) {
      }
    }
    this.closeListening = false;
    this.windowStage = null;
  }

  onDestroy(): void {
    TrayService.getInstance().remove();
  }

  private async afterWindowReady(): Promise<void> {
    await TrayService.getInstance().ensureRegistered();
    if (this.hideOnStartup) {
      this.hideOnStartup = false;
      await this.hideToTray();
      return;
    }
    // 首次使用由欢迎引导逐项说明并申请权限，这里不抢先弹窗
    if (!appSettings.onboarded) {
      return;
    }
    // 只申请还没授予的用户授权权限，避免每次启动都弹窗
    const pending: Permissions[] = STARTUP_PERMISSIONS.filter((name: Permissions) => {
      return !PermissionService.isGranted(this.context, name);
    });
    await PermissionService.request(this.context, pending);
  }

  private async hideToTray(): Promise<void> {
    await TrayService.getInstance().ensureRegistered();
    try {
      await this.context.hideAbility();
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, 'hideAbility failed. code=%{public}s message=%{public}s',
        String(err.code ?? ''), err.message ?? '');
    }
  }

  /** 托盘菜单「退出」：真正结束应用 */
  private quit(): void {
    this.quitting = true;
    TrayService.getInstance().remove();
    this.context.terminateSelf().catch((err: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'terminateSelf failed: %{public}s', JSON.stringify(err));
    });
  }
}
