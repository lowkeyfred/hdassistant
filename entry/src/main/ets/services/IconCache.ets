import { fileIo as fs } from '@kit.CoreFileKit';
import { JsonFile } from '../common/JsonFile';

/** 一个应用的本地图标（file:// 路径；单层用 icon，分层用 foreground + background） */
export interface LocalIcon {
  icon: string;
  foreground: string;
  background: string;
}

interface IconRecord {
  icon: string;
  foreground: string;
  background: string;
  versionCode: number;
}

interface IconIndex {
  items: Record<string, IconRecord>;
}

/**
 * 从安装包解出的真实图标，按包名永久缓存在 filesDir/icons/。
 *
 * 设备上已安装应用的 HAP 读不到（调试应用沙箱里的 entry.hap 只能列出、不能读；系统应用目录也被拒），
 * 所以只有经本应用安装的应用才有：安装器解析 HAP 时顺手保存。其余应用用应用市场图标或首字母。
 */
export class IconCache {
  private static dir: string = '';
  private static items: Map<string, IconRecord> = new Map<string, IconRecord>();

  static init(filesDir: string): void {
    IconCache.dir = `${filesDir}/icons`;
    IconCache.items = new Map<string, IconRecord>();
    const saved: IconIndex | undefined = JsonFile.read<IconIndex>(`${IconCache.dir}/index.json`);
    if (saved !== undefined && saved.items !== undefined) {
      Object.keys(saved.items).forEach((key: string) => {
        IconCache.items.set(key, saved.items[key]);
      });
    }
  }

  static get(bundleName: string): LocalIcon | undefined {
    const record: IconRecord | undefined = IconCache.items.get(bundleName);
    if (record === undefined) {
      return undefined;
    }
    const uri = (path: string): string => path.length > 0 ? `file://${path}` : '';
    return { icon: uri(record.icon), foreground: uri(record.foreground), background: uri(record.background) };
  }

  /** 安装成功后调用：把工作目录里解出的图标复制过来（工作目录随后会被删除） */
  static save(bundleName: string, versionCode: number, icon: string, foreground: string, background: string): void {
    if (IconCache.dir.length === 0 || (icon.length === 0 && foreground.length === 0)) {
      return;
    }
    try {
      const target: string = `${IconCache.dir}/${bundleName}`;
      JsonFile.ensureDir(target);
      const copy = (path: string, name: string): string => {
        if (path.length === 0) {
          return '';
        }
        const dest: string = `${target}/${name}${path.substring(path.lastIndexOf('.'))}`;
        fs.copyFileSync(path, dest);
        return dest;
      };
      const record: IconRecord = {
        icon: copy(icon, 'icon'),
        foreground: copy(foreground, 'foreground'),
        background: copy(background, 'background'),
        versionCode: versionCode
      };
      IconCache.items.set(bundleName, record);
      const items: Record<string, IconRecord> = {};
      IconCache.items.forEach((value: IconRecord, key: string) => {
        items[key] = value;
      });
      const index: IconIndex = { items: items };
      JsonFile.write(`${IconCache.dir}/index.json`, index);
    } catch (_) {
      // 图标只是锦上添花
    }
  }
}
