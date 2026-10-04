/**
 * 全局设计 Token（沿用 Otter 的命名与取值体系）。
 *
 * 颜色统一走资源引用（`app.color.*`），由 base / dark 两套 color.json 提供。
 * 尺寸、字号、圆角、动效时长以数值 Token 表达，避免魔法数字散落在组件里。
 * 数值均为 House Style（项目自定），不是华为官方强制值；断点由系统 WidthBreakpoint 提供。
 */

/** 间距梯度，单位 vp */
export class Spacing {
  static readonly xxs: number = 2;
  static readonly xs: number = 4;
  static readonly sm: number = 8;
  static readonly md: number = 12;
  static readonly lg: number = 16;
  static readonly xl: number = 24;
  static readonly xxl: number = 32;
}

/** 圆角，单位 vp */
export class Radius {
  static readonly xs: number = 6;
  static readonly sm: number = 10;
  static readonly md: number = 14;
  static readonly lg: number = 20;
  static readonly full: number = 999;
}

/** 字号，单位 fp（跟随系统字体大小缩放） */
export class FontSize {
  static readonly caption: number = 11;
  static readonly body2: number = 12;
  static readonly body1: number = 14;
  static readonly subtitle: number = 16;
  static readonly title: number = 20;
  static readonly display: number = 24;
}

/**
 * 骨架尺寸。
 *
 * 侧边栏宽度按官方三分栏最佳实践取占比（lg 20% / md 50% / sm 80%），再由 min/max 收紧。
 */
export class PaneWidth {
  static readonly navRatio: string = '20%';
  static readonly navRatioMd: string = '50%';
  static readonly navRatioSm: string = '80%';
  /** 侧边栏最小宽度，取 HdsSideBar 官方默认值 */
  static readonly navMin: number = 200;
  /** Embed 上限：840vp 的 40%，保证「侧边栏 ≤ 40%、内容区 ≥ 60%」 */
  static readonly navMaxEmbed: number = 336;
  static readonly navMaxOverlay: number = 560;
  /** 列表栏（B 栏）最小宽度：一行能放下图标 + 两行文字 + 版本号 */
  static readonly listMin: number = 360;
  /** 列表栏拖拽调宽上限 */
  static readonly listMax: number = 720;
  /** 详情栏（C 栏）目标宽度与最小宽度 */
  static readonly inspector: number = 400;
  static readonly inspectorMin: number = 320;
  /** 顶栏高度，取官方 2in1 窗口标题栏 Default 档 56vp */
  static readonly bar: number = 56;
  /** 侧边栏与列表里的行高 */
  static readonly row: number = 40;
  /** 应用列表的行高（图标 + 两行文字） */
  static readonly appRow: number = 64;
}

/** 图标尺寸，单位 vp */
export class IconSize {
  static readonly sm: number = 16;
  static readonly md: number = 20;
  static readonly lg: number = 40;
  static readonly xl: number = 64;
}

/**
 * 动效时长，单位 ms。
 *
 * 侧栏展开收起、分栏推动、窄屏 push/pop 都是 HdsSideBar / Navigation 的系统动效，
 * 不在这里调参；凡是应用自己写 animation 的地方必须引用这里的值。
 */
export class Motion {
  /** 颜色、透明度等简单状态变化 */
  static readonly instant: number = 100;
  /** 局部元素的状态形变 */
  static readonly local: number = 200;
  /** 会引起同层其它元素位移的变化 */
  static readonly full: number = 300;
}

/**
 * 系统材质。
 *
 * 只给内容区标题条用（沉浸光感由 module.json5 应用级开启，覆盖系统组件）。
 * 侧栏标题区继承 HdsSideBar 的侧栏材质，不另铺，避免把侧栏横切成两段。
 */
export class Material {
  static readonly titleBar: BlurStyle = BlurStyle.COMPONENT_THICK;
}

/**
 * 系统材质通用配置：窗口失焦时不模糊；跟随系统深浅色；失焦回退底色。
 * 设了 inactiveColor 就不要再设 backgroundColor，否则会盖住材质。
 */
export const MATERIAL_OPTIONS: BackgroundBlurStyleOptions = {
  colorMode: ThemeColorMode.SYSTEM,
  policy: BlurStyleActivePolicy.FOLLOWS_WINDOW_ACTIVE_STATE,
  inactiveColor: $r('app.color.app_bg_surface')
};

/** 系统三键的官方默认样式；应用标题条按钮取同一组值，排在一条栏里才齐 */
export class DecorButton {
  static readonly backgroundSize: number = 28;
  static readonly iconSize: number = 20;
  static readonly backgroundRadius: number = 4;
  static readonly spacing: number = 12;
  static readonly rightMargin: number = 20;
  /** 没有三键（非自由窗口）时按触屏命中区下限 */
  static readonly touchSize: number = 40;
}

/** 语义化颜色 Token，全部指向 app.color.* 资源，自动适配深浅色 */
export class AppColor {
  static readonly bgBase: Resource = $r('app.color.app_bg_base');
  static readonly bgSurface: Resource = $r('app.color.app_bg_surface');
  static readonly bgGrid: Resource = $r('app.color.app_bg_grid');
  static readonly bgThumb: Resource = $r('app.color.app_bg_thumb');
  static readonly divider: Resource = $r('app.color.app_divider');
  static readonly textPrimary: Resource = $r('app.color.app_text_primary');
  static readonly textSecondary: Resource = $r('app.color.app_text_secondary');
  static readonly textTertiary: Resource = $r('app.color.app_text_tertiary');
  static readonly textOnAccent: Resource = $r('app.color.app_text_on_accent');
  static readonly accent: Resource = $r('app.color.app_accent');
  static readonly accentSoft: Resource = $r('app.color.app_accent_soft');
  static readonly hover: Resource = $r('app.color.app_hover');
  static readonly pressed: Resource = $r('app.color.app_pressed');
  /** 侧栏等列表的选中背景：中性灰，不用强调色 */
  static readonly selected: Resource = $r('app.color.app_selected');
  static readonly tagBg: Resource = $r('app.color.app_tag_bg');
  static readonly danger: Resource = $r('app.color.app_danger');
  static readonly success: Resource = $r('app.color.app_success');
  static readonly warning: Resource = $r('app.color.app_warning');
}
