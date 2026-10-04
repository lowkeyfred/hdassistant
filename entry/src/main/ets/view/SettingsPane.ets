import { common } from '@kit.AbilityKit';
import { AppColor, FontSize, Radius, Spacing } from '../common/DesignTokens';
import { appSettings, AppSettings } from '../services/AppSettings';
import { AutoStartService } from '../services/AutoStartService';
import { GrantMode, PERMISSION_ITEMS, PermissionItem, PermissionService } from '../services/PermissionService';
import { Tag } from './CommonWidgets';

/** 「设置」分区：托盘与启动、权限状态 */
@ComponentV2
export struct SettingsPane {
  /** 重新打开首次使用引导 */
  @Event onOpenGuide: () => void = () => {};
  @Local settings: AppSettings = appSettings;
  /** undefined = 读取失败 */
  @Local autoStart: boolean | undefined = undefined;
  /** 权限名 → 是否已授予 */
  @Local granted: Map<string, boolean> = new Map<string, boolean>();

  aboutToAppear(): void {
    void this.refresh();
  }

  build() {
    Scroll() {
      Column({ space: Spacing.sm }) {
        this.groupTitle('入门')
        Row({ space: Spacing.md }) {
          Column({ space: Spacing.xxs }) {
            Text('欢迎引导')
              .fontSize(FontSize.body1)
              .fontColor(AppColor.textPrimary)
            Text('重新走一遍权限配置、连接本机与登录')
              .fontSize(FontSize.caption)
              .fontColor(AppColor.textSecondary)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('打开', { type: ButtonType.Capsule })
            .fontSize(FontSize.body2)
            .height(28)
            .backgroundColor(AppColor.tagBg)
            .fontColor(AppColor.textPrimary)
            .onClick(() => {
              this.onOpenGuide();
            })
        }
        .width('100%')
        .padding({ left: Spacing.lg, right: Spacing.lg, top: Spacing.md, bottom: Spacing.md })
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)

        this.groupTitle('托盘与启动')
        Column() {
          this.toggleRow('关闭窗口时隐藏到托盘', '从托盘图标或菜单重新打开，右键菜单可退出', this.settings.closeToTray,
            (value: boolean) => {
              this.settings.setCloseToTray(value);
            })
          this.divider()
          this.toggleRow('开机自启动时隐藏到托盘', '需同时在系统设置中开启开机自启动', this.settings.startMinimizedToTray,
            (value: boolean) => {
              this.settings.setStartMinimizedToTray(value);
            })
          this.divider()
          Row({ space: Spacing.md }) {
            Column({ space: Spacing.xxs }) {
              Text('开机自启动')
                .fontSize(FontSize.body1)
                .fontColor(AppColor.textPrimary)
              Text('应用无法自行开启，请在系统「应用启动管理」中打开')
                .fontSize(FontSize.caption)
                .fontColor(AppColor.textSecondary)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Tag({ text: this.autoStartText(), accent: this.autoStart === true })
            Button('前往设置', { type: ButtonType.Capsule })
              .fontSize(FontSize.body2)
              .height(28)
              .backgroundColor(AppColor.tagBg)
              .fontColor(AppColor.textPrimary)
              .onClick(() => {
                void this.openAutoStartSettings();
              })
          }
          .width('100%')
          .padding({ left: Spacing.lg, right: Spacing.lg, top: Spacing.md, bottom: Spacing.md })
        }
        .width('100%')
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)

        Row() {
          this.groupTitle('权限')
          Blank()
          Button('刷新', { type: ButtonType.Normal })
            .fontSize(FontSize.body2)
            .height(28)
            .backgroundColor(Color.Transparent)
            .fontColor(AppColor.accent)
            .onClick(() => {
              void this.refresh();
            })
        }
        .width('100%')
        Column() {
          ForEach(PERMISSION_ITEMS, (item: PermissionItem, index: number) => {
            if (index > 0) {
              this.divider()
            }
            this.permissionRow(item)
          }, (item: PermissionItem) => item.name)
        }
        .width('100%')
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)
      }
      .padding(Spacing.xl)
      .constraintSize({ maxWidth: 720 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor(AppColor.bgGrid)
    .scrollBar(BarState.Auto)
  }

  @Builder
  groupTitle(text: string) {
    Text(text)
      .fontSize(FontSize.body2)
      .fontColor(AppColor.textSecondary)
      .padding({ left: Spacing.xs, top: Spacing.md })
  }

  @Builder
  divider() {
    Divider()
      .color(AppColor.divider)
      .margin({ left: Spacing.lg, right: Spacing.lg })
  }

  @Builder
  toggleRow(title: string, subtitle: string, value: boolean, onChange: (value: boolean) => void) {
    Row({ space: Spacing.md }) {
      Column({ space: Spacing.xxs }) {
        Text(title)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
        Text(subtitle)
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: value })
        .onChange((isOn: boolean) => {
          onChange(isOn);
        })
        .accessibilityText(title)
    }
    .width('100%')
    .padding({ left: Spacing.lg, right: Spacing.lg, top: Spacing.md, bottom: Spacing.md })
  }

  @Builder
  permissionRow(item: PermissionItem) {
    Row({ space: Spacing.md }) {
      Column({ space: Spacing.xxs }) {
        Text(item.title)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
        Text(item.purpose)
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
        Text(item.name)
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textTertiary)
          .copyOption(CopyOptions.LocalDevice)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Tag({ text: this.isGranted(item) ? '已授予' : '未授予', accent: this.isGranted(item) })
      if (!this.isGranted(item)) {
        this.permissionAction(item)
      }
    }
    .width('100%')
    .padding({ left: Spacing.lg, right: Spacing.lg, top: Spacing.md, bottom: Spacing.md })
  }

  @Builder
  permissionAction(item: PermissionItem) {
    if (item.mode === GrantMode.SYSTEM) {
      // 系统授权只取决于签名 profile 的 ACL：用安装脚本 / hda 重新签名安装即可
      Text('需重新签名安装')
        .fontSize(FontSize.caption)
        .fontColor(AppColor.warning)
    } else {
      Button(item.mode === GrantMode.USER ? '申请' : '前往设置', { type: ButtonType.Capsule })
        .fontSize(FontSize.body2)
        .height(28)
        .backgroundColor(AppColor.tagBg)
        .fontColor(AppColor.textPrimary)
        .onClick(() => {
          void this.grant(item);
        })
    }
  }

  private isGranted(item: PermissionItem): boolean {
    return this.granted.get(item.name) === true;
  }

  private autoStartText(): string {
    if (this.autoStart === undefined) {
      return '未知';
    }
    return this.autoStart ? '已开启' : '未开启';
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async refresh(): Promise<void> {
    const context: common.UIAbilityContext = this.context();
    const next: Map<string, boolean> = new Map<string, boolean>();
    PERMISSION_ITEMS.forEach((item: PermissionItem) => {
      next.set(item.name, PermissionService.isGranted(context, item.name));
    });
    this.granted = next;
    this.autoStart = await AutoStartService.isEnabled();
  }

  private async grant(item: PermissionItem): Promise<void> {
    const context: common.UIAbilityContext = this.context();
    if (item.mode === GrantMode.USER) {
      await PermissionService.request(context, [item.name]);
    } else if (!await PermissionService.openAppSettings(context)) {
      this.toast('无法打开系统设置，请手动进入应用权限管理');
    }
    await this.refresh();
  }

  private async openAutoStartSettings(): Promise<void> {
    if (!await AutoStartService.openSettings(this.context())) {
      this.toast('无法打开系统设置，请手动进入「应用启动管理」');
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (_) {
      // toast 只是反馈
    }
  }
}
