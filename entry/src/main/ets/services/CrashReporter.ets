import { hiAppEvent, hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'CrashReporter';

/**
 * 订阅本应用的崩溃 / 卡死事件（系统在下次启动时投递），写到 cacheDir/crash/：
 * 事件参数 + 系统生成的故障日志（external_log）一并拷过来，便于用 hdc shell -b 直接查看。
 */
export class CrashReporter {
  private static started: boolean = false;

  /** 同一进程只订阅一次（主窗口和安装器都会调用） */
  static start(cacheDir: string): void {
    if (CrashReporter.started) {
      return;
    }
    CrashReporter.started = true;
    const dir: string = `${cacheDir}/crash`;
    try {
      hiAppEvent.addWatcher({
        name: 'hda_crash',
        appEventFilters: [{
          domain: hiAppEvent.domain.OS,
          names: [hiAppEvent.event.APP_CRASH, hiAppEvent.event.APP_FREEZE]
        }],
        onReceive: (_domain: string, groups: hiAppEvent.AppEventGroup[]) => {
          for (const group of groups) {
            for (const info of group.appEventInfos) {
              CrashReporter.save(dir, info);
            }
          }
        }
      });
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'addWatcher failed: %{public}s', JSON.stringify(err));
    }
  }

  private static save(dir: string, info: hiAppEvent.AppEventInfo): void {
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const stamp: number = Date.now();
      const file = fs.openSync(`${dir}/${info.name}-${stamp}.json`,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(info.params));
      fs.closeSync(file);
      const logs: string[] = (info.params['external_log'] as string[] | undefined) ?? [];
      logs.forEach((path: string, index: number) => {
        try {
          fs.copyFileSync(path, `${dir}/${info.name}-${stamp}-${index}.log`);
        } catch (_) {
          // 日志已被系统清理
        }
      });
      hilog.error(DOMAIN, TAG, 'saved %{public}s report to %{public}s', info.name, dir);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'save crash report failed: %{public}s', JSON.stringify(err));
    }
  }
}
