import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DECOR_HEIGHT_VP, WindowEnv, windowEnv } from './WindowEnv';

const DOMAIN: number = 0x0000;
const TAG: string = 'WindowImmersive';
/** 窗口装饰 / 会话管理能力；自由窗口的标题栏控制挂在这个 syscap 下 */
const SYSCAP_SESSION_MANAGER: string = 'SystemCapability.Window.SessionManager';

/**
 * 窗口沉浸式配置。
 *
 * 官方《窗口沉浸式》明确区分两条路径，**不能一套代码通吃**：
 *
 * - **自由窗口**（PC / 2in1 默认就是自由窗口）：沉浸式 = `setWindowDecorVisible(false)`
 *   隐藏窗口标题栏，窗口即进入沉浸式布局。此状态下
 *   `setWindowLayoutFullScreen()` / `setSpecificSystemBarEnabled()` / `setWindowSystemBarEnable()`
 *   仅非自由窗口的主窗口支持调用，**在自由窗口下调用不生效**。
 * - **非自由窗口**（手机 / 平板）：`setWindowLayoutFullScreen(true)` + 避让区域布局。
 *
 * 两条路径最终都靠避让区域（AvoidArea）保证内容不被系统 UI 压住。
 *
 * 每个窗口一个实例（主窗口、安装器同进程），各自的状态写进各自的 WindowEnv，互不覆盖。
 */
export class WindowImmersive {
  private readonly env: WindowEnv;
  /** 一体化标题栏高度（vp），同时传给 setWindowDecorHeight */
  private readonly decorHeight: number;
  private win: window.Window | undefined = undefined;
  /**
   * 最近一次的窗口状态。
   *
   * 用来判断"现在能不能开始拖动窗口"：窗口处于最大化 / 全屏时，
   * 窗口管理器会把 `startMoving()` 理解成"先还原成小窗再跟随光标"，
   * 于是**单击标题栏就会把窗口还原**——这就是"单击就变小窗"的来源。
   * 所以只有 FLOATING（已经是浮动小窗）时才允许开始拖动。
   */
  private status: window.WindowStatusType = window.WindowStatusType.UNDEFINED;

  constructor(env: WindowEnv, decorHeight: number) {
    this.env = env;
    this.decorHeight = decorHeight;
  }

  /**
   * 在内容加载完成后调用。
   * 必须在窗口已创建之后：`getMainWindowSync()` 要拿到主窗口句柄。
   */
  attach(windowStage: window.WindowStage): void {
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      this.win = win;
      this.setupDecor(win);
      this.syncAvoidArea(win);
      this.syncTitleButton(win);

      // 避让区域会随全屏/悬浮/分屏切换、旋转、折叠、跨设备流转而变
      win.on('avoidAreaChange', () => {
        this.syncAvoidArea(win);
      });

      // 三键区位置随窗口尺寸、装饰状态变化而变。
      // 这是**唯一**可靠的取值途径：attach 时窗口尚未完成布局，
      // 同步调 getTitleButtonRect() 会拿到 0，预留宽度就是 0，应用按钮会直接压在系统三键下面。
      win.on('windowTitleButtonRectChange', (rect: window.TitleButtonRect) => {
        this.applyTitleButtonRect(rect);
      });

      // 兜底重读一次：事件在部分窗口状态下不一定触发
      win.on('windowSizeChange', () => {
        this.syncTitleButton(win);
      });
      // 窗口状态（浮动 / 最大化 / 全屏…）决定标题栏拖动是否安全，见 startMoving
      this.readStatus(win);
      win.on('windowStatusChange', (status: window.WindowStatusType) => {
        this.status = status;
      });
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'attach failed: %{public}s', JSON.stringify(err));
    }
  }

  /**
   * 由应用提供的窗口拖动。
   *
   * 官方约束：`startMoving()` 只有在 `onTouch` 且 `event.type === TouchType.Down`
   * 的回调里调用，窗口才会跟随光标移动。隐藏系统标题栏之后这是用户移动窗口的**唯一**途径。
   */
  startMoving(): void {
    const win: window.Window | undefined = this.win;
    if (win === undefined || !this.env.decorHidden) {
      return;
    }
    // ⚠️ 只有已经是浮动小窗时才拖动。
    // 最大化 / 全屏状态下调 startMoving()，窗口管理器会"先还原成小窗再跟随光标"，
    // 于是**单击标题栏就把窗口还原了**（用户报的就是这个）。宁可最大化时不能拖，
    // 也不能让单击做出用户没要求的事。还原/最大化改由双击触发（见 toggleMaximizeRestore）。
    if (this.status !== window.WindowStatusType.FLOATING) {
      return;
    }
    win.startMoving().catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'startMoving failed: %{public}s', JSON.stringify(err));
    });
  }

  /**
   * 双击标题栏：在"最大化"与"还原"之间切换。
   *
   * 我们自己实现这一下，是因为拖动区不能再无脑调 `startMoving()`
   * （那会让单击也还原）；而系统的双击行为在隐藏装饰后并不会自动补上。
   */
  toggleMaximizeRestore(): void {
    const win: window.Window | undefined = this.win;
    if (win === undefined || !this.env.decorHidden) {
      return;
    }
    const maximized: boolean = this.status === window.WindowStatusType.MAXIMIZE
      || this.status === window.WindowStatusType.FULL_SCREEN;
    // 两个调用都可能**同步**抛（能力不支持 / 窗口状态异常），所以 try 和 catch 都要有
    try {
      const action: Promise<void> = maximized ? win.recover() : win.maximize();
      action.catch((err: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'toggle maximize failed: %{public}s', JSON.stringify(err));
      });
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'toggle maximize threw: %{public}s', JSON.stringify(err));
    }
  }

  private readStatus(win: window.Window): void {
    try {
      this.status = win.getWindowStatus();
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'getWindowStatus failed: %{public}s', JSON.stringify(err));
    }
  }

  /**
   * 选自由窗口路径还是非自由窗口路径。
   *
   * 用 `canIUse` 判 syscap 而不是 try/catch 猜错误码：设备能力差异应该在分支上体现，
   * 而不是靠异常兜底。
   */
  private setupDecor(win: window.Window): void {
    if (canIUse(SYSCAP_SESSION_MANAGER)) {
      try {
        win.setWindowDecorVisible(false); // 隐藏系统标题栏 → 进入沉浸式布局
        win.setWindowDecorHeight(this.decorHeight); // 三键区高度对齐应用顶栏，合法区间 [37,112]vp
        // 官方自由窗口标题栏沉浸流程里保留三键的默认样式：
        // buttonBackgroundSize 28vp / spacingBetweenButtons 12vp / closeButtonRightMargin 20vp
        // 已经能落在 56vp 顶栏里，所以不调 setDecorButtonStyle() 去改视觉。
        // 若将来要改，务必让备注宽度跟 getDecorButtonStyle() 联动，不要写死数字。
        this.env.decorHidden = true;
      } catch (err) {
        hilog.error(DOMAIN, TAG, 'setWindowDecor failed: %{public}s', JSON.stringify(err));
      }
    }
    if (!this.env.decorHidden) {
      win.setWindowLayoutFullScreen(true).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'setWindowLayoutFullScreen failed: %{public}s', JSON.stringify(err));
      });
    }
  }

  /**
   * 读取避让区域。
   *
   * 注意：`AvoidArea.visible` 官方明确说明"没有实际含义，请避免使用"，一律按 Rect 尺寸判断。
   * 避让区域为 0 是正常情况（无状态栏 / 无挖孔），UI 层必须能处理 0，不能因此贴边或裁剪。
   */
  private syncAvoidArea(win: window.Window): void {
    try {
      const system: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const navigation: window.AvoidArea =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const cutout: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);

      this.env.avoidTopPx = Math.max(system.topRect.height, cutout.topRect.height);
      this.env.avoidBottomPx = Math.max(navigation.bottomRect.height, cutout.bottomRect.height);
      this.env.avoidLeftPx = cutout.leftRect.width;
      this.env.avoidRightPx = cutout.rightRect.width;
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'syncAvoidArea failed: %{public}s', JSON.stringify(err));
    }
  }

  /**
   * 读取三键区宽度，用于顶栏右侧避让。
   *
   * 只有自由窗口才有三键；非自由窗口直接归零，UI 层也就不会预留多余空白。
   */
  private syncTitleButton(win: window.Window): void {
    if (!this.env.decorHidden) {
      this.env.titleButtonWidthVp = 0;
      return;
    }
    try {
      this.applyTitleButtonRect(win.getTitleButtonRect());
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'getTitleButtonRect failed: %{public}s', JSON.stringify(err));
    }
  }

  /**
   * 只取 `width`，不碰 `height` 也不碰 `right`。
   *
   * 应用只用它给顶栏右侧留避让宽度，所以只读这一个值；读进来却没有任何
   * 读取者的字段是负债，会让后续维护误以为某处正依赖它。
   *
   * `right` 官方定义是「矩形区域的右边界」，坐标相对窗口右上角，
   * 官方两处避让示例都只用 `width`；且 `right` 没有任何官方取值示例，
   * 拿它参与计算等于猜。
   *
   * 单位是 **vp**（官方明确 "in vp"），**不需要也不能再做 px2vp 换算**。
   * 官方示例 `px2vp(windowSize.width) - titleButtonRect.width` 里，
   * 前者要换算、后者直接减，正好反证了这一点。
   */
  private applyTitleButtonRect(rect: window.TitleButtonRect): void {
    this.env.titleButtonWidthVp = rect.width > 0 ? rect.width : 0;
  }
}

/** 主窗口 */
export const mainImmersive: WindowImmersive = new WindowImmersive(windowEnv, DECOR_HEIGHT_VP);
