import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { ShellStore } from '../viewmodel/ShellStore';

/**
 * 连接设备（放在半模态里）。
 *
 * 本机自动读取调试端口；远程无线设备手动输入 IP:端口。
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
          this.step('1', '在设备的开发者选项中打开「无线调试」')
          this.step('2', '连接本机无需输入端口；远程设备请填写无线调试页面显示的「IP:端口」')
          this.step('3', '设备弹出「是否允许调试」时，点击「信任」')
        }
        .width('100%')
        .padding(Spacing.lg)
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)

        Row({ space: Spacing.sm }) {
          TextInput({ text: this.input, placeholder: '留空连接本机，或输入远程 IP:端口' })
            .layoutWeight(1)
            .height(40)
            .enabled(!this.store.connecting)
            .enterKeyType(EnterKeyType.Go)
            .onChange((value: string) => {
              this.input = value;
            })
            .onSubmit(() => {
              void this.store.connect(this.input);
            })
          if (this.store.connecting) {
            Button('取消', { type: ButtonType.Capsule })
              .height(40)
              .padding({ left: Spacing.xl, right: Spacing.xl })
              .backgroundColor(AppColor.tagBg)
              .fontColor(AppColor.textPrimary)
              .onClick(() => {
                this.store.cancelConnect();
              })
          } else {
            Button(this.input.trim().length === 0 ? '连接本机' : '连接', { type: ButtonType.Capsule })
              .height(40)
              .padding({ left: Spacing.xl, right: Spacing.xl })
              .onClick(() => {
                void this.store.connect(this.input);
              })
          }
        }
        .width('100%')

        if (this.store.connecting) {
          Row({ space: Spacing.sm }) {
            LoadingProgress()
              .width(IconSize.sm)
              .height(IconSize.sm)
            Text('正在连接，点击「取消」或关闭窗口可中止…')
              .fontSize(FontSize.body2)
              .fontColor(AppColor.textSecondary)
          }
          .width('100%')
        } else if (this.store.connectError.length > 0) {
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
