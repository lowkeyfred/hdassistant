import { AppColor } from '../common/DesignTokens';
import { ConnState, DeviceKind } from '../model/Models';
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

  build() {
    Column() {
      EmptyState({
        symbol: this.store.sectionInfo.symbol,
        title: this.title(),
        message: this.message()
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.bgGrid)
  }

  private title(): string {
    const device = this.store.currentDevice;
    if (device !== undefined && device.kind !== DeviceKind.PC && device.state === ConnState.UNAUTHORIZED) {
      return '等待设备授权';
    }
    if (device !== undefined && device.kind !== DeviceKind.PC && device.state === ConnState.OFFLINE) {
      return '设备已离线';
    }
    if (device !== undefined && device.kind === DeviceKind.PC && !this.store.sectionInfo.availableOnPc) {
      return `本机不需要「${this.store.sectionInfo.title}」`;
    }
    return `「${this.store.sectionInfo.title}」即将推出`;
  }

  private message(): string {
    const device = this.store.currentDevice;
    if (device !== undefined && device.kind !== DeviceKind.PC && device.state === ConnState.UNAUTHORIZED) {
      return '请在设备上点击「信任」，允许这台电脑调试';
    }
    if (device !== undefined && device.kind !== DeviceKind.PC && device.state === ConnState.OFFLINE) {
      return '请确认设备已开启开发者模式和 USB / 无线调试，并重新连接';
    }
    if (device !== undefined && device.kind === DeviceKind.PC && !this.store.sectionInfo.availableOnPc) {
      return '在 PC 上可以直接用文件管理等系统应用访问这些内容；选择一台手机或平板来使用该功能';
    }
    return '该功能将在后续阶段实现';
  }
}
