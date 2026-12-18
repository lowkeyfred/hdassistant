import { fileIo as fs } from '@kit.CoreFileKit';
import { AppInfo, DeviceOverview } from '../model/Models';
import { JsonFile } from '../common/JsonFile';

interface AppsCacheFile {
  apps: AppInfo[];
  /** 上次全量同步摘要的时间 */
  fullSyncAt: number;
}

export interface CachedApps {
  apps: AppInfo[];
  fullSyncAt: number;
}

/**
 * 每台设备的数据缓存（filesDir/devices/<目标>/）：进入页面先显示缓存，再后台增量刷新。
 * 详情（权限等）不缓存，选中时现取。
 */
export class DeviceCache {
  private static root: string = '';

  static init(filesDir: string): void {
    DeviceCache.root = `${filesDir}/devices`;
  }

  static loadApps(target: string): CachedApps {
    const saved: AppsCacheFile | undefined = JsonFile.read<AppsCacheFile>(`${DeviceCache.dir(target)}/apps.json`);
    if (saved === undefined || !Array.isArray(saved.apps)) {
      return { apps: [], fullSyncAt: 0 };
    }
    saved.apps.forEach((app: AppInfo) => {
      app.detailLoaded = false;
      app.permissions = [];
    });
    return { apps: saved.apps, fullSyncAt: saved.fullSyncAt ?? 0 };
  }

  static saveApps(target: string, apps: AppInfo[], fullSyncAt: number): void {
    const data: AppsCacheFile = { apps: apps, fullSyncAt: fullSyncAt };
    DeviceCache.write(target, 'apps.json', data);
  }

  static loadOverview(target: string): DeviceOverview | undefined {
    const saved: DeviceOverview | undefined = JsonFile.read<DeviceOverview>(`${DeviceCache.dir(target)}/overview.json`);
    if (saved !== undefined) {
      // 旧缓存缺新字段：补默认值，界面不用处处判空
      saved.cpuCores = saved.cpuCores ?? 0;
      saved.manufacturer = saved.manufacturer ?? '';
      saved.securityPatch = saved.securityPatch ?? '';
      saved.kernel = saved.kernel ?? '';
      saved.hardwareVersion = saved.hardwareVersion ?? '';
    }
    return saved;
  }

  static saveOverview(target: string, overview: DeviceOverview): void {
    DeviceCache.write(target, 'overview.json', overview);
  }

  static remove(target: string): void {
    if (DeviceCache.root.length === 0 || target.length === 0) {
      return;
    }
    const dir: string = DeviceCache.dir(target);
    JsonFile.remove(`${dir}/apps.json`);
    JsonFile.remove(`${dir}/overview.json`);
    try {
      fs.rmdirSync(dir);
    } catch (_) {
      // 目录不存在或非空时忽略
    }
  }

  private static write(target: string, name: string, value: Object): void {
    if (DeviceCache.root.length === 0) {
      return;
    }
    try {
      const dir: string = DeviceCache.dir(target);
      JsonFile.ensureDir(dir);
      JsonFile.write(`${dir}/${name}`, value);
    } catch (_) {
      // 缓存写失败不影响功能
    }
  }

  private static dir(target: string): string {
    return `${DeviceCache.root}/${target.replace(/[^A-Za-z0-9._-]/g, '_')}`;
  }
}
