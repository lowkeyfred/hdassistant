import { autoStartupManager, common, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'AutoStartService';

/**
 * 开机自启动。
 *
 * 应用不能自己打开自启动，只能读取状态并引导用户到系统设置的「应用启动管理」里开启。
 */
export class AutoStartService {
  /** 读取失败返回 undefined，界面显示为「未知」 */
  static async isEnabled(): Promise<boolean | undefined> {
    try {
      return await autoStartupManager.getAutoStartupStatusForSelf();
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'getAutoStartupStatusForSelf failed: %{public}s', JSON.stringify(err));
      return undefined;
    }
  }

  /** PC 系统设置的「应用启动管理」页；打不开返回 false */
  static async openSettings(context: common.UIAbilityContext): Promise<boolean> {
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'pc_app_setup_settings'
    };
    try {
      await context.startAbility(want);
      return true;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'open settings failed: %{public}s', JSON.stringify(err));
      return false;
    }
  }
}
