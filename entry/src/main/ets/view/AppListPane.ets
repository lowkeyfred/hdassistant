import { AppColor, FontSize, IconSize, PaneWidth, Radius, Spacing } from '../common/DesignTokens';
import { AppInfo, SignType } from '../model/Models';
import { AppFilter, LoadState, ShellStore } from '../viewmodel/ShellStore';
import { AppGlyph, EmptyState, Tag } from './CommonWidgets';

interface FilterOption {
  filter: AppFilter;
  title: string;
}

const FILTERS: FilterOption[] = [
  { filter: AppFilter.USER, title: '用户应用' },
  { filter: AppFilter.DEBUG, title: '调试应用' },
  { filter: AppFilter.SYSTEM, title: '系统应用' },
  { filter: AppFilter.ALL, title: '全部' }
];

/** B 栏：已安装应用列表 */
@ComponentV2
export struct AppListPane {
  @Param @Require store: ShellStore;
  @Event onAppOpened: () => void = () => {};

  build() {
    Column() {
      Row({ space: Spacing.sm }) {
        Text(this.summary())
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
          .layoutWeight(1)
        Select(FILTERS.map((item: FilterOption) => ({ value: item.title } as SelectOption)))
          .selected(FILTERS.findIndex((item: FilterOption) => item.filter === this.store.appFilter))
          .value(FILTERS.find((item: FilterOption) => item.filter === this.store.appFilter)?.title ?? '')
          .font({ size: FontSize.body2 })
          .height(28)
          .accessibilityText('筛选应用')
          .onSelect((index: number) => {
            this.store.appFilter = FILTERS[index].filter;
          })
      }
      .width('100%')
      .height(PaneWidth.row)
      .padding({ left: Spacing.lg, right: Spacing.md })

      if (this.store.appsState === LoadState.ERROR) {
        Column({ space: Spacing.md }) {
          EmptyState({
            symbol: $r('sys.symbol.exclamationmark_triangle'),
            title: '无法读取应用列表',
            message: this.store.appsError
          })
            .height('auto')
          Button('重试', { type: ButtonType.Capsule })
            .fontSize(FontSize.body2)
            .onClick(() => {
              void this.store.refreshApps();
            })
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.store.apps.length === 0 && this.store.appsState !== LoadState.READY) {
        Column({ space: Spacing.md }) {
          LoadingProgress()
            .width(IconSize.lg)
            .height(IconSize.lg)
          Text('正在读取应用列表…')
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.store.visibleApps.length === 0) {
        EmptyState({
          symbol: $r('sys.symbol.magnifyingglass'),
          title: '没有匹配的应用',
          message: this.store.query.length > 0 ? `没有找到包含「${this.store.query}」的应用` : '该设备上还没有可显示的应用'
        })
          .layoutWeight(1)
      } else {
        List({ space: Spacing.xxs }) {
          ForEach(this.store.visibleApps, (app: AppInfo) => {
            ListItem() {
              this.appRow(app)
            }
          }, (app: AppInfo) => `${app.bundleName}|${app.label}|${app.versionName}|${app.iconUrl}|${app.developer}|` +
            `${app.storeVersion}|${app.signType}|${app.detailLoaded}`)
        }
        .layoutWeight(1)
        .padding({ left: Spacing.sm, right: Spacing.sm, bottom: Spacing.lg })
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.bgGrid)
  }

  @Builder
  appRow(app: AppInfo) {
    Row({ space: Spacing.md }) {
      AppGlyph({ label: app.label, glyphSize: IconSize.lg, iconUrl: app.iconUrl, bundleName: app.bundleName })
      Column({ space: Spacing.xxs }) {
        Text(app.label)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.subtitle(app))
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Row({ space: Spacing.xs }) {
        if (AppListPane.hasUpdate(app)) {
          Tag({ text: '可更新', accent: true })
        }
        if (app.signType === SignType.DEBUG) {
          Tag({ text: '调试', accent: true })
        }
      }
    }
    .width('100%')
    .height(PaneWidth.appRow)
    .padding({ left: Spacing.sm, right: Spacing.md })
    .borderRadius(Radius.sm)
    .backgroundColor(app.bundleName === this.store.currentBundle ? AppColor.accentSoft : Color.Transparent)
    .accessibilitySelected(app.bundleName === this.store.currentBundle)
    .onClick(() => {
      this.store.selectApp(app.bundleName);
      this.onAppOpened();
    })
  }

  private summary(): string {
    if (this.store.appsState === LoadState.LOADING && this.store.apps.length === 0) {
      return '读取中…';
    }
    const count: string = `${this.store.visibleApps.length} 个应用`;
    return this.store.appsSyncing.length > 0 ? `${count} · ${this.store.appsSyncing}…` : count;
  }

  /** 第二行：版本 · 开发者（没有就显示包名） */
  private subtitle(app: AppInfo): string {
    const parts: string[] = [];
    if (app.versionName.length > 0) {
      parts.push(app.versionName);
    }
    const developer: string = app.developer.length > 0 ? app.developer : app.vendor;
    parts.push(developer.length > 0 ? developer : app.bundleName);
    return parts.join(' · ');
  }

  /** 应用市场的版本比已安装的新 */
  static hasUpdate(app: AppInfo): boolean {
    if (app.storeVersion.length === 0 || app.versionName.length === 0) {
      return false;
    }
    const store: number[] = app.storeVersion.split('.').map((part: string) => Number(part) || 0);
    const local: number[] = app.versionName.split('.').map((part: string) => Number(part) || 0);
    for (let i = 0; i < Math.max(store.length, local.length); i++) {
      const diff: number = (store[i] ?? 0) - (local[i] ?? 0);
      if (diff !== 0) {
        return diff > 0;
      }
    }
    return false;
  }
}
