import { AppColor, FontSize, Radius, Spacing } from '../common/DesignTokens';
import { ShellStore } from '../viewmodel/ShellStore';

/**
 * 连接设备（放在半模态里）。
 *
 * hdc-lite 没有 USB 支持，手机 / 平板通过无线调试（IP:端口）连接；本机通过调试端口连接。
 */
@ComponentV2
export struct ConnectPane {
  @Param @Require store: ShellStore;
  @Local input: string = '';

  build() {
      Column({ space: Spacing.lg }) {
        Text('连接后即可查看设备概览、管理应用')
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textSecondary)
          .width('100%')

        Column({ space: Spacing.md }) {
          this.step('1', '在设备的开发者选项中打开「无线调试」，记下其中显示的 IP 地址和端口')
          this.step('2', '在下面输入「IP:端口」；连接这台电脑本身时只需输入调试端口')
          this.step('3', '设备弹出「是否允许调试」时，点击「信任」')
        }
        .width('100%')
        .padding(Spacing.lg)
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)

        Row({ space: Spacing.sm }) {
          TextInput({ text: this.input, placeholder: '192.168.1.8:5555 或 46469' })
            .layoutWeight(1)
            .height(40)
            .enterKeyType(EnterKeyType.Go)
            .onChange((value: string) => {
              this.input = value;
            })
            .onSubmit(() => {
              void this.store.connect(this.input);
            })
          Button(this.store.connecting ? '连接中…' : '连接', { type: ButtonType.Capsule })
            .height(40)
            .padding({ left: Spacing.xl, right: Spacing.xl })
            .enabled(!this.store.connecting && this.input.trim().length > 0)
            .onClick(() => {
              void this.store.connect(this.input);
            })
        }
        .width('100%')

        if (this.store.connectError.length > 0) {
          Text(this.store.connectError)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.danger)
            .width('100%')
        }
      }
      .width('100%')
      .padding({ left: Spacing.xl, right: Spacing.xl, top: Spacing.sm, bottom: Spacing.xl })
      .alignItems(HorizontalAlign.Center)
  }

  @Builder
  step(index: string, text: string) {
    Row({ space: Spacing.md }) {
      Text(index)
        .fontSize(FontSize.body2)
        .fontColor(AppColor.accent)
        .textAlign(TextAlign.Center)
        .width(24)
        .height(24)
        .borderRadius(Radius.full)
        .backgroundColor(AppColor.accentSoft)
      Text(text)
        .fontSize(FontSize.body1)
        .fontColor(AppColor.textPrimary)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }
}
