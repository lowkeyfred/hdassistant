import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DeviceKind, DeviceOverview } from '../model/Models';
import { HdcService } from './HdcService';

const DOMAIN: number = 0x0000;
const TAG: string = 'DeviceService';
const FILE_NAME: string = 'devices.json';

/** 记住的设备：下次启动自动重连 */
export interface SavedDevice {
  id: string;
  usb: string;
  wifi: string;
  name: string;
  kind: DeviceKind;
  udid?: string;
}

interface SavedFile {
  devices?: SavedDevice[];
}

const PARAM_KEYS: string[] = [
  'const.product.name', 'const.product.model', 'const.product.brand', 'const.product.devicetype',
  'const.product.software.version', 'const.ohos.fullname', 'const.ohos.apiversion', 'const.product.cpu.abilist',
  'const.product.manufacturer', 'const.ohos.version.security_patch', 'const.product.hardwareversion'
];

/**
 * 设备：记住的设备（filesDir/devices.json，永久保存）与概览数据（一次 hdc shell 取全）。
 */
export class DeviceService {
  static loadSaved(filesDir: string): SavedDevice[] {
    try {
      const path: string = `${filesDir}/${FILE_NAME}`;
      if (!fs.accessSync(path)) {
        return [];
      }
      const data = JSON.parse(fs.readTextSync(path)) as SavedFile;
      return (data.devices ?? []).filter((device: SavedDevice) => typeof device.id === 'string');
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'load devices failed: %{public}s', JSON.stringify(err));
      return [];
    }
  }

  static save(filesDir: string, devices: SavedDevice[]): void {
    const path: string = `${filesDir}/${FILE_NAME}`;
    const tmp: string = `${path}.tmp`;
    try {
      const file = fs.openSync(tmp, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      const data: SavedFile = { devices: devices };
      fs.writeSync(file.fd, JSON.stringify(data));
      fs.closeSync(file);
      fs.renameSync(tmp, path);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'save devices failed: %{public}s', JSON.stringify(err));
    }
  }

  static kindOf(deviceType: string): DeviceKind {
    const type: string = deviceType.toLowerCase();
    if (type === 'tablet') {
      return DeviceKind.TABLET;
    }
    if (type === 'phone' || type === 'default') {
      return DeviceKind.PHONE;
    }
    return DeviceKind.PC;
  }

  /** 设备 UDID（同一台设备 USB 与无线连接的对应依据）；取不到为空 */
  static async fetchUdid(target: string): Promise<string> {
    const output: string = await HdcService.getInstance().shell(target, 'bm get --udid');
    const match = /[0-9A-Fa-f]{64}/.exec(output);
    return match !== null ? match[0] : '';
  }

  /** 一次 shell 取全概览，避免多次往返 */
  static async fetchOverview(target: string): Promise<DeviceOverview> {
    const script: string = PARAM_KEYS.map((key: string) => `echo "${key}=$(param get ${key})"`).join('; ') +
      '; echo "udid=$(bm get --udid)"; grep -E "MemTotal|MemAvailable" /proc/meminfo; echo "df=$(df -h /data | tail -1)"' +
      '; echo "kernel=$(uname -r)"; echo "cores=$(nproc)"';
    const output: string = await HdcService.getInstance().shell(target, script);
    // hdc 自身的报错（会话未建立、设备断开等）不是概览：抛出，别把空数据缓存下来
    if (!output.includes('const.product.name=')) {
      throw new Error(output.length > 0 ? output.split('\n')[0] : '读取设备信息失败');
    }
    const values: Map<string, string> = new Map<string, string>();
    for (const line of output.split('\n')) {
      const index: number = line.indexOf('=');
      if (index > 0) {
        values.set(line.substring(0, index).trim(), line.substring(index + 1).trim());
      }
    }
    const param = (key: string): string => {
      const value: string = values.get(key) ?? '';
      // param get 失败时输出 "Get parameter ... fail!"
      return value.startsWith('Get parameter') ? '' : value;
    };
    const memKb = (name: string): number => {
      const match = new RegExp(`${name}:\\s+(\\d+)`).exec(output);
      return match !== null ? Number(match[1]) : 0;
    };
    const udidMatch = /[0-9A-Fa-f]{64}/.exec(output);
    // df -h 的一行：设备 总量 已用 可用 使用率 挂载点
    const df: string[] = (values.get('df') ?? '').split(/\s+/);
    return {
      productName: param('const.product.name'),
      model: param('const.product.model'),
      brand: param('const.product.brand'),
      deviceType: param('const.product.devicetype'),
      softwareVersion: param('const.product.software.version'),
      osFullName: param('const.ohos.fullname'),
      apiVersion: param('const.ohos.apiversion'),
      cpuAbi: param('const.product.cpu.abilist'),
      cpuCores: Number(values.get('cores') ?? '0') || 0,
      manufacturer: param('const.product.manufacturer'),
      securityPatch: param('const.ohos.version.security_patch'),
      kernel: values.get('kernel') ?? '',
      hardwareVersion: param('const.product.hardwareversion'),
      udid: udidMatch !== null ? udidMatch[0] : '',
      memTotalKb: memKb('MemTotal'),
      memAvailableKb: memKb('MemAvailable'),
      storageTotal: df.length >= 5 ? df[1] : '',
      storageUsed: df.length >= 5 ? df[2] : '',
      storagePercent: df.length >= 5 ? Number(df[4].replace('%', '')) || 0 : 0
    };
  }
}
