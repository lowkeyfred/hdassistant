import { AppColor, FontSize, Radius, Spacing } from '../common/DesignTokens';
import { LogLevel, LogSession } from '../viewmodel/DeviceTools';
import { ShellStore } from '../viewmodel/ShellStore';
import { EmptyState } from './CommonWidgets';

interface LevelOption {
  level: LogLevel;
  title: string;
}

const LEVELS: LevelOption[] = [
  { level: LogLevel.ALL, title: '全部' },
  { level: LogLevel.DEBUG, title: 'Debug' },
  { level: LogLevel.INFO, title: 'Info' },
  { level: LogLevel.WARN, title: 'Warn' },
  { level: LogLevel.ERROR, title: 'Error' },
  { level: LogLevel.FATAL, title: 'Fatal' }
];

/** 设备日志（hilog）：开始 / 暂停、级别、关键字过滤、清空、导出；新内容自动滚到底 */
@ComponentV2
export struct LogsPane {
  @Param @Require store: ShellStore;
  @Local follow: boolean = true;
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.session().attach(this.store.currentTarget);
    this.session().start();
  }

  /** 切换设备，或同一设备在 USB / 无线之间切换连接：换到新连接继续拉取 */
  @Monitor('store.devices', 'store.currentDeviceId')
  onTargetChanged(): void {
    const target: string = this.store.currentTarget;
    if (target.length > 0 && target !== this.session().attachedTarget) {
      const resume: boolean = this.session().running;
      this.session().attach(target);
      if (resume) {
        this.session().start();
      }
    }
  }

  aboutToDisappear(): void {
    // 离开页面就停止拉取，避免后台持续占用 hdc 通道
    this.session().stop();
  }

  @Monitor('store.logs.lines')
  onLines(): void {
    if (this.follow && this.session().visibleLines.length > 0) {
      this.scroller.scrollEdge(Edge.Bottom);
    }
  }

  build() {
    Column({ space: Spacing.sm }) {
      Row({ space: Spacing.sm }) {
        Button(this.session().running ? '暂停' : '开始', { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(32)
          .onClick(() => {
            if (this.session().running) {
              this.session().stop();
            } else {
              this.session().start();
            }
          })
        Select(LEVELS.map((option: LevelOption) => ({ value: option.title } as SelectOption)))
          .selected(LEVELS.findIndex((option: LevelOption) => option.level === this.session().level))
          .value(LEVELS.find((option: LevelOption) => option.level === this.session().level)?.title ?? '全部')
          .font({ size: FontSize.body2 })
          .height(32)
          .onSelect((index: number) => {
            this.session().setLevel(LEVELS[index].level);
          })
        TextInput({ text: this.session().keyword, placeholder: '过滤关键字' })
          .height(32)
          .layoutWeight(1)
          .fontSize(FontSize.body2)
          .onChange((value: string) => {
            this.session().keyword = value;
          })
        Button('清空', { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(32)
          .backgroundColor(AppColor.tagBg)
          .fontColor(AppColor.textPrimary)
          .onClick(async () => {
            try {
              await this.session().clearDevice();
            } catch (err) {
              this.store.toast = `清空失败：${(err as Error).message ?? String(err)}`;
            }
          })
        Button('导出', { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(32)
          .backgroundColor(AppColor.tagBg)
          .fontColor(AppColor.textPrimary)
          .onClick(() => {
            try {
              this.session().export(this.store.cachePath);
              this.store.toast = '已导出到「下载/鸿蒙调试助手」';
            } catch (err) {
              this.store.toast = `导出失败：${(err as Error).message ?? String(err)}`;
            }
          })
      }
      .width('100%')

      if (this.session().error.length > 0) {
        Text(this.session().error)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.danger)
          .width('100%')
      }

      if (this.session().visibleLines.length === 0) {
        EmptyState({
          symbol: $r('sys.symbol.doc_text'),
          title: this.session().running ? '正在读取日志…' : '日志已暂停',
          message: this.session().keyword.length > 0 ? '没有匹配关键字的日志' : ''
        })
          .layoutWeight(1)
      } else {
        List({ scroller: this.scroller }) {
          ForEach(this.session().visibleLines, (line: string, index: number) => {
            ListItem() {
              Text(line)
                .fontSize(FontSize.caption)
                .fontFamily('monospace')
                .fontColor(this.lineColor(line))
                .maxLines(3)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .copyOption(CopyOptions.LocalDevice)
                .width('100%')
            }
          }, (line: string, index: number) => `${index}|${line}`)
        }
        .layoutWeight(1)
        .width('100%')
        .padding(Spacing.sm)
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)
        .scrollBar(BarState.Auto)
        .onReachEnd(() => {
          this.follow = true;
        })
        .onScrollFrameBegin((offset: number) => {
          // 用户往上翻：暂停自动滚到底
          if (offset < 0) {
            this.follow = false;
          }
          return { offsetRemain: offset };
        })
      }
      Text(`${this.session().visibleLines.length} 行${this.follow ? '' : ' · 已停止自动滚动'}`)
        .fontSize(FontSize.caption)
        .fontColor(AppColor.textTertiary)
        .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.xl)
    .backgroundColor(AppColor.bgGrid)
  }

  private session(): LogSession {
    return this.store.logs;
  }

  /** hilog 行格式：MM-DD HH:MM:SS.mmm PID TID L tag: msg */
  private lineColor(line: string): ResourceColor {
    const match: RegExpExecArray | null = /^\S+\s+\S+\s+\d+\s+\d+\s+([DIWEF])\s/.exec(line);
    const level: string = match !== null ? match[1] : '';
    if (level === 'E' || level === 'F') {
      return AppColor.danger;
    }
    if (level === 'W') {
      return AppColor.warning;
    }
    if (level === 'D') {
      return AppColor.textTertiary;
    }
    return AppColor.textPrimary;
  }
}
