import { http } from '@kit.NetworkKit';
import { JsonFile } from '../common/JsonFile';

/** 华为应用市场网页版使用的应用信息接口：按包名返回名称、图标、开发者、分类、最新版本 */
const APP_INFO_URL: string = 'https://web-drcn.hispace.dbankcloud.com/edge/webedge/appinfo';
const FOUND_TTL_MS: number = 7 * 24 * 3600 * 1000;
/** 查不到的（系统内置、调试、未上架）隔几天再试 */
const MISSING_TTL_MS: number = 3 * 24 * 3600 * 1000;
const CONCURRENCY: number = 4;
const TIMEOUT_MS: number = 15000;

export interface StoreInfo {
  found: boolean;
  iconUrl: string;
  name: string;
  developer: string;
  category: string;
  version: string;
  checkedAt: number;
}

interface AppInfoResponse {
  pkgName?: string;
  name?: string;
  icon?: string;
  developerName?: string;
  tagName?: string;
  kindName?: string;
  version?: string;
}

interface AppInfoRequest {
  pkgName: string;
  locale: string;
}

interface StoreCacheFile {
  items: Record<string, StoreInfo>;
}

/**
 * 应用市场信息（图标等）。结果永久缓存在 filesDir/store-info.json，与设备无关（按包名）。
 */
export class StoreInfoService {
  private static instance: StoreInfoService | null = null;
  private path: string = '';
  private items: Map<string, StoreInfo> = new Map<string, StoreInfo>();
  private dirty: boolean = false;

  static getInstance(): StoreInfoService {
    if (StoreInfoService.instance === null) {
      StoreInfoService.instance = new StoreInfoService();
    }
    return StoreInfoService.instance;
  }

  init(filesDir: string): void {
    this.path = `${filesDir}/store-info.json`;
    const saved: StoreCacheFile | undefined = JsonFile.read<StoreCacheFile>(this.path);
    this.items = new Map<string, StoreInfo>();
    if (saved !== undefined && saved.items !== undefined) {
      Object.keys(saved.items).forEach((key: string) => {
        this.items.set(key, saved.items[key]);
      });
    }
  }

  get(bundleName: string): StoreInfo | undefined {
    return this.items.get(bundleName);
  }

  /** 查询缓存缺失或过期的包；每查完一个回调一次，便于界面逐个更新 */
  async refresh(bundles: string[], onInfo: (bundleName: string, info: StoreInfo) => void): Promise<void> {
    const now: number = Date.now();
    const queue: string[] = bundles.filter((name: string) => {
      const cached: StoreInfo | undefined = this.items.get(name);
      return cached === undefined || now - cached.checkedAt > (cached.found ? FOUND_TTL_MS : MISSING_TTL_MS);
    });
    const worker = async (): Promise<void> => {
      while (queue.length > 0) {
        const name: string = queue.shift() as string;
        const info: StoreInfo | undefined = await StoreInfoService.fetch(name);
        if (info === undefined) {
          continue;  // 网络错误：不缓存，下次再查
        }
        this.items.set(name, info);
        this.dirty = true;
        onInfo(name, info);
      }
    };
    const workers: Promise<void>[] = [];
    for (let i = 0; i < CONCURRENCY; i++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    this.save();
  }

  private save(): void {
    if (!this.dirty || this.path.length === 0) {
      return;
    }
    const items: Record<string, StoreInfo> = {};
    this.items.forEach((info: StoreInfo, key: string) => {
      items[key] = info;
    });
    const file: StoreCacheFile = { items: items };
    try {
      JsonFile.write(this.path, file);
      this.dirty = false;
    } catch (_) {
      // 下次再写
    }
  }

  private static async fetch(bundleName: string): Promise<StoreInfo | undefined> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const body: AppInfoRequest = { pkgName: bundleName, locale: 'zh_CN' };
      const response: http.HttpResponse = await request.request(APP_INFO_URL, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' },
        extraData: JSON.stringify(body),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: TIMEOUT_MS,
        readTimeout: TIMEOUT_MS
      });
      if (response.responseCode !== 200) {
        return undefined;
      }
      const text: string = (response.result as string ?? '').trim();
      // 查不到时返回空内容
      const data: AppInfoResponse = text.length > 0 ? JSON.parse(text) as AppInfoResponse : {};
      const found: boolean = data.pkgName === bundleName && (data.icon ?? '').length > 0;
      return {
        found: found,
        iconUrl: found ? (data.icon ?? '') : '',
        name: found ? (data.name ?? '') : '',
        developer: found ? (data.developerName ?? '') : '',
        category: found ? (data.tagName ?? data.kindName ?? '') : '',
        version: found ? (data.version ?? '') : '',
        checkedAt: Date.now()
      };
    } catch (_) {
      return undefined;
    } finally {
      request.destroy();
    }
  }
}
