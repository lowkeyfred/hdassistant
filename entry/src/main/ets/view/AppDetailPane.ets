import { LengthMetrics } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { JsonFile } from '../common/JsonFile';
import { FilesPane } from './FilesPane';
import { PermissionRow } from './PermissionRow';
import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { AppInfo, SignType } from '../model/Models';
import { LoadState, ShellStore } from '../viewmodel/ShellStore';
import { AppGlyph, EmptyState, Tag } from './CommonWidgets';

/** C 栏：应用详情与操作 */
@ComponentV2
export struct AppDetailPane {
  @Param @Require store: ShellStore;

  build() {
    if (this.store.currentApp === undefined) {
      EmptyState({
        symbol: $r('sys.symbol.square_grid_2x2'),
        title: '选择一个应用',
        message: '在左侧列表中选择应用，查看签名、权限并执行启动、卸载等操作'
      })
    } else {
      // 子组件 + @Param：切换应用、详情加载完成时立即重绘（@Builder 按值传参不会刷新）
      AppDetailBody({ store: this.store, app: this.store.currentApp })
    }
  }
}

@ComponentV2
struct AppDetailBody {
  @Param @Require store: ShellStore;
  @Param @Require app: AppInfo;

  build() {
    this.detail()
  }

  @Builder
  detail() {
    Scroll() {
      Column({ space: Spacing.lg }) {
        Row({ space: Spacing.md }) {
          AppGlyph({ label: this.app.label, glyphSize: IconSize.xl, iconUrl: this.app.iconUrl, bundleName: this.app.bundleName })
          Column({ space: Spacing.xs }) {
            Text(this.app.label)
              .fontSize(FontSize.title)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppColor.textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.app.bundleName)
              .fontSize(FontSize.body2)
              .fontColor(AppColor.textSecondary)
              .copyOption(CopyOptions.LocalDevice)
            Row({ space: Spacing.xs }) {
              Tag({ text: this.app.signType === SignType.DEBUG ? '调试签名' : '正式签名', accent: this.app.signType === SignType.DEBUG })
              if (this.app.isSystem) {
                Tag({ text: '系统应用' })
              }
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')

        this.actions()

        if (this.store.detailState === LoadState.LOADING && !this.app.detailLoaded) {
          Row({ space: Spacing.sm }) {
            LoadingProgress()
              .width(IconSize.md)
              .height(IconSize.md)
            Text('正在读取应用详情…')
              .fontSize(FontSize.body2)
              .fontColor(AppColor.textSecondary)
          }
        } else if (this.store.detailState === LoadState.ERROR && !this.app.detailLoaded) {
          Text(`无法读取详情：${this.store.detailError}`)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.danger)
        } else if (this.app.detailLoaded) {
          this.sectionTitle('基本信息')
          Column() {
            this.infoRow('版本', `${this.app.versionName}（${this.app.versionCode}）`)
            if (this.app.storeVersion.length > 0) {
              this.infoRow('应用市场版本', this.app.storeVersion)
            }
            this.infoRow('开发者', this.app.developer.length > 0 ? this.app.developer : (this.app.vendor.length > 0 ? this.app.vendor : '—'))
            if (this.app.category.length > 0) {
              this.infoRow('分类', this.app.category)
            }
            this.infoRow('运行状态', this.app.pid > 0 ? `运行中（PID ${this.app.pid}）` : '未运行')
            this.infoRow('目标 API', this.formatApi(this.app.targetVersion))
            this.infoRow('最低 API', this.formatApi(this.app.minApiVersion))
            this.infoRow('编译 SDK', this.app.compileSdk.length > 0 ? this.app.compileSdk : '—')
            this.infoRow('CPU 架构', this.app.cpuAbi.length > 0 ? this.app.cpuAbi : '通用')
            this.infoRow('构建类型', this.app.debuggable ? 'Debug' : 'Release')
            this.infoRow('UID', this.app.uid > 0 ? `${this.app.uid}` : '—')
            this.infoRow('模块', this.app.modules.length > 0 ? this.app.modules.join('、') : '—')
            this.infoRow('组件', `${this.app.abilityCount} 个 Ability · ${this.app.extensionCount} 个扩展`)
            this.infoRow('appIdentifier', this.app.appIdentifier.length > 0 ? this.app.appIdentifier : '—')
            this.infoRow('入口', this.app.mainAbility.length > 0 ? `${this.app.mainModule}/${this.app.mainAbility}` : '—')
            this.infoRow('安装来源', this.app.installSource.length > 0 ? this.app.installSource : '—')
            this.infoRow('安装时间', this.formatTime(this.app.installTime))
            this.infoRow('更新时间', this.formatTime(this.app.updateTime))
          }
          .width('100%')
          .borderRadius(Radius.md)
          .backgroundColor(AppColor.bgSurface)

          this.sectionTitle('应用数据')
          this.dataCard()

          this.sectionTitle(`申请的权限（${this.app.permissions.length}）`)
          Column() {
            if (this.app.permissions.length === 0) {
              this.infoRow('无', '')
            } else {
              ForEach(this.app.permissions, (permission: string) => {
                PermissionRow({ name: permission })
                  .padding({ left: Spacing.md, right: Spacing.md })
              }, (permission: string) => permission)
            }
          }
          .width('100%')
          .borderRadius(Radius.md)
          .backgroundColor(AppColor.bgSurface)
        }
      }
      .padding(Spacing.xl)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Auto)
    .bindSheet(this.store.appFilesVisible, this.appFilesSheet(), {
      preferType: SheetType.CENTER,
      width: 760,
      height: 600,
      title: { title: `${this.app.label} 的文件` },
      onWillDismiss: () => {
        this.store.appFilesVisible = false;
      }
    })
  }

  @Builder
  actions() {
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(Spacing.sm), cross: LengthMetrics.vp(Spacing.sm) } }) {
      this.actionButton($r('sys.symbol.play_fill'), '启动', this.app.detailLoaded && this.app.mainAbility.length > 0, false,
        () => {
          void this.store.launch(this.app);
        })
      // 经 hdc shell 执行，shell 身份有 KILL_APP_PROCESSES（应用内直接调 aa 会被拒且静默）
      this.actionButton($r('sys.symbol.stop_circle'), this.store.busyAction === '强制停止' ? '停止中…' : '强制停止',
        this.app.detailLoaded && this.idle() && !this.isSelf(this.app), false, () => {
          void this.store.forceStop(this.app);
        })
      this.actionButton($r('sys.symbol.arrow_counterclockwise'),
        this.store.busyAction === '清除缓存' ? '清除中…' : '清除缓存', this.app.detailLoaded && this.idle(), false, () => {
          void this.store.cleanCache(this.app);
        })
      this.actionButton($r('sys.symbol.trash'), this.store.busyAction === '卸载' ? '卸载中…' : '卸载',
        this.app.detailLoaded && this.app.removable && !this.app.isSystem && this.idle() && !this.isSelf(this.app), true, () => {
          void this.confirmUninstall(this.app);
        })
    }
    .width('100%')
  }

  /** 调试应用：沙箱占用、浏览文件、整体导出 / 导入；正式签名应用只给说明 */
  @Builder
  dataCard() {
    Column({ space: Spacing.md }) {
      if (this.app.signType !== SignType.DEBUG) {
        Text('只有调试签名的应用可以访问数据：正式签名的应用沙箱对 hdc 不可见。')
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
      } else {
        Row() {
          Text('占用空间')
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
            .layoutWeight(1)
          Text(this.store.appDataSizes.get(this.app.bundleName) ?? '计算中…')
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textPrimary)
        }
        .width('100%')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(Spacing.sm), cross: LengthMetrics.vp(Spacing.sm) } }) {
          this.actionButton($r('sys.symbol.folder'), '浏览文件', this.idle(), false, () => {
            this.store.openAppFiles(this.app);
          })
          this.actionButton($r('sys.symbol.arrow_up_circle'),
            this.store.busyAction === '导出数据' ? '导出中…' : '导出数据', this.idle(), false, () => {
              void this.store.exportAppData(this.app);
            })
          this.actionButton($r('sys.symbol.square_and_arrow_down'),
            this.store.busyAction === '导入数据' ? '导入中…' : '导入数据', this.idle(), false, () => {
              void this.pickImport();
            })
        }
        Text('导出包含 files、preferences 与数据库（不含缓存），保存到「下载/鸿蒙调试助手」；导入会先停止应用并覆盖同名文件。')
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textTertiary)
      }
    }
    .width('100%')
    .padding(Spacing.md)
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
    .onAppear(() => {
      if (this.app.signType === SignType.DEBUG && !this.store.appDataSizes.has(this.app.bundleName)) {
        void this.store.loadAppDataSize(this.app.bundleName);
      }
    })
  }

  @Builder
  appFilesSheet() {
    FilesPane({ store: this.store, browserOverride: this.store.appFiles })
  }

  @Builder
  actionButton(symbol: Resource, title: string, enabled: boolean, danger: boolean, action: () => void) {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: Spacing.xs }) {
        SymbolGlyph(symbol)
          .fontSize(IconSize.sm)
          .fontColor([danger ? AppColor.danger : AppColor.textPrimary])
        Text(title)
          .fontSize(FontSize.body2)
          .fontColor(danger ? AppColor.danger : AppColor.textPrimary)
      }
    }
    .height(32)
    .padding({ left: Spacing.md, right: Spacing.md })
    .backgroundColor(AppColor.tagBg)
    .enabled(enabled)
    .opacity(enabled ? 1 : 0.4)
    .onClick(() => {
      action();
    })
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(FontSize.body2)
      .fontColor(AppColor.textSecondary)
      .width('100%')
  }

  @Builder
  infoRow(name: string, value: string) {
    Row({ space: Spacing.md }) {
      Text(name)
        .fontSize(FontSize.body2)
        .fontColor(value.length > 0 ? AppColor.textSecondary : AppColor.textPrimary)
        .layoutWeight(value.length > 0 ? 0 : 1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .copyOption(CopyOptions.LocalDevice)
      if (value.length > 0) {
        Text(value)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textPrimary)
          .textAlign(TextAlign.End)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
      }
    }
    .width('100%')
    .height(40)
    .padding({ left: Spacing.md, right: Spacing.md })
  }

  /** 选择 .tgz 数据包 → 复制进沙箱 → 导入 */
  private async pickImport(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let uris: string[] = [];
    try {
      uris = await new picker.DocumentViewPicker(context).select({
        maxSelectNumber: 1,
        fileSuffixFilters: ['数据包|.tgz']
      });
    } catch (_) {
      return;
    }
    if (uris.length === 0) {
      return;
    }
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: `导入数据到 ${this.app.label}？`,
        message: '会先停止应用，再用数据包覆盖同名文件。',
        buttons: [
          { text: '取消', color: AppColor.textSecondary },
          { text: '导入', color: AppColor.danger }
        ]
      });
      if (result.index !== 1) {
        return;
      }
    } catch (_) {
      return;
    }
    const temp: string = `${this.store.cachePath}/import-${Date.now()}.tgz`;
    try {
      const source = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
      try {
        fs.copyFileSync(source.fd, temp);
      } finally {
        fs.closeSync(source);
      }
      await this.store.importAppData(this.app, temp);
    } catch (err) {
      this.store.toast = `导入失败：${(err as Error).message ?? String(err)}`;
    } finally {
      JsonFile.remove(temp);
    }
  }

  /** 卸载前确认：可选择保留应用数据（bm uninstall -k） */
  private async confirmUninstall(app: AppInfo): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: `卸载 ${app.label}？`,
        message: `${app.bundleName}\n选择「保留数据卸载」时，重新安装后数据仍在。`,
        buttons: [
          { text: '取消', color: AppColor.textSecondary },
          { text: '保留数据卸载', color: AppColor.textPrimary },
          { text: '卸载', color: AppColor.danger }
        ]
      });
      if (result.index === 1) {
        await this.store.uninstall(app, true);
      } else if (result.index === 2) {
        await this.store.uninstall(app, false);
      }
    } catch (_) {
      // 对话框被关闭：视为取消
    }
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private idle(): boolean {
    return this.store.busyAction.length === 0;
  }

  /** 本机上的鸿蒙调试助手自己：不允许在应用里停止或卸载自己 */
  private isSelf(app: AppInfo): boolean {
    return this.store.currentDeviceId.startsWith('127.0.0.1:') &&
      app.bundleName === this.context().abilityInfo.bundleName;
  }

  /** targetVersion 新格式形如 260000026（API 26），旧格式直接是 API 号 */
  private formatApi(targetVersion: number): string {
    if (targetVersion <= 0) {
      return '—';
    }
    return targetVersion >= 1000000 ? `API ${Math.floor(targetVersion / 10000000)}` : `API ${targetVersion}`;
  }

  private formatTime(timestamp: number): string {
    if (timestamp <= 0) {
      return '—';
    }
    const date: Date = new Date(timestamp);
    const pad = (value: number): string => value < 10 ? `0${value}` : `${value}`;
    return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ` +
      `${pad(date.getHours())}:${pad(date.getMinutes())}`;
  }
}
