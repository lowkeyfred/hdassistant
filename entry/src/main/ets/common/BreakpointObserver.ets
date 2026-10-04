import { common } from '@kit.AbilityKit';
import { UIContext, window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'BreakpointObserver';

/**
 * 应用自己的布局档位，由系统窗口宽度断点翻译而来。
 *
 * 刻意分成应用语义（COMPACT / MEDIUM / EXPANDED）而不是直接使用系统的
 * WIDTH_XS..WIDTH_XL：系统断点回答的是"窗口有多宽"，应用档位回答的是
 * "内容怎么摆"，两者之间隔一层策略，后续调整摆放方式不会影响断点监听。
 */
export enum LayoutSize {
  /** xs / sm：单栏。侧边栏退化为浮层，列表与详情一次只显示一个 */
  COMPACT = 'compact',
  /** md：侧边栏浮层、内容区单栏 */
  MEDIUM = 'medium',
  /** lg / xl：侧边栏嵌入常驻，内容区分栏 */
  EXPANDED = 'expanded'
}

/**
 * 窗口断点观察者。
 *
 * 取值用系统的 `getWindowWidthBreakpoint()`，触发用官方最佳实践主线的
 * `window.on('windowSizeChange')`。刻意不自己把 px 换算成 vp 再划阈值：
 * 官方文档注明断点阈值"个别设备可通过产品化配置调整"，应用复刻一份阈值表
 * 迟早会和系统不一致。
 */
export class BreakpointObserver {
  private win: window.Window | undefined = undefined;
  private listener: ((size: window.Size) => void) | undefined = undefined;
  private size: LayoutSize = LayoutSize.COMPACT;

  /** 当前档位；未 attach 时返回 COMPACT */
  get current(): LayoutSize {
    return this.size;
  }

  /**
   * 读取初始档位并开始跟随窗口变化。
   * 返回值是首帧就应使用的档位，避免先按 COMPACT 画一帧再跳变。
   *
   * 窗口句柄是异步取的，所以这里同步返回断点、异步挂监听：
   * 挂上之前的窗口变化会在下一次事件时自然纠正，不需要阻塞首帧。
   */
  attach(uiContext: UIContext, onChange: (size: LayoutSize) => void): LayoutSize {
    this.size = BreakpointObserver.toLayoutSize(uiContext.getWindowWidthBreakpoint());
    this.followWindow(uiContext, onChange);
    return this.size;
  }

  /** 页面销毁时必须解注册，否则监听器会跟着窗口对象泄漏 */
  detach(): void {
    if (this.win !== undefined && this.listener !== undefined) {
      this.win.off('windowSizeChange', this.listener);
    }
    this.win = undefined;
    this.listener = undefined;
  }

  private followWindow(uiContext: UIContext, onChange: (size: LayoutSize) => void): void {
    const context: common.Context | undefined = uiContext.getHostContext();
    if (context === undefined) {
      hilog.warn(DOMAIN, TAG, 'host context unavailable, breakpoint changes will not be observed');
      return;
    }
    window.getLastWindow(context).then((win: window.Window) => {
      this.win = win;
      this.listener = () => {
        const next: LayoutSize = BreakpointObserver.toLayoutSize(uiContext.getWindowWidthBreakpoint());
        if (next === this.size) {
          return;
        }
        this.size = next;
        onChange(next);
      };
      win.on('windowSizeChange', this.listener);
    }).catch((err: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'getLastWindow failed: %{public}s', JSON.stringify(err));
    });
  }

  private static toLayoutSize(width: WidthBreakpoint): LayoutSize {
    if (width <= WidthBreakpoint.WIDTH_SM) {
      return LayoutSize.COMPACT;
    }
    if (width === WidthBreakpoint.WIDTH_MD) {
      return LayoutSize.MEDIUM;
    }
    return LayoutSize.EXPANDED;
  }
}
