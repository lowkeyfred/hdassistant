import { fileIo as fs } from '@kit.CoreFileKit';

/** 沙箱里的小 JSON 文件：读失败返回 undefined，写入走临时文件 + rename，避免写一半 */
export class JsonFile {
  static read<T>(path: string): T | undefined {
    try {
      if (!fs.accessSync(path)) {
        return undefined;
      }
      return JSON.parse(fs.readTextSync(path)) as T;
    } catch (_) {
      return undefined;
    }
  }

  static write(path: string, value: Object): void {
    const tmp: string = `${path}.tmp`;
    const file = fs.openSync(tmp, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, JSON.stringify(value));
    } finally {
      fs.closeSync(file);
    }
    fs.renameSync(tmp, path);
  }

  static ensureDir(path: string): void {
    if (!fs.accessSync(path)) {
      fs.mkdirSync(path, true);
    }
  }

  static exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (_) {
      return false;
    }
  }

  static remove(path: string): void {
    try {
      fs.unlinkSync(path);
    } catch (_) {
      // 不存在即视为已删除
    }
  }
}
