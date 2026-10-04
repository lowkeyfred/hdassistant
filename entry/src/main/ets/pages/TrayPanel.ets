import { common, contextConstant, StartOptions, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { appSettings, AppSettings } from '../services/AppSettings';
import { TrayDevice, TrayState, TrayStateFile } from '../services/TrayState';

const REFRESH_MS: number = 2000;

/**
 * 托盘快捷面板（StatusBarViewExtension，运行在扩展进程里，和主窗口不共享内存）：
 * hdc 服务状态、双击 .hap 时的安装目标（设备）、打开主窗口。
 * 状态来自主窗口写的 tray-state.json；安装目标写进 settings.json，安装器读取。
 */
@Entry
@ComponentV2
struct TrayPanel {
  @Local state: TrayStateFile | undefined = undefined;
  @Local settings: AppSettings = appSettings;
  private timer: number = -1;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIExtensionContext;
    appSettings.load(context.filesDir);
    this.refresh();
    this.timer = setInterval(() => {
      this.refresh();
    }, REFRESH_MS);
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  build() {
    // 标题由系统按 QuickOperation.title 绘制，面板内不再重复
    Column({ space: Spacing.md }) {
      this.hdcStatus()

      Text('双击 .hap 时安装到')
        .fontSize(FontSize.caption)
        .fontColor(AppColor.textSecondary)
        .width('100%')
      Column() {
        // 本机只在主窗口连接了本机（调试端口）时显示
        if (this.localConnected()) {
          this.targetRow('', '本机', $r('sys.symbol.computer'), true, '')
        }
        ForEach(this.remoteDevices(), (device: TrayDevice) => {
          this.targetRow(device.id, device.name, device.kind === 'tablet' ? $r('sys.symbol.pad') : $r('sys.symbol.phone'),
            device.state === 'connected' && device.udid.length > 0, this.deviceHint(device))
        }, (device: TrayDevice) => `${device.id}|${device.state}|${device.udid.length > 0}`)
        if (!this.localConnected() && this.remoteDevices().length === 0) {
          Text('还没有连接设备，在主窗口中添加')
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
            .width('100%')
            .padding(Spacing.md)
        }
      }
      .width('100%')
      .borderRadius(Radius.md)
      .backgroundColor(AppColor.bgSurface)

      Blank()

      Button('打开主窗口', { type: ButtonType.Capsule })
        .width('100%')
        .height(36)
        .fontSize(FontSize.body1)
        .onClick(() => {
          this.openMainWindow();
        })
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.lg)
  }

  @Builder
  hdcStatus() {
    Row({ space: Spacing.md }) {
      Circle()
        .width(8)
        .height(8)
        .fill(this.hdcRunning() ? AppColor.success : AppColor.textTertiary)
      Column({ space: 2 }) {
        Text(this.hdcRunning() ? 'HDC 服务运行中' : 'HDC 服务未运行')
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
        Text(this.hdcDetail())
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding(Spacing.md)
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  targetRow(id: string, name: string, symbol: Resource, selectable: boolean, hint: string) {
    Row({ space: Spacing.md }) {
      SymbolGlyph(symbol)
        .fontSize(IconSize.md)
        .fontColor([selectable ? AppColor.textPrimary : AppColor.textSecondary])
      Column({ space: 2 }) {
        Text(name)
          .fontSize(FontSize.body2)
          .fontColor(selectable ? AppColor.textPrimary : AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (hint.length > 0) {
          Text(hint)
            .fontSize(FontSize.caption)
            .fontColor(AppColor.textSecondary)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Radio({ value: id.length > 0 ? id : 'local', group: 'hdaInstallTarget' })
        .checked(this.settings.installTarget === id)
        .enabled(selectable)
        .onChange((checked: boolean) => {
          if (checked) {
            appSettings.setInstallTarget(id);
          }
        })
    }
    .width('100%')
    .height(48)
    .padding({ left: Spacing.md, right: Spacing.sm })
    .onClick(() => {
      if (selectable) {
        appSettings.setInstallTarget(id);
      }
    })
  }

  private refresh(): void {
    const context = this.getUIContext().getHostContext() as common.UIExtensionContext;
    this.state = TrayState.read(context.filesDir);
    appSettings.reload();
  }

  private localConnected(): boolean {
    return TrayState.isFresh(this.state) && (this.state?.devices ?? []).some((device: TrayDevice) =>
      device.id.startsWith('127.0.0.1:') && device.state === 'connected');
  }

  private remoteDevices(): TrayDevice[] {
    return (this.state?.devices ?? []).filter((device: TrayDevice) => !device.id.startsWith('127.0.0.1:'));
  }

  private hdcRunning(): boolean {
    return TrayState.isFresh(this.state) && this.state?.hdcReady === true;
  }

  private hdcDetail(): string {
    if (!TrayState.isFresh(this.state)) {
      return '主窗口未运行，打开后自动启动';
    }
    const connected: number = (this.state?.devices ?? []).filter((device: TrayDevice) => device.state === 'connected').length;
    return `端口 ${this.state?.hdcPort ?? 0} · ${connected} 台设备已连接`;
  }

  private deviceHint(device: TrayDevice): string {
    if (device.state !== 'connected') {
      return device.state === 'unauthorized' ? '未授权' : '未连接';
    }
    return device.udid.length > 0 ? device.target : '打开概览后可选';
  }

  private openMainWindow(): void {
    const context = this.getUIContext().getHostContext() as common.UIExtensionContext;
    const want: Want = {
      bundleName: context.applicationInfo.name,
      moduleName: 'entry',
      abilityName: 'EntryAbility',
      parameters: {
        'hda_from_tray': true
      }
    };
    const options: StartOptions = {
      processMode: contextConstant.ProcessMode.ATTACH_TO_STATUS_BAR_ITEM,
      startupVisibility: contextConstant.StartupVisibility.STARTUP_SHOW
    };
    context.startAbility(want, options).catch((err: BusinessError) => {
      hilog.error(0x0000, 'TrayPanel', 'open main window failed: %{public}s', JSON.stringify(err));
    });
  }
}
