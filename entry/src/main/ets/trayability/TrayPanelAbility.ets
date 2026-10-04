import { UIExtensionContentSession, Want } from '@kit.AbilityKit';
import { StatusBarViewExtensionAbility } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 托盘左键弹出的快捷面板 */
export default class TrayPanelAbility extends StatusBarViewExtensionAbility {
  onSessionCreate(_want: Want, session: UIExtensionContentSession): void {
    try {
      session.loadContent('pages/TrayPanel');
    } catch (err) {
      hilog.error(0x0000, 'TrayPanelAbility', 'loadContent failed: %{public}s', JSON.stringify(err));
    }
  }
}
