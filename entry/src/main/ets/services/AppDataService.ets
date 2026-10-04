import { JsonFile } from '../common/JsonFile';
import { exportToDownloads } from '../viewmodel/DeviceTools';
import { HdcService } from './HdcService';

/** 打包的目录（相对 ./data/storage/el2）：文件、首选项、数据库；不含缓存 */
const PACK: string = '$(ls -d base/files base/preferences database 2>/dev/null)';
const REMOTE_EXPORT: string = 'base/cache/.hda-export.tgz';
const REMOTE_IMPORT: string = 'base/cache/.hda-import.tgz';

/**
 * 调试应用的数据（hdc -b 进入它的沙箱，只有调试签名的应用可用）：占用空间、整体导出 / 导入。
 * 正式签名的应用沙箱对 hdc 不可见。
 */
export class AppDataService {
  /** 沙箱占用，如 "8.1M"；取不到返回空 */
  static async size(target: string, bundle: string): Promise<string> {
    const output: string = await HdcService.getInstance().shellAs(target, bundle, 'du -sh ./data/storage/el2');
    const match: RegExpExecArray | null = /^(\S+)\s+\.\/data/m.exec(output);
    return match !== null ? match[1] : '';
  }

  /** 打包 files / preferences / database，取回后保存到 <下载>/鸿蒙调试助手/，返回本地路径 */
  static async exportAll(target: string, bundle: string, cacheDir: string): Promise<string> {
    const hdc: HdcService = HdcService.getInstance();
    const pack: string = await hdc.shellAs(target, bundle,
      `cd ./data/storage/el2 && tar -czf ${REMOTE_EXPORT} ${PACK} && echo hda-pack-ok`);
    if (!pack.includes('hda-pack-ok')) {
      throw new Error(pack.length > 0 ? pack.split('\n')[0] : '打包失败');
    }
    const name: string = `${bundle}-data-${AppDataService.stamp()}.tgz`;
    const temp: string = `${cacheDir}/${name}`;
    try {
      await hdc.recv(target, `data/storage/el2/${REMOTE_EXPORT}`, temp, bundle);
      if (!JsonFile.exists(temp)) {
        throw new Error('取回数据包失败');
      }
      return exportToDownloads(temp, name);
    } finally {
      JsonFile.remove(temp);
      await hdc.shellAs(target, bundle, `rm -f ./data/storage/el2/${REMOTE_EXPORT}`);
    }
  }

  /** 导入 exportAll 生成的数据包（覆盖同名文件）；先强制停止应用，避免运行中写入冲突 */
  static async importAll(target: string, bundle: string, localTgz: string): Promise<void> {
    const hdc: HdcService = HdcService.getInstance();
    await hdc.shell(target, `aa force-stop ${bundle}`);
    const sent: string = await hdc.send(target, localTgz, `data/storage/el2/${REMOTE_IMPORT}`, bundle);
    if (sent.toLowerCase().includes('[fail]')) {
      throw new Error(sent.split('\n')[0]);
    }
    const output: string = await hdc.shellAs(target, bundle,
      `cd ./data/storage/el2 && tar -xzf ${REMOTE_IMPORT} && echo hda-unpack-ok; rm -f ${REMOTE_IMPORT}`);
    if (!output.includes('hda-unpack-ok')) {
      throw new Error(output.length > 0 ? output.split('\n')[0] : '解包失败');
    }
  }

  private static stamp(): string {
    const date: Date = new Date();
    const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${date.getFullYear()}${pad(date.getMonth() + 1)}${pad(date.getDate())}-` +
      `${pad(date.getHours())}${pad(date.getMinutes())}${pad(date.getSeconds())}`;
  }
}
