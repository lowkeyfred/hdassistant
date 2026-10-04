import { AppColor, DecorButton, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { IconCache, LocalIcon } from '../services/IconCache';

/**
 * 标题条 / 工具条上的图标按钮。
 *
 * 有系统三键时与三键同档（28vp 命中区、20vp 图标），没有三键时用触屏下限 40vp。
 * 悬停只换底色，不改尺寸，避免顶动同一行的其他控件。
 */
@ComponentV2
export struct IconButton {
  @Param symbol: Resource = $r('sys.symbol.more');
  /** 读屏文本，同时作为悬停提示 */
  @Param label: string = '';
  @Param compact: boolean = true;
  @Param active: boolean = false;
  @Param isEnabled: boolean = true;
  @Event onTap: () => void = () => {};
  @Local hovered: boolean = false;

  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      SymbolGlyph(this.symbol)
        .fontSize(DecorButton.iconSize)
        .fontColor([this.active ? AppColor.accent : AppColor.textPrimary])
    }
    .width(this.compact ? DecorButton.backgroundSize : DecorButton.touchSize)
    .height(this.compact ? DecorButton.backgroundSize : DecorButton.touchSize)
    .borderRadius(DecorButton.backgroundRadius)
    .backgroundColor(this.hovered && this.isEnabled ? AppColor.hover : Color.Transparent)
    .enabled(this.isEnabled)
    .opacity(this.isEnabled ? 1 : 0.4)
    .onHover((isHover: boolean) => {
      this.hovered = isHover;
    })
    .accessibilityText(this.label)
    .onClick(() => {
      this.onTap();
    })
  }
}

/** 应用图标占位：没有接入图标读取前，用名称首字的色块表示 */
@ComponentV2
export struct AppGlyph {
  @Param label: string = '';
  @Param glyphSize: number = IconSize.lg;
  /** 应用市场图标；为空或加载失败时显示默认应用图标 */
  @Param iconUrl: string = '';
  /** 有值时优先用经本应用安装时缓存的真实图标（IconCache） */
  @Param bundleName: string = '';
  @Local failed: boolean = false;

  @Monitor('iconUrl')
  onIconChange(): void {
    this.failed = false;
  }

  build() {
    if (this.local() !== undefined) {
      this.localIcon(this.local() as LocalIcon)
    } else if (this.iconUrl.length > 0 && !this.failed) {
      Image(this.iconUrl)
        .width(this.glyphSize)
        .height(this.glyphSize)
        .borderRadius(this.glyphSize * 0.24)
        .objectFit(ImageFit.Cover)
        .onError(() => {
          this.failed = true;
        })
        .accessibilityLevel('no')
    } else {
      // 拿不到图标（系统内置、调试应用等）：系统风格的默认应用图标，不用文字占位
      Image($r('sys.media.ohos_app_icon'))
        .width(this.glyphSize)
        .height(this.glyphSize)
        .borderRadius(this.glyphSize * 0.24)
        .objectFit(ImageFit.Cover)
        .accessibilityLevel('no')
    }
  }

  /** 单层图标直接显示；分层图标叠放背景与前景 */
  @Builder
  localIcon(icon: LocalIcon) {
    Stack() {
      if (icon.icon.length > 0) {
        Image(icon.icon)
          .width(this.glyphSize)
          .height(this.glyphSize)
          .objectFit(ImageFit.Cover)
      } else {
        if (icon.background.length > 0) {
          Image(icon.background)
            .width(this.glyphSize)
            .height(this.glyphSize)
            .objectFit(ImageFit.Cover)
        }
        Image(icon.foreground)
          .width(this.glyphSize)
          .height(this.glyphSize)
          .objectFit(ImageFit.Cover)
      }
    }
    .width(this.glyphSize)
    .height(this.glyphSize)
    .borderRadius(this.glyphSize * 0.24)
    .clip(true)
    .accessibilityLevel('no')
  }

  private local(): LocalIcon | undefined {
    return this.bundleName.length > 0 ? IconCache.get(this.bundleName) : undefined;
  }
}

/** 小标签（签名类型、系统应用等） */
@ComponentV2
export struct Tag {
  @Param text: string = '';
  @Param accent: boolean = false;

  build() {
    Text(this.text)
      .fontSize(FontSize.caption)
      .fontColor(this.accent ? AppColor.accent : AppColor.textSecondary)
      .padding({ left: Spacing.xs + Spacing.xxs, right: Spacing.xs + Spacing.xxs, top: Spacing.xxs, bottom: Spacing.xxs })
      .borderRadius(Radius.xs)
      .backgroundColor(this.accent ? AppColor.accentSoft : AppColor.tagBg)
  }
}

/** 空态 / 占位：图标 + 标题 + 说明 */
@ComponentV2
export struct EmptyState {
  @Param symbol: Resource = $r('sys.symbol.info_circle');
  @Param title: string = '';
  @Param message: string = '';

  build() {
    Column({ space: Spacing.sm }) {
      SymbolGlyph(this.symbol)
        .fontSize(IconSize.xl * 0.6)
        .fontColor([AppColor.textTertiary])
      Text(this.title)
        .fontSize(FontSize.subtitle)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppColor.textPrimary)
      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
          .textAlign(TextAlign.Center)
          .constraintSize({ maxWidth: 360 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .padding(Spacing.xl)
  }
}
