import { common, contextConstant, StartOptions, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { emitter } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { display } from '@kit.ArkUI';

const DOMAIN: number = 0x0000;
const TAG: string = 'TrayService';
const HOVER_TIPS: string = '鸿蒙调试助手';
const PANEL_ABILITY: string = 'TrayPanelAbility';
const PANEL_HEIGHT: number = 400;
/** SDK 建议的状态栏图标尺寸 */
const TRAY_ICON_VP: number = 24;
const MENU_OPEN: string = 'open_main';
const MENU_QUIT: string = 'quit';
/** 从托盘拉起主窗口时带上的标记，EntryAbility 据此不做「自启动隐藏」 */
export const WANT_FROM_TRAY: string = 'hda_from_tray';

/**
 * 状态栏（托盘）的单一入口：图标、右键菜单、左键快捷面板与点击事件只注册一份。
 */
export class TrayService {
  private static instance: TrayService | null = null;
  private context: common.UIAbilityContext | null = null;
  private registered: boolean = false;
  /** 用户从托盘菜单选择「退出」时调用，由 EntryAbility 提供真正的退出逻辑 */
  private quitHandler: (() => void) | null = null;

  private readonly iconClickCallback: (event: emitter.EventData) => void = (_event: emitter.EventData): void => {
    void this.openMainWindow();
  };

  private readonly menuClickCallback: (event: emitter.EventData) => void = (event: emitter.EventData): void => {
    this.handleMenuClick(event);
  };

  private constructor() {}

  static getInstance(): TrayService {
    if (TrayService.instance === null) {
      TrayService.instance = new TrayService();
    }
    return TrayService.instance;
  }

  init(context: common.UIAbilityContext, onQuit: () => void): void {
    this.context = context;
    this.quitHandler = onQuit;
  }

  isRegistered(): boolean {
    return this.registered;
  }

  async ensureRegistered(): Promise<void> {
    if (this.context === null || this.registered) {
      return;
    }
    const context: common.UIAbilityContext = this.context;
    try {
      // 清理同一应用上一次实例遗留的状态栏项
      try {
        statusBarManager.removeFromStatusBar(context);
      } catch (_) {
      }
      const item: statusBarManager.StatusBarItem = {
        icons: await this.loadIcons(context),
        quickOperation: {
          abilityName: PANEL_ABILITY,
          moduleName: 'entry',
          title: HOVER_TIPS,
          height: PANEL_HEIGHT
        },
        statusBarGroupMenu: this.buildMenus(),
        hoverTips: HOVER_TIPS
      };
      statusBarManager.addToStatusBar(context, item);
      statusBarManager.on('statusBarIconClick', this.iconClickCallback);
      statusBarManager.on('rightMenuClick', this.menuClickCallback);
      this.registered = true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, 'register failed. code=%{public}s message=%{public}s',
        String(err.code ?? ''), err.message ?? '');
    }
  }

  remove(): void {
    if (this.context === null || !this.registered) {
      return;
    }
    try {
      statusBarManager.off('statusBarIconClick', this.iconClickCallback);
      statusBarManager.off('rightMenuClick', this.menuClickCallback);
      statusBarManager.removeFromStatusBar(this.context);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(DOMAIN, TAG, 'remove failed. code=%{public}s message=%{public}s',
        String(err.code ?? ''), err.message ?? '');
    } finally {
      this.registered = false;
    }
  }

  /** 从托盘拉起主窗口；进程挂在状态栏项上，窗口关闭后进程仍保留 */
  async openMainWindow(): Promise<void> {
    if (this.context === null) {
      return;
    }
    const want: Want = {
      bundleName: this.context.abilityInfo.bundleName,
      moduleName: 'entry',
      abilityName: 'EntryAbility',
      // 键名与 WANT_FROM_TRAY 一致（ArkTS 不允许对象字面量用计算属性名）
      parameters: {
        'hda_from_tray': true
      }
    };
    const options: StartOptions = {
      processMode: contextConstant.ProcessMode.ATTACH_TO_STATUS_BAR_ITEM,
      startupVisibility: contextConstant.StartupVisibility.STARTUP_SHOW
    };
    try {
      await this.context.startAbility(want, options);
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, 'open main window failed. code=%{public}s message=%{public}s',
        String(err.code ?? ''), err.message ?? '');
    }
  }

  private buildMenus(): statusBarManager.StatusBarGroupMenu[] {
    const open: statusBarManager.StatusBarMenuItem = {
      title: '打开鸿蒙调试助手',
      menuAction: { abilityName: 'EntryAbility', notifyOnly: true, menuCode: MENU_OPEN }
    };
    const quit: statusBarManager.StatusBarMenuItem = {
      title: '退出',
      menuAction: { abilityName: 'EntryAbility', notifyOnly: true, menuCode: MENU_QUIT }
    };
    return [[open], [quit]];
  }

  private handleMenuClick(event: emitter.EventData): void {
    // 事件结构在不同版本里字段位置不同，按文本取 menuCode 最稳妥
    const match = /"menuCode"\s*:\s*"([^"]+)"/.exec(JSON.stringify(event));
    const menuCode: string = match !== null && match.length > 1 ? match[1] : '';
    if (menuCode === MENU_QUIT) {
      if (this.quitHandler !== null) {
        this.quitHandler();
      }
      return;
    }
    void this.openMainWindow();
  }

  private static densityPixels(): number {
    try {
      return display.getDefaultDisplaySync().densityPixels;
    } catch (_) {
      return 2;
    }
  }

  private async loadIcons(context: common.UIAbilityContext): Promise<statusBarManager.StatusBarIcon> {
    const black = context.resourceManager.getMediaContentSync($r('app.media.symbol_compact').id, 120);
    const white = context.resourceManager.getMediaContentSync($r('app.media.symbol_compact_white').id, 120);
    // 图标源是 1024×1024 的 SVG，原尺寸解码会超过状态栏的 PixelMap 上限；
    // SDK 建议 24vp × 24vp，按屏幕密度换算成像素后解码
    const side: number = Math.round(TRAY_ICON_VP * TrayService.densityPixels());
    const decode: image.DecodingOptions = { desiredSize: { width: side, height: side } };
    const blackMap: image.PixelMap =
      await image.createImageSource(black.buffer as ArrayBuffer).createPixelMap(decode);
    const whiteMap: image.PixelMap =
      await image.createImageSource(white.buffer as ArrayBuffer).createPixelMap(decode);
    return { white: whiteMap, black: blackMap };
  }
}
