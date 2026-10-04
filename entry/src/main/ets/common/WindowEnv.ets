import { PaneWidth } from './DesignTokens';

/**
 * 一体化标题栏的高度。
 *
 * 同一个值有两个用途，必须一致：
 * 1. 传给 `setWindowDecorHeight()` 告诉系统三键区多高；
 * 2. 作为应用自己顶栏的高度。
 * 官方约束：该值单位 vp，合法区间 [37, 112]。
 */
export const DECOR_HEIGHT_VP: number = PaneWidth.bar;

/**
 * 窗口级环境状态：避让区域与窗口装饰信息。
 *
 * ⚠️ 单位在本文件里**不统一**，这是官方 API 的既定事实，不是笔误：
 * - `AvoidArea`（状态栏 / 导航条 / 挖孔）的矩形是 **px**；
 * - `TitleButtonRect`（窗口三键区）是 **vp**。
 * 官方避让示例即 `px2vp(windowSize.width) - titleButtonRect.width`：
 * 窗口宽度要换算，三键宽度直接减。把两者混为一谈会让预留宽度差一个屏幕密度。
 *
 * 命名上带明确后缀（`...Px` / `...Vp`），就是防止再犯这个错。
 *
 * 用 @ObservedV2 单例而不是 AppStorage：页面是 @ComponentV2，
 * V1 的 @StorageLink 不能出现在 V2 组件里（ArkUI 装饰器不能混用）。
 */
@ObservedV2
export class WindowEnv {
  /** 顶部避让高度（状态栏 / 挖孔），px */
  @Trace avoidTopPx: number = 0;
  /** 底部避让高度（导航条 / 挖孔），px */
  @Trace avoidBottomPx: number = 0;
  /** 左侧避让宽度（挖孔），px */
  @Trace avoidLeftPx: number = 0;
  /** 右侧避让宽度（挖孔），px */
  @Trace avoidRightPx: number = 0;
  /**
   * 自由窗口下系统三键区的宽度，**vp**。
   * 非自由窗口恒为 0——那种情况下三键不存在，不需要避让。
   */
  @Trace titleButtonWidthVp: number = 0;
  /** 是否处于自由窗口的一体化标题栏模式（系统标题栏已隐藏） */
  @Trace decorHidden: boolean = false;
}

/** 全局单例：UIAbility 写入，页面读取 */
export const windowEnv: WindowEnv = new WindowEnv();
