import { AppColor, FontSize, IconSize, Motion, PaneWidth, Radius, Spacing } from '../common/DesignTokens';
import { mainImmersive } from '../common/WindowImmersive';
import { ConnState, DeviceInfo, DeviceKind, Feature, FEATURES, FeatureInfo } from '../model/Models';
import { ShellStore } from '../viewmodel/ShellStore';
import { IconButton } from './CommonWidgets';
import { ConnectPane } from './ConnectPane';

/**
 * A 栏：设备 + 功能分区。
 *
 * 顶行是侧栏表面自己的标题（窗口顶部横带的左段），不铺标题条材质，
 * 继承 HdsSideBar 的侧栏材质；同时承担窗口拖动（隐藏系统标题栏后唯一的拖动入口）。
 */
@ComponentV2
export struct SidePane {
  @Param @Require store: ShellStore;
  /** 抽屉形态下内容区的开关被盖住，才在侧栏里另给一颗关闭按钮 */
  @Param showClose: boolean = false;
  @Event onRequestClose: () => void = () => {};
  @Local devicesExpanded: boolean = true;
  /** 鼠标悬停的行（设备 / 分区 / 操作），用于灰色悬停背景 */
  @Local hoverKey: string = '';
  /** 当前设备可用的分区（设置在标题栏，不在这里） */
  @Local features: FeatureInfo[] = [];

  aboutToAppear(): void {
    this.features = this.visibleFeatures();
  }

  /** 设备或连接状态变化：带动画地增删分区；当前分区不再可用时回到概览 */
  @Monitor('store.currentDeviceId', 'store.devices')
  onDeviceChange(): void {
    const next: FeatureInfo[] = this.visibleFeatures();
    if (next.map((info: FeatureInfo) => info.section).join() === this.features.map((info: FeatureInfo) => info.section).join()) {
      return;
    }
    this.getUIContext().animateTo({ duration: Motion.local, curve: Curve.FastOutSlowIn }, () => {
      this.features = next;
    });
    if (!next.some((info: FeatureInfo) => info.section === this.store.section)) {
      this.store.selectSection(Feature.OVERVIEW);
    }
  }

  private visibleFeatures(): FeatureInfo[] {
    return this.store.visibleFeatures();
  }

  build() {
    Column() {
      this.header()
      Scroll() {
        Column() {
          this.deviceGroupLabel()
          if (this.devicesExpanded) {
            Column({ space: Spacing.xs }) {
              ForEach(this.store.devices, (device: DeviceInfo) => {
                DeviceRow({
                  store: this.store,
                  device: device,
                  onRemove: () => {
                    void this.confirmRemove(device);
                  }
                })
              }, (device: DeviceInfo) => `${device.id}|${device.name}|${device.kind}|${device.state}|${device.target}|${device.transport}`)
              Column() {
                this.actionRow($r('sys.symbol.plus'), '连接设备', this.store.connectSheetVisible, () => {
                  this.store.showConnectPage();
                })
              }
                // 连接设备：电脑上默认的跟手面板，箭头指向这一行
                .bindSheet(this.store.connectSheetVisible && this.store.connectSource === 'sidebar', this.connectSheet(), {
                  preferType: SheetType.POPUP,
                  width: 420,
                  title: { title: '连接设备' },
                  shouldDismiss: (sheet: SheetDismiss) => {
                    if (!this.store.connecting) {
                      this.store.closeConnectSheet();
                      sheet.dismiss();
                    }
                  }
                })
            }
            .transition(TransitionEffect.OPACITY.animation({ duration: Motion.local }))
          }
          this.groupLabel('功能')
          Column({ space: Spacing.xxs }) {
            ForEach(this.features, (info: FeatureInfo) => {
              Column() {
                this.sectionRow(info)
              }
              // 切换设备时增删分区：淡入淡出 + 轻微位移
              .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: -12 })))
            }, (info: FeatureInfo) => info.section)
          }
        }
        .padding({ left: Spacing.sm, right: Spacing.sm, bottom: Spacing.lg })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  header() {
    Row({ space: Spacing.sm }) {
      Text('鸿蒙调试助手')
        .fontSize(FontSize.subtitle)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppColor.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (this.showClose) {
        IconButton({
          symbol: $r('sys.symbol.close_sidebar'),
          label: '收起侧栏',
          onTap: () => {
            this.onRequestClose();
          }
        })
      }
    }
    .width('100%')
    .height(PaneWidth.bar)
    .padding({ left: Spacing.lg, right: Spacing.sm })
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        mainImmersive.startMoving();
      }
    })
    .gesture(TapGesture({ count: 2 }).onAction(() => {
      mainImmersive.toggleMaximizeRestore();
    }))
  }

  @Builder
  connectSheet() {
    ConnectPane({ store: this.store })
  }

  /** 选中：中性灰；悬停：更浅的灰；其余透明 */
  private rowBackground(key: string, selected: boolean): ResourceColor {
    if (selected) {
      return AppColor.selected;
    }
    return this.hoverKey === key ? AppColor.hover : Color.Transparent;
  }

  private onRowHover(key: string, hover: boolean): void {
    if (hover) {
      this.hoverKey = key;
    } else if (this.hoverKey === key) {
      this.hoverKey = '';
    }
  }

  private sectionSelected(info: FeatureInfo): boolean {
    return info.section === Feature.SETTINGS ? this.store.settingsSheetVisible : info.section === this.store.section;
  }

  /** 「设备」分组标题：点击折叠 / 展开；折叠时显示设备数 */
  @Builder
  deviceGroupLabel() {
    Row({ space: Spacing.xs }) {
      Text(this.devicesExpanded || this.store.devices.length === 0 ? '设备' : `设备（${this.store.devices.length}）`)
        .fontSize(FontSize.caption)
        .fontColor(AppColor.textTertiary)
        .layoutWeight(1)
      SymbolGlyph(this.devicesExpanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
        .fontSize(IconSize.sm - 4)
        .fontColor([AppColor.textTertiary])
    }
    .width('100%')
    .padding({ left: Spacing.sm, right: Spacing.sm, top: Spacing.md, bottom: Spacing.xs })
    .accessibilityText(this.devicesExpanded ? '设备，已展开' : '设备，已折叠')
    .onClick(() => {
      this.getUIContext().animateTo({ duration: Motion.local, curve: Curve.FastOutSlowIn }, () => {
        this.devicesExpanded = !this.devicesExpanded;
      });
    })
  }

  @Builder
  groupLabel(text: string) {
    Text(text)
      .fontSize(FontSize.caption)
      .fontColor(AppColor.textTertiary)
      .width('100%')
      .padding({ left: Spacing.sm, top: Spacing.md, bottom: Spacing.xs })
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

  @Builder
  sectionRow(info: FeatureInfo) {
    Row({ space: Spacing.sm }) {
      SymbolGlyph(info.symbol)
        .fontSize(IconSize.md)
        .fontColor([AppColor.textPrimary])
      Text(info.title)
        .fontSize(FontSize.body1)
        .fontColor(AppColor.textPrimary)
        .fontWeight(this.sectionSelected(info) ? FontWeight.Medium : FontWeight.Normal)
        .layoutWeight(1)
    }
    .width('100%')
    .height(PaneWidth.row)
    .padding({ left: Spacing.sm, right: Spacing.sm })
    .borderRadius(Radius.sm)
    .backgroundColor(this.rowBackground(`section:${info.section}`, this.sectionSelected(info)))
    .onHover((hover: boolean) => {
      this.onRowHover(`section:${info.section}`, hover);
    })
    .accessibilitySelected(info.section === this.store.section)
    .onClick(() => {
      // 设置是半模态，不替换当前内容
      if (info.section === Feature.SETTINGS) {
        this.store.settingsSheetVisible = true;
        return;
      }
      this.store.selectSection(info.section);
    })
  }

  @Builder
  actionRow(symbol: Resource, title: string, selected: boolean, action: () => void) {
    Row({ space: Spacing.sm }) {
      SymbolGlyph(symbol)
        .fontSize(IconSize.md)
        .fontColor([selected ? AppColor.textPrimary : AppColor.textSecondary])
      Text(title)
        .fontSize(FontSize.body1)
        .fontColor(selected ? AppColor.textPrimary : AppColor.textSecondary)
    }
    .width('100%')
    .height(PaneWidth.row)
    .padding({ left: Spacing.sm, right: Spacing.sm })
    .borderRadius(Radius.sm)
    .backgroundColor(this.rowBackground(`action:${title}`, selected))
    .onHover((hover: boolean) => {
      this.onRowHover(`action:${title}`, hover);
    })
    .onClick(() => {
      action();
    })
  }
}

@ComponentV2
struct DeviceRow {
  @Param @Require store: ShellStore;
  @Param @Require device: DeviceInfo;
  @Event onRemove: () => void = () => {};
  @Local hovered: boolean = false;
  @Local deleteHovered: boolean = false;

  build() {
    Row({ space: Spacing.sm }) {
      SymbolGlyph(this.deviceSymbol(this.device.kind))
        .fontSize(IconSize.md)
        .fontColor([AppColor.textPrimary])
      Column({ space: Spacing.xxs }) {
        Text(this.device.name)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.device.transport)
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.hovered || this.store.currentDeviceId === this.device.id) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.trash'))
            .fontSize(IconSize.sm)
            .fontColor([this.deleteHovered ? AppColor.danger : AppColor.textTertiary])
        }
        .width(24)
        .height(24)
        .borderRadius(Radius.xs)
        .backgroundColor(this.deleteHovered ? AppColor.hover : Color.Transparent)
        .onHover((hover: boolean) => {
          this.deleteHovered = hover;
        })
        .accessibilityText(`删除 ${this.device.name}`)
        .onClick(() => {
          this.onRemove();
        })
      }
      // 状态不只靠颜色：读屏文本里带上状态名
      Circle({ width: 8, height: 8 })
        .fill(this.stateColor(this.device.state))
    }
    .width('100%')
    .height(PaneWidth.row + Spacing.md)
    .padding({ left: Spacing.sm, right: Spacing.sm })
    .borderRadius(Radius.sm)
    .backgroundColor(this.device.id === this.store.currentDeviceId ? AppColor.selected :
      (this.hovered ? AppColor.hover : Color.Transparent))
    .onHover((hover: boolean) => {
      this.hovered = hover;
    })
    .accessibilityText(`${this.device.name}，${this.stateText(this.device.state)}`)
    .accessibilitySelected(this.device.id === this.store.currentDeviceId)
    .onClick(() => {
      this.store.selectDevice(this.device.id);
    })
    .bindContextMenu(this.deviceMenu(), ResponseType.RightClick)
  }

  @Builder
  deviceMenu() {
    Menu() {
      MenuItem({ content: '删除设备' })
        .onClick(() => {
          this.onRemove();
        })
    }
  }

  private deviceSymbol(kind: DeviceKind): Resource {
    if (kind === DeviceKind.PHONE) {
      return $r('sys.symbol.phone');
    }
    if (kind === DeviceKind.TABLET) {
      return $r('sys.symbol.pad');
    }
    return $r('sys.symbol.computer');
  }

  private stateColor(state: ConnState): ResourceColor {
    if (state === ConnState.CONNECTED) {
      return AppColor.success;
    }
    if (state === ConnState.UNAUTHORIZED) {
      return AppColor.warning;
    }
    return AppColor.textTertiary;
  }

  private stateText(state: ConnState): string {
    if (state === ConnState.CONNECTED) {
      return '已连接';
    }
    if (state === ConnState.UNAUTHORIZED) {
      return '未授权';
    }
    return '离线';
  }
}
