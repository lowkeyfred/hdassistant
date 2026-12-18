import { HdsBarLayoutMode, HdsBarStyle, HdsSideBar, HdsTabs } from '@kit.UIDesignKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SymbolGlyphModifier, UIContext } from '@kit.ArkUI';
import { AppColor, DecorButton, PaneWidth, Spacing } from '../common/DesignTokens';
import { BreakpointObserver, LayoutSize } from '../common/BreakpointObserver';
import { WindowEnv, windowEnv } from '../common/WindowEnv';
import { Feature, FeatureInfo } from '../model/Models';
import { ShellStore } from '../viewmodel/ShellStore';
import { SidePane } from '../view/SidePane';
import { TitleBar } from '../view/TitleBar';
import { AppListPane } from '../view/AppListPane';
import { AppDetailPane } from '../view/AppDetailPane';
import { SectionPlaceholder } from '../view/SectionPlaceholder';
import { SettingsPane } from '../view/SettingsPane';
import { OverviewPane } from '../view/OverviewPane';
import { ScreenshotPane } from '../view/ScreenshotPane';
import { LogsPane } from '../view/LogsPane';
import { FilesPane } from '../view/FilesPane';
import { SigningPane } from '../view/SigningPane';
import { WelcomeGuide } from '../view/WelcomeGuide';
import { appSettings } from '../services/AppSettings';
import { EmptyState } from '../view/CommonWidgets';
import { HdcService } from '../services/HdcService';
import { AccountService } from '../services/AccountService';
import { CredentialStore } from '../services/CredentialStore';
import { IconCache } from '../services/IconCache';
import { DeviceCache } from '../services/DeviceCache';
import { StoreInfoService } from '../services/StoreInfoService';
import { common } from '@kit.AbilityKit';

/** 侧栏收起时悬浮页签里的分区 */
const TAB_SECTIONS: Feature[] = [Feature.OVERVIEW, Feature.APPS, Feature.SIGNING, Feature.FILES];

/** 应用详情在导航栈里的路由名 */
const ROUTE_APP: string = 'app';

/**
 * 鸿蒙调试助手外壳（三栏骨架沿用 Otter）。
 *
 * ```text
 * HdsSideBar（A 栏：设备 + 功能分区）
 *   └ 内容 = Column { TitleBar（横跨 B/C）, Navigation { B 栏：列表 | C 栏：详情 } }
 * ```
 *
 * 分栏判据是 B/C 的实测宽度能否同时装下「最小列表 + 最小详情」，而不是 NavigationMode.Auto：
 * 侧栏嵌入 / 浮层、展开与否都会改变留给 B/C 的宽度。
 */
@Entry
@ComponentV2
struct Index {
  @Local store: ShellStore = new ShellStore();
  /** 首次使用引导（全屏模态） */
  @Local showWelcome: boolean = false;
  @Local env: WindowEnv = windowEnv;
  /** 初始取最宽档位，避免首帧先画窄布局再跳变；aboutToAppear 立刻纠正 */
  @Local layout: LayoutSize = LayoutSize.EXPANDED;
  @Local sidebarOpen: boolean = true;
  /** B/C 当前是否分栏：唯一写入点是 Navigation 的形态回报 */
  @Local isSplit: boolean = true;
  @Local navStack: NavPathStack = new NavPathStack();
  /** B/C 栏实测宽度 */
  @Local navAreaWidth: number = 0;
  @Local avoidTop: number = 0;
  @Local avoidBottom: number = 0;
  @Local avoidLeft: number = 0;
  @Local avoidRight: number = 0;
  /** 标题条右侧为系统三键预留的宽度（vp） */
  @Local titleInset: number = 0;

  private breakpoints: BreakpointObserver = new BreakpointObserver();

  aboutToAppear(): void {
    const initial: LayoutSize = this.breakpoints.attach(this.getUIContext(), (size: LayoutSize) => {
      this.applyLayout(size);
    });
    this.layout = initial;
    this.sidebarOpen = initial === LayoutSize.EXPANDED;
    this.isSplit = this.shouldSplit();
    this.syncWindowEnv();
    const host: common.Context | undefined = this.getUIContext().getHostContext();
    if (host !== undefined) {
      HdcService.getInstance().init(host);
      AccountService.getInstance().init(host.filesDir);
      CredentialStore.init(host.filesDir);
      IconCache.init(host.filesDir);
      StoreInfoService.getInstance().init(host.filesDir);
      DeviceCache.init(host.filesDir);
      this.store.start(host.filesDir, host.cacheDir);
    }
    if (!appSettings.onboarded) {
      this.openWelcome();
    }
  }

  aboutToDisappear(): void {
    this.breakpoints.detach();
    this.store.stop();
  }

  @Monitor('env.avoidTopPx', 'env.avoidBottomPx', 'env.avoidLeftPx', 'env.avoidRightPx',
    'env.titleButtonWidthVp', 'env.decorHidden')
  onWindowEnvChange(): void {
    this.syncWindowEnv();
  }

  /** 壳阶段的操作反馈统一走 toast */
  @Monitor('store.toast')
  onToast(): void {
    if (this.store.toast.length === 0) {
      return;
    }
    try {
      this.getUIContext().getPromptAction().showToast({ message: this.store.toast });
    } catch (_) {
      // toast 只是反馈，失败不影响状态
    }
    this.store.toast = '';
  }

  /** 换设备或换分区后，详情栈要回到与当前内容一致的状态 */
  @Monitor('store.currentDeviceId', 'store.section')
  onContextChange(): void {
    this.navStack.clear(false);
    this.ensureDetailOnStack();
  }

  build() {
    // 根节点叠两层：主界面；首次使用引导（窗口内居中卡片 + 拦截点击的浅遮罩）
    Stack() {
      this.mainLayer()
      if (this.showWelcome) {
        Column() {
          WelcomeGuide({
            store: this.store,
            onFinish: () => {
              this.closeWelcome();
            }
          })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        // 电脑上弹出框靠阴影区分层级，遮罩只做轻微压暗并拦截背后的点击
        .backgroundColor('#26000000')
        .onClick(() => {})
        .transition(TransitionEffect.OPACITY.animation({ duration: 200 }))
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  mainLayer() {
    // HdsSideBar 是外置 struct，不能直接作为 @Entry 的根节点，外面包一层容器
    Column() {
      HdsSideBar({
        sideBarPanelBuilder: (): void => {
          this.sidePanel()
        },
        contentPanelBuilder: (): void => {
          this.contentPanel()
        },
        sideBarContainerType: this.sideBarType(),
        isShowSideBar: this.sidebarOpen,
        onChange: (shown: boolean) => {
          this.sidebarOpen = shown;
        },
        sideBarWidth: this.sideBarWidth(),
        minSideBarWidth: PaneWidth.navMin,
        maxSideBarWidth: this.sideBarType() === SideBarContainerType.Embed ? PaneWidth.navMaxEmbed : PaneWidth.navMaxOverlay,
        minContentWidth: this.layout === LayoutSize.EXPANDED ? PaneWidth.listMin + PaneWidth.inspectorMin : PaneWidth.listMin,
        autoHide: true,
        isSideBarBlur: true,
        contentAreaMask: this.sideBarType() === SideBarContainerType.Overlay,
        swipeEnabled: true,
        scaleContentEnabled: this.sideBarType() !== SideBarContainerType.Overlay,
        // 不传 sideBarColor：它是不透明填充，会盖掉 HdsSideBar 自带的侧栏材质
        contentColor: AppColor.bgBase
      })
        .width('100%')
        .layoutWeight(1)
        // 设置：半模态（与连接设备的半模态挂在不同节点上）
        // 设置：居中面板（与原版一致；电脑上不用手机形态的底部面板）
        .bindSheet(this.store.settingsSheetVisible, this.settingsSheet(), {
          preferType: SheetType.CENTER,
          width: 640,
          height: 640,
          title: { title: '设置' },
          showClose: true,
          onWillDisappear: () => {
            this.store.settingsSheetVisible = false;
          }
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.bgBase)
    .padding({
      top: this.avoidTop,
      bottom: this.avoidBottom,
      left: this.avoidLeft,
      right: this.avoidRight
    })
  }

  @Builder
  settingsSheet() {
    SettingsPane({
      onOpenGuide: () => {
        this.store.settingsSheetVisible = false;
        // 等设置半模态收起再打开引导，避免两个模态叠在一起
        setTimeout(() => {
          this.openWelcome();
        }, 300);
      }
    })
  }

  private openWelcome(): void {
    hilog.info(0x0000, 'Index', 'open welcome guide');
    this.showWelcome = true;
  }

  private closeWelcome(): void {
    appSettings.setOnboarded(true);
    this.showWelcome = false;
  }

  /** 还没有任何设备：空状态 + 连接入口（连接页本身在半模态里） */
  @Builder
  noDevice() {
    Column({ space: Spacing.lg }) {
      EmptyState({
        symbol: $r('sys.symbol.phone'),
        title: '还没有连接设备',
        message: '通过无线调试连接手机、平板，或输入调试端口连接这台电脑'
      })
        .height('auto')
      Button('连接设备', { type: ButtonType.Capsule })
        .height(36)
        .padding({ left: Spacing.xl, right: Spacing.xl })
        .onClick(() => {
          this.store.showConnectPage(this.sidebarOpen ? 'sidebar' : 'title');
        })
    }
    .layoutWeight(1)
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(AppColor.bgGrid)
  }

  @Builder
  sidePanel() {
    SidePane({
      store: this.store,
      showClose: this.sideBarType() === SideBarContainerType.Overlay,
      onRequestClose: () => {
        this.sidebarOpen = false;
      }
    })
  }

  @Builder
  contentPanel() {
    Column() {
      TitleBar({
        store: this.store,
        layout: this.layout,
        sidebarOpen: this.sidebarOpen,
        detailOpen: !this.isSplit && this.navStack.size() > 0,
        trailingInset: this.titleInset,
        onToggleNav: () => {
          this.sidebarOpen = !this.sidebarOpen;
        },
        onBack: () => {
          this.navStack.pop(true);
        }
      })
      // HdsTabs 常驻（概览 / 应用 / 签名 / 文件）：收起、展开侧栏只切换页签栏显隐，页面不重建，不闪烁。
      // 其他分区（日志、截图）叠在上方显示，此时点页签可直接切回。
      Stack() {
        this.floatingTabs()
        if (!this.inTabs(this.store.section)) {
          Column() {
            this.sectionContent()
          }
          .width('100%')
          .height('100%')
          .backgroundColor(AppColor.bgBase)
        }
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  /** 不在页签里的分区（以及没有设备等兜底）按当前分区渲染 */
  @Builder
  sectionContent() {
    Column() {
      if (this.store.section === Feature.SIGNING) {
        SigningPane({ store: this.store })
          .layoutWeight(1)
      } else if (this.store.currentDeviceId.length === 0) {
        this.noDevice()
      } else if (this.store.section === Feature.OVERVIEW && this.store.sectionAvailable) {
        OverviewPane({ store: this.store })
          .layoutWeight(1)
      } else if (this.store.section === Feature.APPS && this.store.sectionAvailable) {
        this.appsNavigation()
      } else if (this.store.section === Feature.SCREENSHOT && this.store.sectionAvailable) {
        ScreenshotPane({ store: this.store })
          .layoutWeight(1)
      } else if (this.store.section === Feature.LOGS && this.store.sectionAvailable) {
        // key 带设备：切换设备时重建页面，重新绑定日志会话
        LogsPane({ store: this.store })
          .layoutWeight(1)
          .key(`logs-${this.store.currentDeviceId}`)
      } else if (this.store.section === Feature.FILES && this.store.sectionAvailable) {
        FilesPane({ store: this.store })
          .layoutWeight(1)
          .key(`files-${this.store.currentDeviceId}`)
      } else {
        SectionPlaceholder({ store: this.store, sidebarOpen: this.sidebarOpen })
          .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  floatingTabs() {
    HdsTabs({ barPosition: BarPosition.End, index: this.currentTabIndex() }) {
      ForEach(this.tabSections(), (info: FeatureInfo) => {
        TabContent() {
          this.tabBody(info.section)
        }
        .tabBar(new BottomTabBarStyle({ normal: new SymbolGlyphModifier(info.symbol) }, info.title))
      }, (info: FeatureInfo) => info.section)
    }
    .barOverlap(true)
    // 侧栏展开时不显示页签栏；收起时为悬浮式。HdsTabs 没有对齐属性，只有配了 MiniBar 才按
    // 「底部页签 · 左右布局」在宽窗口把页签放到左下角（布局 C）；MiniBar 留空、无背景，右侧不放东西

    .barHeight(this.sidebarOpen ? 0 : 56)
    .barFloatingStyle(this.sidebarOpen ? undefined : {
      barBottomMargin: 16,
      miniBar: {
        miniBarBuilder: (): void => {
          this.miniBar()
        },
        enableMiniBarBackground: false,
        miniBarStyle: HdsBarStyle.COLLAPSE,
        barLayoutMode: HdsBarLayoutMode.HORIZONTAL
      }
    })
    .scrollable(false)
    .width('100%')
    .height('100%')
    // 只响应用户点击：index 绑定在叠加其他分区时会回到 0，onChange 会误切分区
    .onTabBarClick((index: number) => {
      const tabs: FeatureInfo[] = this.tabSections();
      if (index >= 0 && index < tabs.length) {
        this.store.selectSection(tabs[index].section);
      }
    })
  }

  /** 页签内容：每个 TabContent 的分区固定，按值传参不会出现不刷新的问题 */
  @Builder
  tabBody(section: Feature) {
    if (section === Feature.SIGNING) {
      SigningPane({ store: this.store })
    } else if (this.store.currentDeviceId.length === 0) {
      this.noDevice()
    } else if (!this.store.availableFor(section)) {
      SectionPlaceholder({ store: this.store, sidebarOpen: this.sidebarOpen })
    } else if (section === Feature.OVERVIEW) {
      OverviewPane({ store: this.store })
    } else if (section === Feature.APPS) {
      this.appsNavigation()
    } else if (section === Feature.FILES) {
      FilesPane({ store: this.store })
        .key(`files-${this.store.currentDeviceId}`)
    }
  }

  /** 空 MiniBar：只用来让页签按左右布局靠左 */
  @Builder
  miniBar() {
    Column()
      .width(0)
      .height(0)
  }

  private inTabs(section: Feature): boolean {
    return this.tabSections().some((info: FeatureInfo) => info.section === section);
  }

  private tabSections(): FeatureInfo[] {
    return this.store.visibleFeatures().filter((info: FeatureInfo) => TAB_SECTIONS.includes(info.section));
  }

  private currentTabIndex(): number {
    return Math.max(0, this.tabSections().findIndex((info: FeatureInfo) => info.section === this.store.section));
  }

  @Builder
  appsNavigation() {
    Navigation(this.navStack) {
      AppListPane({
        store: this.store,
        onAppOpened: () => {
          this.openDetail();
        }
      })
    }
    .mode(this.shouldSplit() ? NavigationMode.Split : NavigationMode.Stack)
    .onNavigationModeChange((mode: NavigationMode) => {
      const nextSplit: boolean = mode === NavigationMode.Split;
      if (this.isSplit && !nextSplit) {
        // 退到单栏：详情回到「栈上的一页」语义，由点击列表重新推入
        this.navStack.clear(false);
      }
      this.isSplit = nextSplit;
      this.ensureDetailOnStack();
    })
    .navBarWidth(this.listWidth())
    .navBarWidthRange([PaneWidth.listMin, Math.max(PaneWidth.listMax, PaneWidth.listMin)])
    .divider({ color: AppColor.divider })
    .minContentWidth(PaneWidth.inspectorMin)
    .hideTitleBar(true)
    .navDestination(this.appDestination)
    .width('100%')
    .layoutWeight(1)
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      this.navAreaWidth = newArea.width as number;
    })
  }

  @Builder
  appDestination(_name: string) {
    NavDestination() {
      AppDetailPane({ store: this.store })
    }
    .hideTitleBar(true)
    .backgroundColor(AppColor.bgSurface)
    // 分栏时详情是常驻右栏，不让返回手势把它弹成空白；单栏时放行出栈
    .onBackPressed((): boolean => this.isSplit)
  }

  private sideBarType(): SideBarContainerType {
    return this.layout === LayoutSize.EXPANDED ? SideBarContainerType.Embed : SideBarContainerType.Overlay;
  }

  private sideBarWidth(): Length {
    if (this.layout === LayoutSize.EXPANDED) {
      return PaneWidth.navRatio;
    }
    return this.layout === LayoutSize.MEDIUM ? PaneWidth.navRatioMd : PaneWidth.navRatioSm;
  }

  /** 列表与详情能否并排：首帧还没量到宽度时按档位预判 */
  private shouldSplit(): boolean {
    if (this.navAreaWidth <= 0) {
      return this.layout === LayoutSize.EXPANDED;
    }
    return this.navAreaWidth >= PaneWidth.listMin + PaneWidth.inspectorMin;
  }

  /** 列表栏宽度：先给详情留出目标宽度，其余给列表 */
  private listWidth(): number {
    if (this.navAreaWidth <= 0) {
      return PaneWidth.listMin;
    }
    const forList: number = Math.min(PaneWidth.listMax, this.navAreaWidth - PaneWidth.inspector);
    return Math.max(PaneWidth.listMin, forList);
  }

  /** 单栏：推入详情页；分栏：保证详情常驻 */
  private openDetail(): void {
    if (!this.isSplit) {
      // 抽屉形态下侧栏盖着内容，打开详情时收起
      if (this.sideBarType() === SideBarContainerType.Overlay) {
        this.sidebarOpen = false;
      }
      if (this.navStack.size() === 0) {
        this.navStack.pushPathByName(ROUTE_APP, '', true);
      }
      return;
    }
    this.ensureDetailOnStack();
  }

  private ensureDetailOnStack(): void {
    if (this.isSplit && this.store.section === Feature.APPS && this.navStack.size() === 0) {
      this.navStack.pushPathByName(ROUTE_APP, '', false);
    }
  }

  private applyLayout(size: LayoutSize): void {
    this.layout = size;
    // 宽屏侧栏默认常驻；抽屉形态默认收起，按需拉出
    this.sidebarOpen = size === LayoutSize.EXPANDED;
  }

  /** 避让区域是 px 要换算；三键区宽度已是 vp，不能再换算 */
  private syncWindowEnv(): void {
    const context: UIContext = this.getUIContext();
    this.avoidTop = context.px2vp(this.env.avoidTopPx);
    this.avoidBottom = context.px2vp(this.env.avoidBottomPx);
    this.avoidLeft = context.px2vp(this.env.avoidLeftPx);
    this.avoidRight = context.px2vp(this.env.avoidRightPx);
    this.titleInset = this.env.decorHidden ? this.env.titleButtonWidthVp + DecorButton.spacing : 0;
  }
}
