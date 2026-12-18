import { childProcessManager, ChildProcessArgs, common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { socket } from '@kit.NetworkKit';
import { hdcClientAsync, HdcClientResult } from 'libhdc_napi.so';
import { ConnState } from '../model/Models';

const DOMAIN: number = 0x0000;
const TAG: string = 'HdcService';
/** HDA 自己的 hdc server 端口：避开系统 hdc（8710）、CLI（18719）和旧版 HDA（18710） */
export const SERVER_PORT: number = 18720;
/** 设备会话尚未建立好时 hdc 的报错码 */
const CHANNEL_ESTABLISHING: string = '[E000004]';
const CHANNEL_RETRIES: number = 8;
const CHANNEL_RETRY_MS: number = 1000;
const SERVER_ENTRY: string = 'libhdc_child.so:Main';
const SERVER_START_TIMEOUT_MS: number = 8000;

/**
 * hdc：子进程里跑一个标准 hdc server（`hdc -m`），本进程作为客户端发命令。
 *
 * 只做命令通道，不做业务：设备状态、应用列表等由 DeviceStore / AppService 组织。
 * 主机密钥放在 filesDir（永久保存，设备只需信任一次）。
 */
export class HdcService {
  private static instance: HdcService | null = null;
  private filesDir: string = '';
  private cacheDir: string = '';
  private starting: Promise<void> | null = null;
  private captureSeq: number = 0;
  /** server 已确认可用：之后的命令不再逐条探测 */
  private ready: boolean = false;
  /** 本进程是否已拉起过 server 子进程 */
  private childStarted: boolean = false;

  static getInstance(): HdcService {
    if (HdcService.instance === null) {
      HdcService.instance = new HdcService();
    }
    return HdcService.instance;
  }

  /** 同一进程只初始化一次：主窗口与安装器都会调用，重复清理会删掉正在使用的输出捕获文件 */
  init(context: common.Context): void {
    if (this.filesDir.length > 0) {
      return;
    }
    this.filesDir = context.filesDir;
    this.cacheDir = context.cacheDir;
    this.cleanLogs();
  }

  /** server 已确认可用（托盘显示 hdc 状态） */
  get serverReady(): boolean {
    return this.ready;
  }

  /** 保证 server 在跑：已在跑（包括上一次启动留下的）就复用，否则拉起子进程并等它可用 */
  async ensureServer(): Promise<void> {
    if (this.ready) {
      return;
    }
    if (this.starting !== null) {
      return this.starting;
    }
    const task: Promise<void> = this.startServer();
    this.starting = task;
    try {
      await task;
      this.ready = true;
    } finally {
      this.starting = null;
    }
  }

  /**
   * 执行一条 hdc 命令，返回控制台输出。
   * - server 不在了（例如子进程被系统回收）：重新拉起再试一次；
   * - 设备会话还在建立（USB 刚插上 / server 刚启动时握手要一两秒，报 E000004）：稍等重试。
   */
  async run(command: string, target: string = ''): Promise<string> {
    let output: string = await this.runOnce(command, target);
    if (this.ready && output.toLowerCase().includes('connect server failed')) {
      this.ready = false;
      await this.ensureServer();
      output = await this.runOnce(command, target);
    }
    for (let i = 0; i < CHANNEL_RETRIES && output.includes(CHANNEL_ESTABLISHING); i++) {
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, CHANNEL_RETRY_MS));
      output = await this.runOnce(command, target);
    }
    return output;
  }

  private async runOnce(command: string, target: string): Promise<string> {
    const capture: string = `${this.cacheDir}/hdc-client-${++this.captureSeq}.out`;
    const result: HdcClientResult = await hdcClientAsync(command, target, SERVER_PORT, capture);
    return result.output.trim();
  }

  /** hdc 每次启动会轮转出一个 hdc-<时间>.log，只保留当前的 */
  private cleanLogs(): void {
    try {
      for (const name of fs.listFileSync(this.cacheDir)) {
        if (/^hdc-\d{8}-\d+\.log$/.test(name) || name.startsWith('last-') || /^hdc-client-\d+\.out$/.test(name)) {
          fs.unlinkSync(`${this.cacheDir}/${name}`);
        }
      }
    } catch (_) {
      // 缓存目录，系统也会清理
    }
  }

  async shell(target: string, command: string): Promise<string> {
    await this.ensureServer();
    return this.run(`shell ${command}`, target);
  }

  /**
   * 安装本应用沙箱里的签名包（单个 .hap，或回包并整体签名的 .app）：传到设备 /data/local/tmp
   * 下一个目录，再在设备上 `bm install -p <文件> [<文件>...]` 装。bm 不认"目录"形态（目录会报
   * 9568269），所以要逐个包文件传。
   * 不用 `hdc install`：它失败时只输出「AppMod finish」，没有 bm 的错误码与原因。
   */
  async install(target: string, files: string[]): Promise<string> {
    await this.ensureServer();
    const remoteDir: string = `/data/local/tmp/hda_install_${Date.now()}`;
    await this.shell(target, `mkdir -p ${remoteDir}`);
    try {
      const remote: string[] = [];
      for (const file of files) {
        const path: string = `${remoteDir}/${file.substring(file.lastIndexOf('/') + 1)}`;
        const sent: string = await this.send(target, file, path);
        if (!sent.toLowerCase().includes('finish') || sent.includes('[Fail]')) {
          return sent;
        }
        remote.push(path);
      }
      return await this.shell(target, `bm install -r -p ${remote.join(' ')}`);
    } finally {
      await this.shell(target, `rm -rf ${remoteDir}`);
    }
  }


  /**
   * 设备文件 → 本应用沙箱。bundle 非空时以该调试应用的沙箱视角（hdc -b），remote 为沙箱内相对路径。
   */
  async recv(target: string, remote: string, local: string, bundle: string = ''): Promise<string> {
    await this.ensureServer();
    const as: string = bundle.length > 0 ? `-b ${bundle} ` : '';
    return this.run(`file recv ${as}${remote} ${local}`, target);
  }

  /** 本应用沙箱 → 设备（bundle 同上） */
  async send(target: string, local: string, remote: string, bundle: string = ''): Promise<string> {
    await this.ensureServer();
    const as: string = bundle.length > 0 ? `-b ${bundle} ` : '';
    return this.run(`file send ${as}${local} ${remote}`, target);
  }

  /** 在调试应用的沙箱视角执行（hdc shell -b）：当前目录即沙箱根，路径用 ./data/storage/... */
  async shellAs(target: string, bundle: string, command: string): Promise<string> {
    await this.ensureServer();
    return this.run(`shell -b ${bundle} ${command}`, target);
  }

  /** 连接（tconn）后返回该目标的状态 */
  async connect(target: string): Promise<ConnState> {
    if (!(await this.tcpReachable(target, 2500))) {
      return ConnState.OFFLINE;
    }
    await this.ensureServer();
    const output: string = await this.run(`tconn ${target}`);
    hilog.info(DOMAIN, TAG, 'tconn %{public}s: %{public}s', target, output);
    const states: Map<string, ConnState> = await this.targets();
    return states.get(target) ?? ConnState.OFFLINE;
  }

  async disconnect(target: string): Promise<void> {
    await this.ensureServer();
    await this.run(`tconn ${target} -remove`);
  }

  /**
   * `list targets -v`：每行「目标 \t 传输 \t 状态 \t 主机 \t hdc」。
   * 目标是 ip:port（无线 / 本机）或设备序列号（USB）；没有设备时输出「[Empty]」。
   */
  async targets(): Promise<Map<string, ConnState>> {
    await this.ensureServer();
    const output: string = await this.run('list targets -v');
    const states: Map<string, ConnState> = new Map<string, ConnState>();
    for (const line of output.split('\n')) {
      const fields: string[] = line.split(/\s+/).filter((field: string) => field.length > 0);
      if (fields.length < 4 || !['USB', 'TCP', 'UART'].includes(fields[1])) {
        continue;
      }
      const state: string = fields[2].toLowerCase();
      if (state === 'unauthorized') {
        states.set(fields[0], ConnState.UNAUTHORIZED);
      } else if (state === 'connected') {
        states.set(fields[0], ConnState.CONNECTED);
      } else if (['offline', 'ready', 'unknown'].includes(state)) {
        states.set(fields[0], ConnState.OFFLINE);
      }
    }
    return states;
  }

  /** USB 目标是设备序列号，无线 / 本机目标是 ip:port */
  static isUsbTarget(target: string): boolean {
    return target.length > 0 && !target.includes(':');
  }

  private async startServer(): Promise<void> {
    // 本进程第一次直接拉起子进程：没有 server 时探测要等十几秒；端口已被旧 server 占用时子进程自行退出，复用旧的
    if (this.childStarted && await this.serverReachable()) {
      return;
    }
    const hdcDir: string = `${this.filesDir}/hdc`;
    try {
      if (!fs.accessSync(hdcDir)) {
        fs.mkdirSync(hdcDir, true);
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'mkdir %{public}s failed: %{public}s', hdcDir, JSON.stringify(err));
    }
    const args: ChildProcessArgs = {
      entryParams: `port=${SERVER_PORT};key=${hdcDir}/hdckey;log=${this.cacheDir}/hdc-server.log;tmp=${this.cacheDir}`
    };
    try {
      const pid: number = await childProcessManager.startNativeChildProcess(SERVER_ENTRY, args);
      hilog.info(DOMAIN, TAG, 'hdc server child started, pid=%{public}d', pid);
      this.childStarted = true;
    } catch (err) {
      throw new Error(`无法启动 hdc 服务：${JSON.stringify(err)}`);
    }
    const deadline: number = Date.now() + SERVER_START_TIMEOUT_MS;
    while (Date.now() < deadline) {
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, 200));
      if (await this.serverReachable()) {
        return;
      }
    }
    throw new Error('hdc 服务启动超时');
  }

  /**
   * 直接连一下 server 端口：没在监听时立即被拒。
   * 不用 hdc 客户端探测：server 不在时客户端会重试好几秒才报 "Connect server failed"。
   */
  private async serverReachable(): Promise<boolean> {
    const tcp: socket.TCPSocket = socket.constructTCPSocketInstance();
    try {
      await tcp.connect({ address: { address: '127.0.0.1', port: SERVER_PORT, family: 1 }, timeout: 500 });
      return true;
    } catch (_) {
      return false;
    } finally {
      tcp.close().catch(() => {});
    }
  }

  /** 快速 TCP 预探测：避免错误/不可达的 IP:端口长时间阻塞 hdc tconn */
  private async tcpReachable(target: string, timeoutMs: number = 2500): Promise<boolean> {
    const sep: number = target.lastIndexOf(':');
    if (sep <= 0 || sep >= target.length - 1) {
      return false;
    }
    const host: string = target.substring(0, sep);
    const portStr: string = target.substring(sep + 1);
    if (!/^\d{1,5}$/.test(portStr)) {
      return false;
    }
    const port: number = Number(portStr);
    if (port < 1 || port > 65535) {
      return false;
    }
    if (!/^\d{1,3}(\.\d{1,3}){3}$/.test(host)) {
      return true;
    }
    const tcp: socket.TCPSocket = socket.constructTCPSocketInstance();
    let timer: number = -1;
    try {
      const connectTask: Promise<boolean> = tcp.connect({
        address: { address: host, port: port, family: 1 },
        timeout: timeoutMs
      }).then(() => true);
      const timeoutTask: Promise<boolean> = new Promise<boolean>((resolve: (value: boolean) => void) => {
        timer = setTimeout(() => {
          resolve(false);
        }, timeoutMs + 300);
      });
      return await Promise.race([connectTask, timeoutTask]);
    } catch (_) {
      return false;
    } finally {
      if (timer >= 0) {
        clearTimeout(timer);
      }
      tcp.close().catch(() => {});
    }
  }
}
