import { common } from '@kit.AbilityKit';
import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { ConnState, DeviceInfo, DeviceKind, DeviceOverview, Feature } from '../model/Models';
import { Screenshot } from '../services/DeviceControl';
import { LoadState, ShellStore } from '../viewmodel/ShellStore';
import { EmptyState, Tag } from './CommonWidgets';
import { installLabel, pickAndInstall } from './InstallLauncher';

/** 宽于这个显示左侧设备预览列 */
const WIDE_VP: number = 980;
/** 宽于这个右侧卡片与信息并排，否则上下排 */
const MEDIUM_VP: number = 680;
const PREVIEW_WIDTH: number = 240;
const SIDE_WIDTH: number = 300;
const INFO_ROW: number = 34;
/** 预览卡片内容宽度（PREVIEW_WIDTH 减去内边距） */
const PREVIEW_INNER: number = 216;
const SHOT_MAX_HEIGHT: number = 340;
/** 设备上的用户目录（文档、下载、图片…） */
const USER_DOCS: string = '/storage/media/100/local/files/Docs';

interface QuickFolder {
  title: string;
  dir: string;
  symbol: Resource;
}

const QUICK_FOLDERS: QuickFolder[] = [
  { title: '下载', dir: 'Download', symbol: $r('sys.symbol.square_and_arrow_down') },
  { title: '文档', dir: 'Documents', symbol: $r('sys.symbol.doc_text') },
  { title: '桌面', dir: 'Desktop', symbol: $r('sys.symbol.computer') },
  { title: '图片', dir: 'Pictures', symbol: $r('sys.symbol.picture') },
  { title: '相机', dir: 'DCIM', symbol: $r('sys.symbol.camera') },
  { title: '音乐', dir: 'Music', symbol: $r('sys.symbol.music') },
  { title: '视频', dir: 'Videos', symbol: $r('sys.symbol.video') },
  { title: '华为分享', dir: 'Huawei Share', symbol: $r('sys.symbol.folder') }
];

interface InfoItem {
  name: string;
  value: string;
}

interface ToolItem {
  symbol: Resource;
  title: string;
  danger: boolean;
  action: () => void;
}

/**
 * 设备概览（参照爱思助手的「设备信息」页），一屏放下、不滚动：
 * 左：设备屏幕预览 + 重启 / 关机 / 刷新；中：设备信息；右：存储、内存、常用工具。
 * 本机不截屏（避免把自己的桌面拍进来），只显示设备图标。
 */
@ComponentV2
export struct OverviewPane {
  @Param @Require store: ShellStore;
  @Local paneWidth: number = 0;

  build() {
    Column() {
      if (this.store.currentOverview !== undefined && this.store.currentDevice !== undefined) {
        // 子组件 + @Param：切换设备 / 数据刷新时立即重绘（@Builder 按值传参不会刷新）
        OverviewBody({
          store: this.store,
          device: this.store.currentDevice,
          overview: this.store.currentOverview,
          paneWidth: this.paneWidth
        })
      } else if (this.store.overviewState === LoadState.ERROR) {
        EmptyState({
          symbol: $r('sys.symbol.exclamationmark_triangle'),
          title: '无法读取设备信息',
          message: this.store.overviewError
        })
      } else {
        Column({ space: Spacing.md }) {
          LoadingProgress()
            .width(IconSize.lg)
            .height(IconSize.lg)
          Text('正在读取设备信息…')
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.bgGrid)
    .onAreaChange((_old: Area, area: Area) => {
      this.paneWidth = Number(area.width);
    })
  }
}

/** 概览内容：设备与概览数据以 @Param 传入，变化即重绘 */
@ComponentV2
struct OverviewBody {
  @Param @Require store: ShellStore;
  @Param @Require device: DeviceInfo;
  @Param @Require overview: DeviceOverview;
  @Param paneWidth: number = 0;

  build() {
    this.content()
  }

  @Builder
  content() {
    Row({ space: Spacing.lg }) {
      // 本机不需要屏幕预览（不截自己的桌面）；远程设备在宽屏时显示
      if (this.paneWidth >= WIDE_VP && !this.isLocal(this.device)) {
        this.preview()
      }
      if (this.paneWidth >= MEDIUM_VP) {
        Column() {
          this.infoCard()
        }
        .layoutWeight(1)
        .height('100%')
        Column({ space: Spacing.lg }) {
          this.sideCards()
        }
        .width(SIDE_WIDTH)
        .height('100%')
      } else {
        Column({ space: Spacing.lg }) {
          Column() {
            this.infoCard()
          }
          .layoutWeight(1)
          this.toolsCard()
        }
        .layoutWeight(1)
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.xl)
    .alignItems(VerticalAlign.Top)
    .clip(true)
  }

  // ---- 左：设备预览 + 快速访问 ----

  /**
   * 远程设备专用。上：屏幕预览按截图比例显示（左上对齐），操作按钮与截图同宽对齐；下：常用文件夹。
   */
  @Builder
  preview() {
    Column({ space: Spacing.lg }) {
      Column({ space: Spacing.md }) {
        if (this.shot(this.device) !== undefined) {
          Image(`file://${(this.shot(this.device) as Screenshot).path}`)
            .width(this.shotWidth())
            .height(this.shotHeight())
            .objectFit(ImageFit.Contain)
            .borderRadius(Radius.md)
        } else {
          Column({ space: Spacing.sm }) {
            if (this.store.shooting) {
              LoadingProgress()
                .width(IconSize.lg)
                .height(IconSize.lg)
            } else {
              SymbolGlyph(this.deviceSymbol(this.device.kind))
                .fontSize(64)
                .fontColor([AppColor.textTertiary])
            }
            Text(this.store.shooting ? '正在获取屏幕…' :
              (this.store.screenUnavailable.get(this.device.id) ?? '暂无屏幕预览'))
              .fontSize(FontSize.body2)
              .fontColor(AppColor.textSecondary)
          }
          .width(PREVIEW_INNER)
          .height(SHOT_MAX_HEIGHT)
          .justifyContent(FlexAlign.Center)
          .borderRadius(Radius.md)
          .backgroundColor(AppColor.bgGrid)
        }
        Row({ space: Spacing.sm }) {
            this.smallButton('重启', false, () => {
              void this.confirm('重启设备？', `${this.device.name} 将立即重启，连接会暂时断开。`, '重启', () => {
                void this.store.reboot(this.device.id);
              });
            })
            this.smallButton('关机', true, () => {
              void this.confirm('关闭设备？', `${this.device.name} 将立即关机，需要在设备上手动开机。`, '关机', () => {
                void this.store.shutdown(this.device.id);
              });
            })
            this.smallButton(this.store.shooting ? '截图中' : '刷新', false, () => {
              void this.store.captureScreenshot(this.device.id);
            })
          }
          .width(this.shot(this.device) !== undefined ? this.shotWidth() : PREVIEW_INNER)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(Spacing.md)
      .borderRadius(Radius.lg)
      .backgroundColor(AppColor.bgSurface)

      Column() {
        this.quickAccess()
      }
      .layoutWeight(1)
    }
    .width(PREVIEW_WIDTH)
    .height('100%')
  }

  @Builder
  quickAccess() {
    Column({ space: Spacing.sm }) {
      Text('快速访问')
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textSecondary)
        .width('100%')
      Grid() {
        ForEach(QUICK_FOLDERS, (folder: QuickFolder) => {
          GridItem() {
            Row({ space: Spacing.xs }) {
              SymbolGlyph(folder.symbol)
                .fontSize(IconSize.sm)
                .fontColor([AppColor.accent])
              Text(folder.title)
                .fontSize(FontSize.body2)
                .fontColor(AppColor.textPrimary)
                .maxLines(1)
            }
            .width('100%')
            .height(36)
            .padding({ left: Spacing.sm })
            .borderRadius(Radius.sm)
            .backgroundColor(AppColor.tagBg)
            .onClick(() => {
              this.store.openFolder(`${USER_DOCS}/${folder.dir}`);
            })
          }
        }, (folder: QuickFolder) => folder.dir)
      }
      .columnsTemplate('1fr 1fr')
      .rowsGap(Spacing.sm)
      .columnsGap(Spacing.sm)
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.md)
    .borderRadius(Radius.lg)
    .backgroundColor(AppColor.bgSurface)
  }

  // ---- 中：设备信息 ----

  @Builder
  infoCard() {
    Column() {
      Row({ space: Spacing.lg }) {
        // 没有屏幕预览时（本机、窄窗口）在标题处给出设备图标
        if (this.isLocal(this.device) || this.paneWidth < WIDE_VP) {
          SymbolGlyph(this.deviceSymbol(this.device.kind))
            .fontSize(48)
            .fontColor([AppColor.accent])
        }
      Column({ space: Spacing.xs }) {
        Text(this.device.name)
          .fontSize(FontSize.display)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: Spacing.xs }) {
          Tag({ text: this.device.state === ConnState.CONNECTED ? '已连接' : '未连接', accent: this.device.state === ConnState.CONNECTED })
          Tag({ text: this.device.transport })
          if (this.overview.apiVersion.length > 0) {
            Tag({ text: `API ${this.overview.apiVersion}` })
          }
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: Spacing.lg, right: Spacing.lg, top: Spacing.lg, bottom: Spacing.md })

      Divider()
        .color(AppColor.divider)
        .margin({ left: Spacing.lg, right: Spacing.lg })

      Column() {
        ForEach(this.infoItems(this.device, this.overview), (item: InfoItem) => {
          this.infoRow(item.name, item.value)
        }, (item: InfoItem) => `${item.name}|${item.value}`)
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ top: Spacing.xs, bottom: Spacing.xs })
      .clip(true)
    }
    .width('100%')
    .height('100%')
    .borderRadius(Radius.lg)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  infoRow(name: string, value: string) {
    Row({ space: Spacing.md }) {
      Text(name)
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textSecondary)
      Text(value.length > 0 ? value : '—')
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textPrimary)
        .textAlign(TextAlign.End)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .ellipsisMode(EllipsisMode.CENTER)
        .copyOption(CopyOptions.LocalDevice)
    }
    .width('100%')
    .height(INFO_ROW)
    .padding({ left: Spacing.lg, right: Spacing.lg })
  }

  // ---- 右：存储 / 内存 / 工具 ----

  @Builder
  sideCards() {
    this.metricTile('存储', this.overview.storageTotal.length > 0 ? `${this.overview.storageUsed} / ${this.overview.storageTotal}` : '—',
      `已用 ${this.overview.storagePercent}%`, this.overview.storageTotal.length > 0 ? this.overview.storagePercent : -1)
    this.metricTile('内存', this.formatKb(this.overview.memTotalKb),
      this.overview.memAvailableKb > 0 ? `可用 ${this.formatKb(this.overview.memAvailableKb)}` : '',
      this.overview.memTotalKb > 0 ? Math.round((1 - this.overview.memAvailableKb / this.overview.memTotalKb) * 100) : -1)
    this.toolsCard()
  }

  /** percent < 0 不画进度条 */
  @Builder
  metricTile(title: string, value: string, caption: string, percent: number) {
    Column({ space: Spacing.sm }) {
      Row() {
        Text(title)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
          .layoutWeight(1)
        Text(caption)
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textTertiary)
      }
      .width('100%')
      Text(value)
        .fontSize(FontSize.title)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppColor.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (percent >= 0) {
        Progress({ value: percent, total: 100, type: ProgressType.Linear })
          .width('100%')
          .color(percent >= 90 ? AppColor.danger : AppColor.accent)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(Spacing.lg)
    .borderRadius(Radius.lg)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  toolsCard() {
    Column({ space: Spacing.sm }) {
      Text('常用工具')
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textSecondary)
        .width('100%')
      Grid() {
        ForEach(this.tools(this.device), (tool: ToolItem) => {
          GridItem() {
            Column({ space: Spacing.xs }) {
              SymbolGlyph(tool.symbol)
                .fontSize(IconSize.md)
                .fontColor([tool.danger ? AppColor.danger : AppColor.accent])
              Text(tool.title)
                .fontSize(FontSize.caption)
                .fontColor(tool.danger ? AppColor.danger : AppColor.textPrimary)
                .maxLines(1)
            }
            .width('100%')
            .height(60)
            .justifyContent(FlexAlign.Center)
            .borderRadius(Radius.md)
            .backgroundColor(AppColor.tagBg)
            .onClick(() => {
              tool.action();
            })
          }
        }, (tool: ToolItem) => tool.title)
      }
      .columnsTemplate('1fr 1fr 1fr')
      .rowsGap(Spacing.sm)
      .columnsGap(Spacing.sm)
      .width('100%')
      .height(this.tools(this.device).length > 3 ? 128 : 60)
    }
    .width('100%')
    .padding(Spacing.lg)
    .borderRadius(Radius.lg)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  smallButton(title: string, danger: boolean, action: () => void) {
    Button(title, { type: ButtonType.Capsule })
      .fontSize(FontSize.body2)
      .height(32)
      .layoutWeight(1)
      .backgroundColor(AppColor.tagBg)
      .fontColor(danger ? AppColor.danger : AppColor.textPrimary)
      .enabled(this.store.busyAction.length === 0)
      .onClick(() => {
        action();
      })
  }

  // ---- 数据 ----

  private infoItems(device: DeviceInfo, overview: DeviceOverview): InfoItem[] {
    const shot: Screenshot | undefined = this.shot(device);
    const cpu: string = [overview.cpuAbi, overview.cpuCores > 0 ? `${overview.cpuCores} 核` : '']
      .filter((part: string) => part.length > 0).join(' · ');
    return [
      { name: '系统版本', value: overview.osFullName },
      { name: '软件版本', value: overview.softwareVersion },
      { name: '型号', value: [overview.brand, overview.model].filter((part: string) => part.length > 0).join(' ') },
      { name: '设备类型', value: overview.deviceType },
      { name: '制造商', value: overview.manufacturer },
      { name: '硬件版本', value: overview.hardwareVersion },
      { name: '安全补丁', value: overview.securityPatch },
      { name: '内核', value: overview.kernel },
      { name: '处理器', value: cpu },
      { name: '屏幕分辨率', value: shot !== undefined && shot.width > 0 ? `${shot.width} × ${shot.height}` : '' },
      { name: 'UDID', value: overview.udid },
      { name: '连接', value: device.transport }
    ];
  }

  private tools(device: DeviceInfo): ToolItem[] {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const items: ToolItem[] = [
      { symbol: $r('sys.symbol.square_grid_2x2'), title: '应用管理', danger: false,
        action: () => this.store.selectSection(Feature.APPS) },
      { symbol: $r('sys.symbol.square_and_arrow_down'), title: installLabel(this.store).replace('安装 HAP 到', '装到'),
        danger: false, action: () => {
          void pickAndInstall(context, this.store);
        } }
    ];
    if (!this.isLocal(device)) {
      items.push({ symbol: $r('sys.symbol.camera'), title: '截图', danger: false,
        action: () => this.store.selectSection(Feature.SCREENSHOT) });
      items.push({ symbol: $r('sys.symbol.folder'), title: '文件', danger: false,
        action: () => this.store.selectSection(Feature.FILES) });
    }
    items.push({ symbol: $r('sys.symbol.doc_text'), title: '日志', danger: false,
      action: () => this.store.selectSection(Feature.LOGS) });
    items.push({ symbol: $r('sys.symbol.trash'), title: '忘记设备', danger: true,
      action: () => {
        void this.confirm('忘记这台设备？', `将断开并移除 ${device.name}，之后需要重新连接。`, '忘记', () => {
          void this.store.removeDevice(device.id);
        });
      } });
    return items;
  }

  private async confirm(title: string, message: string, okText: string, action: () => void): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: title,
        message: message,
        buttons: [
          { text: '取消', color: AppColor.textSecondary },
          { text: okText, color: AppColor.danger }
        ]
      });
      if (result.index === 1) {
        action();
      }
    } catch (_) {
      // 对话框被关闭：视为取消
    }
  }

  /** 截图按比例缩放：先限宽，再限高 */
  private shotWidth(): number {
    const shot: Screenshot | undefined = this.shot(this.device);
    if (shot === undefined || shot.width <= 0 || shot.height <= 0) {
      return PREVIEW_INNER;
    }
    return Math.min(PREVIEW_INNER, SHOT_MAX_HEIGHT * shot.width / shot.height);
  }

  private shotHeight(): number {
    const shot: Screenshot | undefined = this.shot(this.device);
    if (shot === undefined || shot.width <= 0 || shot.height <= 0) {
      return SHOT_MAX_HEIGHT;
    }
    return this.shotWidth() * shot.height / shot.width;
  }

  private shot(device: DeviceInfo): Screenshot | undefined {
    return this.store.latestShot(device.id);
  }

  private isLocal(device: DeviceInfo): boolean {
    return device.id.startsWith('127.0.0.1:');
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

  private formatKb(kb: number): string {
    if (kb <= 0) {
      return '—';
    }
    const gb: number = kb / 1024 / 1024;
    return gb >= 1 ? `${gb.toFixed(1)} GB` : `${Math.round(kb / 1024)} MB`;
  }
}
