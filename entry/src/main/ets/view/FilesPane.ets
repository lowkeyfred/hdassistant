import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { AppColor, FontSize, IconSize, PaneWidth, Radius, Spacing } from '../common/DesignTokens';
import { JsonFile } from '../common/JsonFile';
import { FILE_ROOTS, FileBrowser, RemoteFile } from '../viewmodel/DeviceTools';
import { ShellStore } from '../viewmodel/ShellStore';
import { EmptyState } from './CommonWidgets';

/** 设备文件：浏览（shell 身份可访问的目录）、上传、下载到本机「下载/鸿蒙调试助手」、删除 */
@ComponentV2
export struct FilesPane {
  @Param @Require store: ShellStore;
  /** 传入时浏览它（例如调试应用的沙箱），否则浏览设备文件 */
  @Param browserOverride: FileBrowser | undefined = undefined;

  aboutToAppear(): void {
    if (this.browserOverride === undefined) {
      this.browser().attach(this.store.currentTarget);
    }
  }

  /** 切换设备，或同一设备在 USB / 无线之间切换连接 */
  @Monitor('store.devices', 'store.currentDeviceId')
  onTargetChanged(): void {
    if (this.browserOverride === undefined && this.store.currentTarget.length > 0) {
      this.browser().attach(this.store.currentTarget);
    }
  }

  build() {
    Column({ space: Spacing.sm }) {
      Row({ space: Spacing.sm }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(IconSize.sm)
            .fontColor([AppColor.textPrimary])
        }
        .width(32)
        .height(32)
        .backgroundColor(AppColor.tagBg)
        .enabled(this.browser().path !== this.browser().root)
        .accessibilityText('上一级')
        .onClick(() => {
          void this.browser().up();
        })
        TextInput({ text: this.browser().path })
          .height(32)
          .layoutWeight(1)
          .fontSize(FontSize.body2)
          .enterKeyType(EnterKeyType.Go)
          .onSubmit((_key: EnterKeyType, event: SubmitEvent) => {
            void this.browser().open(event.text);
          })
        if (this.browser().bundle.length === 0) {
          Select(FILE_ROOTS.map((root: string) => ({ value: this.rootTitle(root) } as SelectOption)))
            .value('常用位置')
            .font({ size: FontSize.body2 })
            .height(32)
            .onSelect((index: number) => {
              void this.browser().open(FILE_ROOTS[index]);
            })
        }
        Button('上传', { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(32)
          .enabled(this.browser().busy.length === 0)
          .onClick(() => {
            void this.upload();
          })
      }
      .width('100%')

      if (this.browser().busy.length > 0) {
        Row({ space: Spacing.sm }) {
          LoadingProgress()
            .width(IconSize.sm)
            .height(IconSize.sm)
          Text(this.browser().busy)
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
        }
        .width('100%')
      }

      if (this.browser().error.length > 0) {
        EmptyState({ symbol: $r('sys.symbol.exclamationmark_triangle'), title: '无法打开', message: this.browser().error })
          .layoutWeight(1)
      } else if (this.browser().entries.length === 0) {
        EmptyState({
          symbol: $r('sys.symbol.folder'),
          title: this.browser().loading ? '正在读取…' : '空文件夹',
          message: ''
        })
          .layoutWeight(1)
      } else {
        List() {
          ForEach(this.browser().entries, (file: RemoteFile) => {
            ListItem() {
              this.row(file)
            }
          }, (file: RemoteFile) => `${this.browser().path}|${file.name}|${file.size}|${file.modified}`)
        }
        .layoutWeight(1)
        .width('100%')
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.xl)
    .backgroundColor(AppColor.bgGrid)
  }

  @Builder
  row(file: RemoteFile) {
    Row({ space: Spacing.md }) {
      SymbolGlyph(file.isDir ? $r('sys.symbol.folder_fill') : $r('sys.symbol.doc_plaintext'))
        .fontSize(IconSize.md)
        .fontColor([file.isDir ? AppColor.accent : AppColor.textSecondary])
      Text(file.name)
        .fontSize(FontSize.body1)
        .fontColor(AppColor.textPrimary)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(file.isDir ? '' : this.formatSize(file.size))
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textSecondary)
        .width(80)
        .textAlign(TextAlign.End)
      Text(file.modified)
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textTertiary)
        .width(120)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .height(PaneWidth.row)
    .padding({ left: Spacing.md, right: Spacing.md })
    .onClick(() => {
      if (file.isDir) {
        void this.browser().open(this.browser().child(file.name));
      }
    })
    .bindContextMenu(() => {
      this.menu(file)
    }, ResponseType.RightClick)
  }

  @Builder
  menu(file: RemoteFile) {
    Menu() {
      if (file.isDir) {
        MenuItem({ content: '打开' })
          .onClick(() => {
            void this.browser().open(this.browser().child(file.name));
          })
      } else {
        MenuItem({ content: '下载到本机' })
          .onClick(() => {
            void this.download(file);
          })
      }
      MenuItem({ content: '删除' })
        .onClick(() => {
          void this.confirmRemove(file);
        })
    }
  }

  private browser(): FileBrowser {
    return this.browserOverride ?? this.store.files;
  }

  private rootTitle(root: string): string {
    return root === FILE_ROOTS[0] ? '用户文件' : '临时目录 /data/local/tmp';
  }

  private async download(file: RemoteFile): Promise<void> {
    try {
      await this.browser().download(file, this.store.cachePath);
      this.store.toast = `已下载到「下载/鸿蒙调试助手/${file.name}」`;
    } catch (err) {
      this.store.toast = `下载失败：${(err as Error).message ?? String(err)}`;
    }
  }

  /** 选本机文件 → 复制进沙箱（hdc 客户端从沙箱读）→ 发送到当前目录 */
  private async upload(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let uris: string[] = [];
    try {
      uris = await new picker.DocumentViewPicker(context).select({ maxSelectNumber: 1 });
    } catch (_) {
      return;
    }
    if (uris.length === 0) {
      return;
    }
    const path: string = new fileUri.FileUri(uris[0]).path;
    const name: string = path.substring(path.lastIndexOf('/') + 1);
    const temp: string = `${this.store.cachePath}/upload-${Date.now()}-${name}`;
    try {
      const source = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
      try {
        fs.copyFileSync(source.fd, temp);
      } finally {
        fs.closeSync(source);
      }
      await this.browser().upload(temp, name);
      this.store.toast = `已上传 ${name}`;
    } catch (err) {
      this.store.toast = `上传失败：${(err as Error).message ?? String(err)}`;
    } finally {
      JsonFile.remove(temp);
    }
  }

  private async confirmRemove(file: RemoteFile): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: `删除「${file.name}」？`,
        message: file.isDir ? '文件夹及其中的全部内容都会被删除，无法恢复。' : '删除后无法恢复。',
        buttons: [
          { text: '取消', color: AppColor.textSecondary },
          { text: '删除', color: AppColor.danger }
        ]
      });
      if (result.index === 1) {
        await this.browser().remove(file);
      }
    } catch (err) {
      if (err instanceof Error && err.message.length > 0) {
        this.store.toast = `删除失败：${err.message}`;
      }
    }
  }

  private formatSize(bytes: number): string {
    if (bytes >= 1024 * 1024 * 1024) {
      return `${(bytes / 1024 / 1024 / 1024).toFixed(1)} GB`;
    }
    if (bytes >= 1024 * 1024) {
      return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
    }
    return bytes >= 1024 ? `${Math.round(bytes / 1024)} KB` : `${bytes} B`;
  }
}
