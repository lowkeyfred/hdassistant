import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { CheckAction, CheckItem, CheckState } from '../services/PreflightService';
import { InstallerStore, InstallTask, TaskState } from '../viewmodel/InstallerStore';
import { LoginSheet, loginSheetOptions } from '../view/LoginSheet';
import { AppModuleInfo } from '../services/InstallService';
import { HnpPanel } from '../view/HnpPanel';
import { PermissionRow } from '../view/PermissionRow';
import { WindowEnv } from '../common/WindowEnv';
import { INSTALLER_BAR_VP, installerEnv, installerImmersive } from '../installer/InstallerWindow';

const ICON_SIZE: number = 72;
const QUEUE_VISIBLE: number = 4;

/**
 * 安装器页面：一个安装包一屏（多个文件时顶部切换）。
 * 自上而下：安装包信息 → 安装前检查（每项可直接修复）→ 安装进度 / 结果 → 底部操作。
 */
@Entry
@ComponentV2
struct Installer {
  @Local store: InstallerStore = InstallerStore.shared;
  @Local message: string = '';
  @Local env: WindowEnv = installerEnv;
  @Local showPermissions: boolean = false;

  build() {
    Column() {
      this.titleBar()
      if (this.store.tasks.length > 1) {
        this.queue()
      }
      if (this.store.selected !== undefined) {
        this.taskView(this.store.selected)
      } else {
        Column({ space: Spacing.md }) {
          SymbolGlyph($r('sys.symbol.doc_plaintext'))
            .fontSize(48)
            .fontColor([AppColor.textTertiary])
          Text('在文件管理器中双击 .hap 或 .app 文件即可安装到本机')
            .fontSize(FontSize.body1)
            .fontColor(AppColor.textSecondary)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.bgBase)
    .bindSheet(this.store.login.active, this.loginSheet(), loginSheetOptions(this.store.login))
  }

  @Builder
  loginSheet() {
    LoginSheet({ login: this.store.login })
  }

  // ---- 标题栏（沉浸式：系统三键在右侧，留出它的宽度）----

  @Builder
  titleBar() {
    Row({ space: Spacing.sm }) {
      Image($r('app.media.foreground'))
        .width(IconSize.md)
        .height(IconSize.md)
        .borderRadius(Radius.xs)
      Text('安装 HAP')
        .fontSize(FontSize.body1)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppColor.textPrimary)
      // 拖动区：按下拖动窗口，双击最大化 / 还原
      Blank()
        .layoutWeight(1)
        .height('100%')
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            installerImmersive.startMoving();
          }
        })
        .gesture(TapGesture({ count: 2 }).onAction(() => {
          installerImmersive.toggleMaximizeRestore();
        }))
    }
    .width('100%')
    .height(INSTALLER_BAR_VP)
    .padding({ left: Spacing.lg, right: Spacing.md + this.env.titleButtonWidthVp })
  }

  // ---- 多文件队列（最多显示 4 个，其余折叠成 +N，不滚动）----

  @Builder
  queue() {
    Row({ space: Spacing.sm }) {
      ForEach(this.visibleQueue(), (task: InstallTask) => {
        Row({ space: Spacing.xs }) {
          Circle()
            .width(8)
            .height(8)
            .fill(this.stateColor(task.state))
          Text(task.title)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 104 })
        }
        .height(28)
        .padding({ left: Spacing.sm, right: Spacing.sm })
        .borderRadius(Radius.full)
        .backgroundColor(task.id === this.store.selected?.id ? AppColor.accentSoft : AppColor.tagBg)
        .onClick(() => {
          this.store.select(task);
        })
      }, (task: InstallTask) => `${task.id}|${task.state}|${task.title}`)
      if (this.store.tasks.length > QUEUE_VISIBLE) {
        Text(`+${this.store.tasks.length - QUEUE_VISIBLE}`)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
      }
    }
    .width('100%')
    .height(40)
    .padding({ left: Spacing.lg, right: Spacing.lg })
  }

  // ---- 单个安装包 ----

  @Builder
  taskView(task: InstallTask) {
    Column() {
      Column({ space: Spacing.lg }) {
          this.header(task)
          if (task.hap !== undefined && task.hap.isApp) {
            Row({ space: Spacing.sm }) {
              SymbolGlyph($r('sys.symbol.square_grid_2x2'))
                .fontSize(IconSize.sm)
                .fontColor([AppColor.textSecondary])
              Text(this.moduleSummary(task))
                .fontSize(FontSize.body2)
                .fontColor(AppColor.textSecondary)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .width('100%')
            .padding({ left: Spacing.md, right: Spacing.md, top: Spacing.sm, bottom: Spacing.sm })
            .borderRadius(Radius.md)
            .backgroundColor(AppColor.bgSurface)
          }
          if (task.state === TaskState.PREPARING) {
            Row({ space: Spacing.sm }) {
              LoadingProgress()
                .width(IconSize.md)
                .height(IconSize.md)
              Text('正在读取安装包…')
                .fontSize(FontSize.body2)
                .fontColor(AppColor.textSecondary)
            }
          }
          if (task.hap !== undefined && task.steps.length === 0) {
            this.checks(task)
          }
          if (task.steps.length > 0) {
            this.progress(task)
          }
          if (task.error.length > 0) {
            Text(task.error)
              .fontSize(FontSize.body2)
              .fontColor(AppColor.danger)
              .maxLines(4)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .copyOption(CopyOptions.LocalDevice)
              .width('100%')
              .padding(Spacing.md)
              .borderRadius(Radius.md)
              .backgroundColor(AppColor.bgSurface)
          }
          if (task.hap !== undefined && task.hap.meta.permissions.length > 0) {
            this.permissions(task)
          }
          if (task.hap !== undefined && task.hap.meta.hnp.length > 0) {
            HnpPanel({ packages: task.hap.meta.hnp })
          }
      }
      .layoutWeight(1)
      .padding({ left: Spacing.xl, right: Spacing.xl, top: Spacing.sm })

      this.footer(task)
    }
    .layoutWeight(1)
  }

  @Builder
  header(task: InstallTask) {
    Row({ space: Spacing.lg }) {
      this.icon(task)
      Column({ space: Spacing.xs }) {
        Text(task.title)
          .fontSize(FontSize.display)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (task.hap !== undefined) {
          Text(task.hap.meta.bundleName)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
            .copyOption(CopyOptions.LocalDevice)
          Text(`版本 ${task.hap.meta.versionName} · ${this.formatSize(task.hap.size)} · 安装到${task.target.name}`)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textTertiary)
        } else {
          Text(task.fileName)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
  }

  /** 单层图标直接显示；分层图标叠放背景与前景 */
  @Builder
  icon(task: InstallTask) {
    Stack() {
      if (task.hap !== undefined && task.hap.meta.icon.length > 0) {
        Image(`file://${task.hap.meta.icon}`)
          .width(ICON_SIZE)
          .height(ICON_SIZE)
          .objectFit(ImageFit.Cover)
      } else if (task.hap !== undefined && task.hap.meta.foreground.length > 0) {
        if (task.hap.meta.background.length > 0) {
          Image(`file://${task.hap.meta.background}`)
            .width(ICON_SIZE)
            .height(ICON_SIZE)
            .objectFit(ImageFit.Cover)
        }
        Image(`file://${task.hap.meta.foreground}`)
          .width(ICON_SIZE)
          .height(ICON_SIZE)
          .objectFit(ImageFit.Cover)
      } else {
        SymbolGlyph($r('sys.symbol.square_grid_2x2'))
          .fontSize(36)
          .fontColor([AppColor.accent])
      }
    }
    .width(ICON_SIZE)
    .height(ICON_SIZE)
    .borderRadius(ICON_SIZE * 0.24)
    .clip(true)
    .backgroundColor(AppColor.accentSoft)
  }

  @Builder
  checks(task: InstallTask) {
    Column() {
      Row() {
        Text('安装前检查')
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
          .layoutWeight(1)
        if (!task.checking && task.state !== TaskState.INSTALLING) {
          Text('重新检查')
            .fontSize(FontSize.body2)
            .fontColor(AppColor.accent)
            .onClick(() => {
              void this.store.recheck(task);
            })
        }
      }
      .width('100%')
      .padding({ bottom: Spacing.sm })
      Column() {
        ForEach(task.checks, (item: CheckItem) => {
          this.checkRow(task, item)
        }, (item: CheckItem) => `${item.id}|${item.state}|${item.detail}`)
      }
      .width('100%')
      .borderRadius(Radius.md)
      .backgroundColor(AppColor.bgSurface)
    }
    .width('100%')
  }

  @Builder
  checkRow(task: InstallTask, item: CheckItem) {
    Row({ space: Spacing.md }) {
      if (item.state === CheckState.RUNNING) {
        LoadingProgress()
          .width(IconSize.md)
          .height(IconSize.md)
      } else {
        SymbolGlyph(this.checkSymbol(item.state))
          .fontSize(IconSize.md)
          .fontColor([this.checkColor(item.state)])
      }
      Column({ space: Spacing.xxs }) {
        Text(item.title)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
        Text(item.detail)
          .fontSize(FontSize.body2)
          .fontColor(item.state === CheckState.FAIL ? AppColor.danger : AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (item.action !== CheckAction.NONE && item.state !== CheckState.RUNNING) {
        Button(this.actionLabel(item.action), { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(28)
          .backgroundColor(AppColor.tagBg)
          .fontColor(AppColor.textPrimary)
          .enabled(!this.store.installing)
          .onClick(() => {
            void this.runAction(task, item.action);
          })
      }
    }
    .width('100%')
    .height(48)
    .padding({ left: Spacing.md, right: Spacing.md })
  }

  @Builder
  progress(task: InstallTask) {
    Column({ space: Spacing.sm }) {
      ForEach(task.steps, (line: string, index: number) => {
        Row({ space: Spacing.sm }) {
          if (task.state === TaskState.INSTALLING && index === task.steps.length - 1) {
            LoadingProgress()
              .width(IconSize.sm)
              .height(IconSize.sm)
          } else if (task.state === TaskState.FAILED && index === task.steps.length - 1) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(IconSize.sm)
              .fontColor([AppColor.danger])
          } else {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(IconSize.sm)
              .fontColor([AppColor.success])
          }
          Text(line)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textPrimary)
            .layoutWeight(1)
        }
        .width('100%')
      }, (line: string, index: number) => `${index}|${line}|${task.state}`)
      if (task.state === TaskState.DONE) {
        Row({ space: Spacing.sm }) {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize(IconSize.md)
            .fontColor([AppColor.success])
          Text('安装完成')
            .fontSize(FontSize.body1)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppColor.success)
        }
        .margin({ top: Spacing.xs })
      }
    }
    .width('100%')
    .padding(Spacing.md)
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
  }

  /** 一行摘要，点「查看」在弹层里列出全部权限（页面本身不滚动） */
  @Builder
  permissions(task: InstallTask) {
    Row({ space: Spacing.sm }) {
      SymbolGlyph($r('sys.symbol.lock'))
        .fontSize(IconSize.sm)
        .fontColor([AppColor.textSecondary])
      Text(this.permissionSummary(task))
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textSecondary)
        .layoutWeight(1)
      Text('查看')
        .fontSize(FontSize.body2)
        .fontColor(AppColor.accent)
        .onClick(() => {
          this.showPermissions = !this.showPermissions;
        })
        .bindPopup(this.showPermissions, {
          builder: (): void => {
            this.permissionList(task)
          },
          placement: Placement.Top,
          onStateChange: (event) => {
            if (!event.isVisible) {
              this.showPermissions = false;
            }
          }
        })
    }
    .width('100%')
    .height(40)
    .padding({ left: Spacing.md, right: Spacing.md })
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  permissionList(task: InstallTask) {
    List() {
      ForEach(task.hap?.meta.permissions ?? [], (perm: string) => {
        ListItem() {
          PermissionRow({ name: perm, restricted: task.hap?.meta.acl.includes(perm) ?? false })
        }
      }, (perm: string) => perm)
    }
    .width(360)
    .constraintSize({ maxHeight: 400 })
    .padding({ left: Spacing.md, right: Spacing.md, top: Spacing.sm, bottom: Spacing.sm })
  }

  @Builder
  footer(task: InstallTask) {
    Row({ space: Spacing.sm }) {
      Text(this.message)
        .fontSize(FontSize.body2)
        .fontColor(AppColor.danger)
        .layoutWeight(1)
        .maxLines(2)
      Button(task.state === TaskState.DONE ? '完成' : '关闭', { type: ButtonType.Capsule })
        .fontSize(FontSize.body1)
        .height(36)
        .backgroundColor(AppColor.tagBg)
        .fontColor(AppColor.textPrimary)
        .enabled(task.state !== TaskState.INSTALLING && !this.store.closing)
        .onClick(() => {
          void this.close(task);
        })
      if (task.state === TaskState.DONE) {
        Button('打开', { type: ButtonType.Capsule })
          .fontSize(FontSize.body1)
          .height(36)
          .enabled(task.hap !== undefined && task.hap.meta.mainElement.length > 0)
          .onClick(async () => {
            this.message = await this.store.launch(task);
          })
      } else if (task.state !== TaskState.PREPARING) {
        if (task.hap?.hasSignature && task.state !== TaskState.INSTALLING) {
          Button(task.resign ? '改为直接安装' : '改为重新签名', { type: ButtonType.Capsule })
            .fontSize(FontSize.body2)
            .height(36)
            .enabled(!task.checking && !this.store.closing)
            .onClick(() => {
              task.resign = !task.resign;
              void this.store.recheck(task);
            })
        }
        Button(this.primaryLabel(task), { type: ButtonType.Capsule })
          .fontSize(FontSize.body1)
          .height(36)
          .enabled(task.canInstall && !this.store.installing)
          .onClick(() => {
            this.message = '';
            void this.store.install(task);
          })
      }
    }
    .width('100%')
    .padding({ left: Spacing.xl, right: Spacing.xl, top: Spacing.md, bottom: Spacing.lg })
  }

  // ---- 行为 ----

  private async runAction(task: InstallTask, action: CheckAction): Promise<void> {
    if (action === CheckAction.LOGIN) {
      await this.store.loginNow(task);
    } else if (action === CheckAction.OPEN_SETTINGS) {
      await this.store.openSettings();
    } else {
      await this.store.recheck(task);
    }
  }

  /** 关掉当前安装包；队列空了就关闭窗口 */
  private async close(task: InstallTask): Promise<void> {
    this.message = await this.store.closeTask(task);
  }

  private visibleQueue(): InstallTask[] {
    return this.store.tasks.slice(0, QUEUE_VISIBLE);
  }

  private permissionSummary(task: InstallTask): string {
    const meta = task.hap?.meta;
    if (meta === undefined) {
      return '';
    }
    return meta.acl.length > 0 ? `申请 ${meta.permissions.length} 项权限 · ${meta.acl.length} 项受限（自动写入签名配置）` :
      `申请 ${meta.permissions.length} 项权限`;
  }

  private primaryLabel(task: InstallTask): string {
    if (task.state === TaskState.INSTALLING) {
      return '安装中…';
    }
    if (task.checking) {
      return '检查中…';
    }
    if (task.hap?.hasSignature) {
      return task.resign ? '重新签名安装' : '直接安装';
    }
    return task.state === TaskState.FAILED ? '重试' : '签名安装';
  }

  private actionLabel(action: CheckAction): string {
    if (action === CheckAction.LOGIN) {
      return '登录';
    }
    if (action === CheckAction.OPEN_SETTINGS) {
      return '去授权';
    }
    return '重试';
  }

  private checkSymbol(state: CheckState): Resource {
    if (state === CheckState.OK) {
      return $r('sys.symbol.checkmark_circle_fill');
    }
    if (state === CheckState.FAIL) {
      return $r('sys.symbol.xmark_circle_fill');
    }
    return $r('sys.symbol.info_circle_fill');
  }

  private checkColor(state: CheckState): ResourceColor {
    if (state === CheckState.OK) {
      return AppColor.success;
    }
    if (state === CheckState.FAIL) {
      return AppColor.danger;
    }
    return AppColor.warning;
  }

  private stateColor(state: TaskState): ResourceColor {
    if (state === TaskState.DONE) {
      return AppColor.success;
    }
    if (state === TaskState.FAILED) {
      return AppColor.danger;
    }
    if (state === TaskState.INSTALLING) {
      return AppColor.accent;
    }
    return AppColor.textTertiary;
  }

  /** .app：列出模块，标出共享库与不适用于目标设备、不会安装的模块 */
  private moduleSummary(task: InstallTask): string {
    const modules: AppModuleInfo[] = task.hap?.modules ?? [];
    const type: string = task.target.deviceType;
    const names: string[] = modules.map((module: AppModuleInfo) => {
      const name: string = module.name.replace(/-default$/, '');
      const kind: string = module.moduleType === 'shared' ? '共享库' : module.moduleType;
      const skipped: boolean = type.length > 0 && module.deviceTypes.length > 0 && !module.deviceTypes.includes(type);
      return `${name}（${kind}${skipped ? '，不适用于此设备' : ''}）`;
    });
    return `.app 安装包，${modules.length} 个模块：${names.join('、')}`;
  }

  private formatSize(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
    }
    return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  }
}
