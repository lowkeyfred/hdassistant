import { AppColor, Spacing } from '../common/DesignTokens';
import { ConnState, DeviceInfo, DeviceKind } from '../model/Models';
import { ShellStore } from '../viewmodel/ShellStore';
import { EmptyState } from './CommonWidgets';

/**
 * 当前分区不可用或尚未实现时的整栏占位。
 *
 * 文案要说清楚「为什么」：PC 本机不提供、设备未授权、还是功能尚未实现。
 */
@ComponentV2
export struct SectionPlaceholder {
  @Param @Require store: ShellStore;
  @Param sidebarOpen: boolean = true;

  build() {
    Column({ space: Spacing.lg }) {
      EmptyState({
        symbol: this.store.sectionInfo.symbol,
        title: this.title(),
        message: this.message()
      })
        .height(this.canManageDevice() ? 'auto' : '100%')
      if (this.canManageDevice()) {
        Row({ space: Spacing.md }) {
          Button('重新连接', { type: ButtonType.Capsule })
            .height(36)
            .padding({ left: Spacing.xl, right: Spacing.xl })
            .onClick(() => {
              this.store.showConnectPage(this.sidebarOpen ? 'sidebar' : 'title');
            })
          Button('删除设备', { type: ButtonType.Capsule })
            .height(36)
            .padding({ left: Spacing.xl, right: Spacing.xl })
            .backgroundColor(AppColor.tagBg)
            .fontColor(AppColor.danger)
            .onClick(() => {
              const device: DeviceInfo | undefined = this.store.currentDevice;
              if (device !== undefined) {
                void this.confirmRemove(device);
              }
            })
        }
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(AppColor.bgGrid)
  }

  private canManageDevice(): boolean {
    const device: DeviceInfo | undefined = this.store.currentDevice;
    return device !== undefined && device.state !== ConnState.CONNECTED;
  }

  private title(): string {
    const device: DeviceInfo | undefined = this.store.currentDevice;
    if (device !== undefined && device.state === ConnState.UNAUTHORIZED) {
      return '等待设备授权';
    }
    if (device !== undefined && device.state === ConnState.OFFLINE) {
      return '设备已离线';
    }
    if (device !== undefined && device.kind === DeviceKind.PC && !this.store.sectionInfo.availableOnPc) {
      return `本机不需要「${this.store.sectionInfo.title}」`;
    }
    return `「${this.store.sectionInfo.title}」即将推出`;
  }

  private message(): string {
    const device: DeviceInfo | undefined = this.store.currentDevice;
    if (device !== undefined && device.state === ConnState.UNAUTHORIZED) {
      return '请在设备上点击「信任」，允许这台电脑调试';
    }
    if (device !== undefined && device.state === ConnState.OFFLINE) {
      return '请确认设备已开启开发者模式和 USB / 无线调试，并重新连接';
    }
    if (device !== undefined && device.kind === DeviceKind.PC && !this.store.sectionInfo.availableOnPc) {
      return '在 PC 上可以直接用文件管理等系统应用访问这些内容；选择一台手机或平板来使用该功能';
    }
    return '该功能将在后续阶段实现';
  }

  private async confirmRemove(device: DeviceInfo): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '删除设备？',
        message: `将断开并移除 ${device.name}，之后需要重新连接。`,
        buttons: [
          { text: '取消', color: AppColor.textSecondary },
          { text: '删除', color: AppColor.danger }
        ]
      });
      if (result.index === 1) {
        await this.store.removeDevice(device.id);
      }
    } catch (_) {
      // 对话框被关闭：视为取消
    }
  }
}
