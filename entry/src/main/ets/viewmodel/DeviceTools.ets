import { Environment, fileIo as fs } from '@kit.CoreFileKit';
import { JsonFile } from '../common/JsonFile';
import { HdcService } from '../services/HdcService';

/** 导出到 <下载>/鸿蒙调试助手/，返回目标路径 */
export function exportToDownloads(source: string, name: string): string {
  const dir: string = `${Environment.getUserDownloadDir()}/鸿蒙调试助手`;
  JsonFile.ensureDir(dir);
  const dest: string = `${dir}/${name}`;
  fs.copyFileSync(source, dest);
  return dest;
}

/** shell 参数里的路径：单引号包起来，内部单引号转义 */
export function quote(path: string): string {
  return `'${path.replace(/'/g, `'\\''`)}'`;
}

// ---------------------------------------------------------------- 日志

export enum LogLevel {
  ALL = '',
  DEBUG = 'D',
  INFO = 'I',
  WARN = 'W',
  ERROR = 'E',
  FATAL = 'F'
}

const LOG_POLL_MS: number = 2000;
const LOG_FETCH_LINES: number = 500;
const LOG_KEEP_LINES: number = 3000;

/**
 * 设备日志：每 2 秒 `hilog -x | tail -n 500` 拉一次，与已有内容按行对齐后只追加新行。
 * （hilog 的 -z 不能和 -x 同用；hdc 客户端是一次性命令，不能长连接流式读取。）
 */
@ObservedV2
export class LogSession {
  @Trace lines: string[] = [];
  @Trace running: boolean = false;
  @Trace level: LogLevel = LogLevel.ALL;
  /** 本地过滤关键字（不区分大小写） */
  @Trace keyword: string = '';
  @Trace error: string = '';

  private target: string = '';
  private timer: number = -1;
  private fetching: boolean = false;

  /** 正在拉取日志的 hdc 目标 */
  get attachedTarget(): string {
    return this.target;
  }

  get visibleLines(): string[] {
    const keyword: string = this.keyword.trim().toLowerCase();
    return keyword.length === 0 ? this.lines :
      this.lines.filter((line: string) => line.toLowerCase().includes(keyword));
  }

  attach(target: string): void {
    if (this.target !== target) {
      this.stop();
      this.target = target;
      this.lines = [];
      this.error = '';
    }
  }

  start(): void {
    if (this.running || this.target.length === 0) {
      return;
    }
    this.running = true;
    void this.fetch();
    this.timer = setInterval(() => {
      void this.fetch();
    }, LOG_POLL_MS);
  }

  stop(): void {
    this.running = false;
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  setLevel(level: LogLevel): void {
    this.level = level;
    this.lines = [];
    if (this.running) {
      void this.fetch();
    }
  }

  /** 清空设备上的日志缓冲区（hilog -r）和本地内容 */
  async clearDevice(): Promise<void> {
    if (this.target.length === 0) {
      return;
    }
    await HdcService.getInstance().shell(this.target, 'hilog -r');
    this.lines = [];
  }

  /** 导出当前（过滤后的）内容到下载目录 */
  export(cacheDir: string): string {
    const name: string = `hilog-${this.target.replace(/[^A-Za-z0-9]/g, '_')}-${Date.now()}.txt`;
    const temp: string = `${cacheDir}/${name}`;
    const file = fs.openSync(temp, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, this.visibleLines.join('\n'));
    } finally {
      fs.closeSync(file);
    }
    try {
      return exportToDownloads(temp, name);
    } finally {
      JsonFile.remove(temp);
    }
  }

  private async fetch(): Promise<void> {
    if (this.fetching || this.target.length === 0) {
      return;
    }
    this.fetching = true;
    const target: string = this.target;
    try {
      const level: string = this.level.length > 0 ? ` -L ${this.level}` : '';
      const output: string =
        await HdcService.getInstance().shell(target, `hilog -x${level} | tail -n ${LOG_FETCH_LINES}`);
      if (target !== this.target) {
        return;
      }
      const fresh: string[] = output.split('\n').filter((line: string) => line.trim().length > 0);
      this.lines = LogSession.merge(this.lines, fresh).slice(-LOG_KEEP_LINES);
      this.error = '';
    } catch (err) {
      this.error = (err as Error).message ?? String(err);
    } finally {
      this.fetching = false;
    }
  }

  /** 在新批次里找到已有的最后一行，只追加它之后的内容；找不到（日志滚得太快）就整批追加 */
  private static merge(old: string[], fresh: string[]): string[] {
    if (old.length === 0) {
      return fresh;
    }
    const last: string = old[old.length - 1];
    const index: number = fresh.lastIndexOf(last);
    return old.concat(index >= 0 ? fresh.slice(index + 1) : fresh);
  }
}

// ---------------------------------------------------------------- 文件

export interface RemoteFile {
  name: string;
  isDir: boolean;
  size: number;
  /** yyyy-MM-dd HH:mm */
  modified: string;
}

/** 常用起点：用户文件（文档、下载、图片……）与 hdc 可写的临时目录 */
export const FILE_ROOTS: string[] = ['/storage/media/100/local/files/Docs', '/data/local/tmp'];

/** 调试应用沙箱的根（hdc -b 视角） */
export const APP_DATA_ROOT: string = './data/storage/el2';

/**
 * 设备文件浏览：shell 身份能访问的范围；或调试应用的沙箱（bundle 非空，hdc -b）。
 */
@ObservedV2
export class FileBrowser {
  @Trace path: string = FILE_ROOTS[0];
  /** 非空 = 浏览这个调试应用的沙箱 */
  @Trace bundle: string = '';
  @Trace entries: RemoteFile[] = [];
  @Trace loading: boolean = false;
  @Trace error: string = '';
  @Trace busy: string = '';

  private target: string = '';

  attach(target: string): void {
    if (this.target !== target || this.bundle.length > 0) {
      this.target = target;
      this.bundle = '';
      this.path = FILE_ROOTS[0];
      this.entries = [];
      void this.refresh();
    }
  }

  /** 浏览调试应用的沙箱 */
  attachApp(target: string, bundle: string): void {
    this.target = target;
    this.bundle = bundle;
    this.path = `${APP_DATA_ROOT}/base`;
    this.entries = [];
    void this.refresh();
  }

  get root(): string {
    return this.bundle.length > 0 ? APP_DATA_ROOT : '/';
  }

  async open(path: string): Promise<void> {
    this.path = path.length > 1 ? path.replace(/\/+$/, '') : path;
    await this.refresh();
  }

  async up(): Promise<void> {
    if (this.path === this.root) {
      return;
    }
    const index: number = this.path.lastIndexOf('/');
    await this.open(index > 0 ? this.path.substring(0, index) : '/');
  }

  child(name: string): string {
    return this.path === '/' ? `/${name}` : `${this.path}/${name}`;
  }

  async refresh(): Promise<void> {
    if (this.target.length === 0) {
      return;
    }
    this.loading = true;
    this.error = '';
    const target: string = this.target;
    const path: string = this.path;
    try {
      const output: string = await this.exec(`ls -la ${quote(path)}`);
      if (target !== this.target || path !== this.path) {
        return;
      }
      const entries: RemoteFile[] = FileBrowser.parse(output);
      if (entries.length === 0 && output.toLowerCase().includes('denied')) {
        this.error = '没有权限访问这个目录';
      }
      this.entries = entries;
    } catch (err) {
      this.error = (err as Error).message ?? String(err);
    } finally {
      this.loading = false;
    }
  }

  /** 下载到 <下载>/鸿蒙调试助手/，返回本地路径 */
  async download(file: RemoteFile, cacheDir: string): Promise<string> {
    this.busy = `正在下载 ${file.name}`;
    try {
      const temp: string = `${cacheDir}/download-${Date.now()}-${file.name}`;
      const output: string =
        await HdcService.getInstance().recv(this.target, this.transferPath(this.child(file.name)), temp, this.bundle);
      if (!JsonFile.exists(temp)) {
        throw new Error(output.length > 0 ? output.split('\n')[0] : '下载失败');
      }
      try {
        return exportToDownloads(temp, file.name);
      } finally {
        JsonFile.remove(temp);
      }
    } finally {
      this.busy = '';
    }
  }

  /** 上传本应用沙箱里的文件到当前目录 */
  async upload(local: string, name: string): Promise<void> {
    this.busy = `正在上传 ${name}`;
    try {
      const output: string =
        await HdcService.getInstance().send(this.target, local, this.transferPath(this.child(name)), this.bundle);
      if (output.toLowerCase().includes('[fail]') || output.toLowerCase().includes('error')) {
        throw new Error(output.split('\n')[0]);
      }
      await this.refresh();
    } finally {
      this.busy = '';
    }
  }

  async remove(file: RemoteFile): Promise<void> {
    this.busy = `正在删除 ${file.name}`;
    try {
      const output: string = await this.exec(`rm -rf ${quote(this.child(file.name))}`);
      if (output.toLowerCase().includes('denied')) {
        throw new Error('没有权限删除');
      }
      await this.refresh();
    } finally {
      this.busy = '';
    }
  }

  /** shell 或 shell -b */
  private exec(command: string): Promise<string> {
    const hdc: HdcService = HdcService.getInstance();
    return this.bundle.length > 0 ? hdc.shellAs(this.target, this.bundle, command) : hdc.shell(this.target, command);
  }

  /** file send / recv -b 用沙箱内相对路径（去掉开头的 ./） */
  private transferPath(path: string): string {
    return this.bundle.length > 0 ? path.replace(/^\.\//, '') : path;
  }

  /** toybox `ls -la`：权限 链接数 属主 属组 大小 日期 时间 名称（符号链接带 " -> 目标"） */
  private static parse(output: string): RemoteFile[] {
    const result: RemoteFile[] = [];
    for (const line of output.split('\n')) {
      const match: RegExpExecArray | null =
        /^([dlcbsp-])[rwxsStT-]{9}\S*\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})\s+(.+)$/
          .exec(line.trimEnd());
      if (match === null) {
        continue;
      }
      const name: string = match[4].split(' -> ')[0];
      if (name === '.' || name === '..') {
        continue;
      }
      result.push({ name: name, isDir: match[1] === 'd', size: Number(match[2]), modified: match[3] });
    }
    result.sort((a: RemoteFile, b: RemoteFile) => a.isDir !== b.isDir ? (a.isDir ? -1 : 1) : a.name.localeCompare(b.name));
    return result;
  }
}
