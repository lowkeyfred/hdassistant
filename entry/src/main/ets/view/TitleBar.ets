import { AppColor, FontSize, Material, MATERIAL_OPTIONS, PaneWidth, Radius, Spacing } from '../common/DesignTokens';
import { LayoutSize } from '../common/BreakpointObserver';
import { mainImmersive } from '../common/WindowImmersive';
import { Feature } from '../model/Models';
import { LoadState, ShellStore } from '../viewmodel/ShellStore';
import { IconButton } from './CommonWidgets';
import { ConnectPane } from './ConnectPane';
import { common } from '@kit.AbilityKit';
import { installLabel, pickAndInstall } from './InstallLauncher';

/**
 * 内容区标题条：横跨 B/C 栏，挂在 Navigation 之上，所以分栏分割线切不到它。
 *
 * 从左到右：导航开关 →（单栏详情时）返回 → 标题 → 拖动区 → 搜索 → 操作 → 三键避让。
 * 窄窗口不等比缩小，而是换组织方式：搜索框收成图标。
 */
@ComponentV2
export struct TitleBar {
  @Param @Require store: ShellStore;
  @Param layout: LayoutSize = LayoutSize.EXPANDED;
  @Param sidebarOpen: boolean = false;
  @Param detailOpen: boolean = false;
  /** 右侧为系统三键预留的宽度（vp）；>0 表示有三键，按钮取三键同档尺寸 */
  @Param trailingInset: number = 0;
  @Event onToggleNav: () => void = () => {};
  @Event onBack: () => void = () => {};
  @Local searching: boolean = false;

  build() {
    Row({ space: Spacing.sm }) {
      IconButton({
        symbol: this.sidebarOpen ? $r('sys.symbol.close_sidebar') : $r('sys.symbol.open_sidebar'),
        label: this.sidebarOpen ? '收起侧栏' : '展开侧栏',
        compact: this.compact(),
        onTap: () => {
          this.onToggleNav();
        }
      })
      if (this.detailOpen) {
        IconButton({
          symbol: $r('sys.symbol.chevron_left'),
          label: '返回列表',
          compact: this.compact(),
          onTap: () => {
            this.onBack();
          }
        })
      }
      Column({ space: Spacing.xxs }) {
        Text(this.store.sectionInfo.title)
          .fontSize(FontSize.subtitle)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
        Text(this.store.currentDevice?.name ?? '未连接设备')
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .constraintSize({ minWidth: 72 })

      // 拖动区：吃掉剩余宽度；按下开始拖动窗口，双击最大化 / 还原
      Blank()
        .layoutWeight(1)
        .height('100%')
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            mainImmersive.startMoving();
          }
        })
        .gesture(TapGesture({ count: 2 }).onAction(() => {
          mainImmersive.toggleMaximizeRestore();
        }))

      if (this.store.section === Feature.APPS && this.store.sectionAvailable) {
        this.searchControl()
      }
      if (this.store.section === Feature.APPS || this.store.section === Feature.OVERVIEW) {
        IconButton({
          symbol: $r('sys.symbol.square_and_arrow_down'),
          label: installLabel(this.store),
          compact: this.compact(),
          onTap: () => {
            void pickAndInstall(this.getUIContext().getHostContext() as common.UIAbilityContext, this.store);
          }
        })
      }
      if ((this.store.section === Feature.APPS || this.store.section === Feature.OVERVIEW) &&
        this.store.sectionAvailable && this.store.currentDeviceId.length > 0) {
        IconButton({
          symbol: $r('sys.symbol.arrow_clockwise'),
          label: '刷新',
          compact: this.compact(),
          isEnabled: this.store.appsState !== LoadState.LOADING && this.store.overviewState !== LoadState.LOADING,
          onTap: () => {
            void this.store.refreshCurrent();
          }
        })
      }
      // 侧栏收起时：连接设备入口移到标题栏（跟手面板指向此按钮）
      if (!this.sidebarOpen) {
        Column() {
          IconButton({
            symbol: $r('sys.symbol.plus'),
            label: '连接设备',
            compact: this.compact(),
            onTap: () => {
              this.store.showConnectPage('title');
            }
          })
        }
        .bindSheet(this.store.connectSheetVisible && this.store.connectSource === 'title', this.connectSheet(), {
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
      // 设置：固定在标题栏右侧，打开居中面板
      IconButton({
        symbol: $r('sys.symbol.gearshape'),
        label: '设置',
        compact: this.compact(),
        onTap: () => {
          this.store.settingsSheetVisible = true;
        }
      })
    }
    .width('100%')
    .height(PaneWidth.bar)
    .padding({ left: Spacing.md, right: Spacing.md + this.trailingInset })
    .backgroundBlurStyle(Material.titleBar, MATERIAL_OPTIONS)
  }

  @Builder
  searchControl() {
    if (this.layout === LayoutSize.EXPANDED || this.searching) {
      Search({ value: this.store.query, placeholder: '搜索应用或包名' })
        .width(this.layout === LayoutSize.EXPANDED ? 220 : 160)
        .height(32)
        .borderRadius(Radius.full)
        .onChange((value: string) => {
          this.store.query = value;
        })
        .onSubmit(() => {
          if (this.layout !== LayoutSize.EXPANDED && this.store.query.length === 0) {
            this.searching = false;
          }
        })
    } else {
      IconButton({
        symbol: $r('sys.symbol.magnifyingglass'),
        label: '搜索',
        compact: this.compact(),
        onTap: () => {
          this.searching = true;
        }
      })
    }
  }

  @Builder
  connectSheet() {
    ConnectPane({ store: this.store })
  }

  private compact(): boolean {
    return this.trailingInset > 0;
  }
}
