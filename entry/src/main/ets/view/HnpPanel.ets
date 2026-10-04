import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { HnpFileInfo, HnpPackageInfo } from '../services/InstallService';

/**
 * 安装器里的 Native 软件包（hnp）：默认折叠成一行摘要；展开后每个包一行，再展开看文件与注册的命令。
 * 安装器页面不滚动，展开内容限高、内部滚动。
 */
@ComponentV2
export struct HnpPanel {
  @Param @Require packages: HnpPackageInfo[];
  @Local expanded: boolean = false;
  /** 展开了文件列表的包 */
  @Local openPackages: string[] = [];

  build() {
    Column() {
      Row({ space: Spacing.sm }) {
        SymbolGlyph($r('sys.symbol.doc_text'))
          .fontSize(IconSize.sm)
          .fontColor([AppColor.textSecondary])
        Text(this.summary())
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
          .fontSize(IconSize.sm)
          .fontColor([AppColor.textSecondary])
      }
      .width('100%')
      .height(40)
      .padding({ left: Spacing.md, right: Spacing.md })
      .onClick(() => {
        this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
          this.expanded = !this.expanded;
        });
      })
      .accessibilityText(this.expanded ? '收起命令行工具' : '展开命令行工具')

      if (this.expanded) {
        List() {
          ForEach(this.packages, (pkg: HnpPackageInfo) => {
            ListItem() {
              this.packageView(pkg)
            }
          }, (pkg: HnpPackageInfo) => `${pkg.package}|${this.openPackages.includes(pkg.package)}`)
        }
        .width('100%')
        .constraintSize({ maxHeight: 220 })
        .scrollBar(BarState.Auto)
        .padding({ left: Spacing.md, right: Spacing.md, bottom: Spacing.sm })
        .transition(TransitionEffect.OPACITY)
      }
    }
    .width('100%')
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
    .clip(true)
  }

  @Builder
  packageView(pkg: HnpPackageInfo) {
    Column({ space: Spacing.xs }) {
      Row({ space: Spacing.sm }) {
        SymbolGlyph(this.openPackages.includes(pkg.package) ? $r('sys.symbol.chevron_down') :
          $r('sys.symbol.chevron_right'))
          .fontSize(IconSize.sm)
          .fontColor([AppColor.textTertiary])
        Text(pkg.name.length > 0 ? pkg.name : pkg.package)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textPrimary)
        Text(pkg.type === 'public' ? '公共' : '私有')
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .borderRadius(Radius.sm)
          .backgroundColor(AppColor.tagBg)
        Text(this.packageDetail(pkg))
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .height(32)
      .onClick(() => {
        this.toggle(pkg.package);
      })

      if (this.openPackages.includes(pkg.package)) {
        Column({ space: 2 }) {
          if (pkg.links.length > 0) {
            Text(`终端命令：${pkg.links.map((link: string) => link.split(' -> ')[0]).join('、')}`)
              .fontSize(FontSize.caption)
              .fontColor(AppColor.textSecondary)
              .width('100%')
              .padding({ bottom: 2 })
          }
          if (pkg.size === 0) {
            Text('安装包里缺少这个文件')
              .fontSize(FontSize.caption)
              .fontColor(AppColor.danger)
          }
          ForEach(pkg.files, (file: HnpFileInfo) => {
            Row({ space: Spacing.sm }) {
              Text(file.path)
                .fontSize(FontSize.caption)
                .fontColor(AppColor.textPrimary)
                .fontFamily('monospace')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(file.mode > 0 ? (file.mode & 0o777).toString(8) : '')
                .fontSize(FontSize.caption)
                .fontColor(AppColor.textTertiary)
                .fontFamily('monospace')
              Text(HnpPanel.formatSize(file.size))
                .fontSize(FontSize.caption)
                .fontColor(AppColor.textTertiary)
                .width(64)
                .textAlign(TextAlign.End)
            }
            .width('100%')
          }, (file: HnpFileInfo) => file.path)
        }
        .width('100%')
        .padding({ left: IconSize.sm + Spacing.sm, bottom: Spacing.sm })
      }
    }
    .width('100%')
  }

  private toggle(name: string): void {
    this.openPackages = this.openPackages.includes(name) ?
      this.openPackages.filter((item: string) => item !== name) : this.openPackages.concat([name]);
  }

  private summary(): string {
    const commands: string[] = [];
    this.packages.forEach((pkg: HnpPackageInfo) => {
      if (pkg.type === 'public') {
        pkg.links.forEach((link: string) => commands.push(link.split(' -> ')[0]));
      }
    });
    const head: string = `命令行工具（hnp）· ${this.packages.length} 个包`;
    return commands.length > 0 ? `${head} · 终端命令 ${commands.join('、')}` : head;
  }

  private packageDetail(pkg: HnpPackageInfo): string {
    const parts: string[] = [];
    if (pkg.version.length > 0) {
      parts.push(`v${pkg.version}`);
    }
    parts.push(`${pkg.files.length} 个文件`);
    if (pkg.size > 0) {
      parts.push(HnpPanel.formatSize(pkg.size));
    }
    return parts.join(' · ');
  }

  private static formatSize(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
    }
    if (bytes >= 1024) {
      return `${Math.round(bytes / 1024)} KB`;
    }
    return `${bytes} B`;
  }
}
