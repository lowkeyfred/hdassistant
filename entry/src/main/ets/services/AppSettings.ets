import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'AppSettings';
const FILE_NAME: string = 'settings.json';

interface SettingsFile {
  closeToTray?: boolean;
  startMinimizedToTray?: boolean;
  onboarded?: boolean;
  installTarget?: string;
}

/**
 * 应用设置。
 *
 * 按 Ground Rules 存在沙箱文件（filesDir/settings.json）：覆盖安装保留，卸载才清除；
 * 不用 Asset / Preferences 以外的身份绑定存储。UIAbility、托盘面板等多个进程 / 实例都读这一份文件。
 */
@ObservedV2
export class AppSettings {
  /** 点击窗口关闭按钮时隐藏到托盘，而不是退出 */
  @Trace closeToTray: boolean = true;
  /** 开机自启动时直接隐藏到托盘（自启动本身需在系统设置中开启） */
  @Trace startMinimizedToTray: boolean = false;
  /** 已走完（或跳过）首次使用引导 */
  @Trace onboarded: boolean = false;
  /** 双击 .hap 时安装到哪台设备：hdc 连接地址，空 = 本机（托盘面板里选择） */
  @Trace installTarget: string = '';

  private path: string = '';

  load(filesDir: string): void {
    this.path = `${filesDir}/${FILE_NAME}`;
    try {
      if (!fs.accessSync(this.path)) {
        return;
      }
      const data = JSON.parse(fs.readTextSync(this.path)) as SettingsFile;
      if (typeof data.closeToTray === 'boolean') {
        this.closeToTray = data.closeToTray;
      }
      if (typeof data.startMinimizedToTray === 'boolean') {
        this.startMinimizedToTray = data.startMinimizedToTray;
      }
      if (typeof data.onboarded === 'boolean') {
        this.onboarded = data.onboarded;
      }
      this.installTarget = typeof data.installTarget === 'string' ? data.installTarget : '';
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'load failed: %{public}s', JSON.stringify(err));
    }
  }

  setCloseToTray(value: boolean): void {
    this.closeToTray = value;
    this.save();
  }

  setStartMinimizedToTray(value: boolean): void {
    this.startMinimizedToTray = value;
    this.save();
  }

  /** 托盘面板（另一个进程）可能改过文件：读之前重新加载 */
  reload(): void {
    if (this.path.length > 0) {
      this.load(this.path.substring(0, this.path.lastIndexOf('/')));
    }
  }

  setInstallTarget(target: string): void {
    this.reload();
    this.installTarget = target;
    this.save();
  }

  setOnboarded(value: boolean): void {
    this.onboarded = value;
    this.save();
  }

  private save(): void {
    if (this.path.length === 0) {
      return;
    }
    const data: SettingsFile = {
      closeToTray: this.closeToTray,
      startMinimizedToTray: this.startMinimizedToTray,
      onboarded: this.onboarded,
      installTarget: this.installTarget
    };
    const tmp: string = `${this.path}.tmp`;
    try {
      const file = fs.openSync(tmp, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(data));
      fs.closeSync(file);
      fs.renameSync(tmp, this.path);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'save failed: %{public}s', JSON.stringify(err));
    }
  }
}

/** 进程内单例：EntryAbility 在 onCreate 时 load，界面直接观察 */
export const appSettings: AppSettings = new AppSettings();
