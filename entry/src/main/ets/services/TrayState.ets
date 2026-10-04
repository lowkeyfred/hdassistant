import { JsonFile } from '../common/JsonFile';

/** 托盘面板看到的一台设备 */
export interface TrayDevice {
  /** 设备 id（托盘里选的安装目标存这个） */
  id: string;
  /** 当前 hdc 连接目标（USB 优先） */
  target: string;
  name: string;
  /** DeviceKind 的值：pc / phone / tablet */
  kind: string;
  /** ConnState 的值 */
  state: string;
  udid: string;
  apiVersion: number;
}

export interface TrayStateFile {
  /** 主窗口最近一次写入的时间：超过 STALE_MS 视为主窗口未运行 */
  updatedAt: number;
  hdcReady: boolean;
  hdcPort: number;
  devices: TrayDevice[];
}

const FILE_NAME: string = 'tray-state.json';
/** 主窗口每 5 秒轮询一次；超过这个时间没更新就认为它没在运行 */
export const TRAY_STATE_STALE_MS: number = 15000;

/**
 * 主窗口与托盘面板（扩展进程，不共享内存）之间的状态文件：filesDir/tray-state.json。
 * 主窗口写，托盘与安装器读。
 */
export class TrayState {
  static write(filesDir: string, state: TrayStateFile): void {
    try {
      JsonFile.write(`${filesDir}/${FILE_NAME}`, state);
    } catch (_) {
      // 只影响托盘显示
    }
  }

  static read(filesDir: string): TrayStateFile | undefined {
    return JsonFile.read<TrayStateFile>(`${filesDir}/${FILE_NAME}`);
  }

  static isFresh(state: TrayStateFile | undefined): boolean {
    return state !== undefined && Date.now() - state.updatedAt < TRAY_STATE_STALE_MS;
  }
}
