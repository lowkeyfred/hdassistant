import { AppColor, FontSize, Radius, Spacing } from '../common/DesignTokens';
import { Screenshot } from '../services/DeviceControl';
import { exportToDownloads } from '../viewmodel/DeviceTools';
import { ShellStore } from '../viewmodel/ShellStore';
import { EmptyState } from './CommonWidgets';

/** 截图：大图预览 + 本次运行的截图记录；可保存到下载目录 */
@ComponentV2
export struct ScreenshotPane {
  @Param @Require store: ShellStore;
  @Local selectedPath: string = '';

  build() {
    Column({ space: Spacing.md }) {
      Row({ space: Spacing.sm }) {
        Button(this.store.shooting ? '截图中…' : '截图', { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(32)
          .enabled(!this.store.shooting)
          .onClick(async () => {
            const shot: Screenshot | undefined = await this.store.captureScreenshot();
            if (shot !== undefined) {
              this.selectedPath = shot.path;
            }
          })
        if (this.selected() !== undefined) {
          Button('保存到下载', { type: ButtonType.Capsule })
            .fontSize(FontSize.body2)
            .height(32)
            .backgroundColor(AppColor.tagBg)
            .fontColor(AppColor.textPrimary)
            .onClick(() => {
              this.save(this.selected() as Screenshot);
            })
          Button('删除', { type: ButtonType.Capsule })
            .fontSize(FontSize.body2)
            .height(32)
            .backgroundColor(AppColor.tagBg)
            .fontColor(AppColor.danger)
            .onClick(() => {
              this.store.removeScreenshot(this.selected() as Screenshot);
              this.selectedPath = '';
            })
        }
        Blank()
        if (this.selected() !== undefined) {
          Text(this.describe(this.selected() as Screenshot))
            .fontSize(FontSize.body2)
            .fontColor(AppColor.textSecondary)
        }
      }
      .width('100%')

      if (this.shots().length === 0) {
        EmptyState({
          symbol: $r('sys.symbol.camera'),
          title: this.store.shooting ? '正在截图…' :
            (this.store.screenUnavailable.has(this.store.currentDeviceId) ? '暂时无法获取屏幕' : '还没有截图'),
          message: this.store.screenUnavailable.get(this.store.currentDeviceId) ?? '点击「截图」获取设备当前屏幕'
        })
          .layoutWeight(1)
      } else {
        Image(`file://${(this.selected() ?? this.shots()[0]).path}`)
          .width('100%')
          .layoutWeight(1)
          .objectFit(ImageFit.Contain)
          .borderRadius(Radius.md)
          .backgroundColor(AppColor.bgSurface)
        Row({ space: Spacing.sm }) {
          ForEach(this.shots().slice(0, 8), (shot: Screenshot) => {
            Image(`file://${shot.path}`)
              .width(56)
              .height(80)
              .objectFit(ImageFit.Cover)
              .borderRadius(Radius.sm)
              .border({
                width: 2,
                color: shot.path === (this.selected() ?? this.shots()[0]).path ? AppColor.accent : Color.Transparent
              })
              .onClick(() => {
                this.selectedPath = shot.path;
              })
          }, (shot: Screenshot) => shot.path)
        }
        .width('100%')
        .height(84)
      }
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.xl)
    .backgroundColor(AppColor.bgGrid)
  }

  private shots(): Screenshot[] {
    if (this.store.screenUnavailable.has(this.store.currentDeviceId)) {
      return [];
    }
    return this.store.screenshots.filter((shot: Screenshot) => shot.target === this.store.currentDeviceId);
  }

  private selected(): Screenshot | undefined {
    const shots: Screenshot[] = this.shots();
    return shots.find((shot: Screenshot) => shot.path === this.selectedPath) ?? shots[0];
  }

  private describe(shot: Screenshot): string {
    const date: Date = new Date(shot.takenAt);
    const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    const size: string = shot.width > 0 ? `${shot.width} × ${shot.height} · ` : '';
    return `${size}${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
  }

  private save(shot: Screenshot): void {
    try {
      const date: Date = new Date(shot.takenAt);
      const name: string = `截图-${this.store.currentDevice?.name ?? '设备'}-${date.getFullYear()}${date.getMonth() + 1}` +
        `${date.getDate()}-${date.getHours()}${date.getMinutes()}${date.getSeconds()}.jpeg`;
      exportToDownloads(shot.path, name.replace(/[\\/:*?"<>|\s]/g, '_'));
      this.store.toast = '已保存到「下载/鸿蒙调试助手」';
    } catch (err) {
      this.store.toast = `保存失败：${(err as Error).message ?? String(err)}`;
    }
  }
}

