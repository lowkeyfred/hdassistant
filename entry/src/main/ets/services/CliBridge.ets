import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { buffer, util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AccountService, DevEcoSession } from './AccountService';
import { InstallService } from './InstallService';
import { KEY_ALIAS, SigningMaterial, SigningService, TargetDevice } from './SigningService';

/** 终端 CLI 连接的端口（hdc server 用 18720） */
export const CLI_BRIDGE_PORT: number = 18721;

const DOMAIN: number = 0x0000;
const TAG: string = 'CliBridge';
/** 一行请求的上限：只有包名和 ACL，远小于此 */
const MAX_REQUEST_BYTES: number = 64 * 1024;

interface BridgeRequest {
  refresh?: boolean;
  op?: string;
  bundleName?: string;
  acl?: string[];
  /** 目标设备；缺省为本机 */
  udid?: string;
  deviceName?: string;
}

interface BridgeResponse {
  cached?: boolean;
  ok: boolean;
  error?: string;
  /** op=device：本机 UDID 与登记用的设备名 */
  udid?: string;
  deviceName?: string;
  nickName?: string;
  keyAlias?: string;
  password?: string;
  /** 以下为 base64 文件内容 */
  keystore?: string;
  cert?: string;
  profile?: string;
}

/**
 * 终端 CLI 通道：主进程（窗口或托盘）监听 127.0.0.1:CLI_BRIDGE_PORT，CLI 用它取签名材料，
 * 不必自己登录。终端与应用沙箱互不可见，回环 TCP 是两边都能用的通道。
 *
 * 协议：一行 JSON 请求，回一行 JSON：
 * - `{"op":"device"}`：本机 UDID 与设备名（CLI 安装到本机时用，终端自己读不到）；
 * - `{"op":"material","bundleName":…,"acl":[…],"udid"?,"deviceName"?}`：账号级调试密钥（p12）、证书与该包的
 *   profile（同应用内安装用的那套，按需申请或复用）。
 * 不发登录会话，也不读其他文件。
 */
export class CliBridge {
  private static instance: CliBridge | null = null;
  private server: socket.TCPSocketServer | null = null;
  private filesDir: string = '';
  /** 请求串行处理：签名材料的申请 / 复用不并发 */
  private queue: Promise<void> = Promise.resolve();

  static getInstance(): CliBridge {
    if (CliBridge.instance === null) {
      CliBridge.instance = new CliBridge();
    }
    return CliBridge.instance;
  }

  async start(filesDir: string): Promise<void> {
    if (this.server !== null) {
      return;
    }
    this.filesDir = filesDir;
    const server: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    server.on('connect', (client: socket.TCPSocketConnection) => {
      this.serve(client);
    });
    try {
      await server.listen({ address: '127.0.0.1', port: CLI_BRIDGE_PORT, family: 1 });
      this.server = server;
      hilog.info(DOMAIN, TAG, 'listening on %{public}d', CLI_BRIDGE_PORT);
    } catch (err) {
      // 端口被占用（例如另一个实例）：CLI 退回自己登录
      hilog.warn(DOMAIN, TAG, 'listen failed: %{public}s', JSON.stringify(err));
    }
  }

  private serve(client: socket.TCPSocketConnection): void {
    let pending: string = '';
    let handled: boolean = false;
    client.on('message', (info: socket.SocketMessageInfo) => {
      if (handled) {
        return;
      }
      pending += buffer.from(info.message).toString('utf-8');
      const end: number = pending.indexOf('\n');
      if (end < 0 && pending.length < MAX_REQUEST_BYTES) {
        return;
      }
      handled = true;
      const line: string = end >= 0 ? pending.substring(0, end) : '';
      this.queue = this.queue.then(async () => {
        const response: BridgeResponse = await this.handle(line);
        try {
          await client.send({ data: `${JSON.stringify(response)}\n` });
        } catch (err) {
          hilog.warn(DOMAIN, TAG, 'send failed: %{public}s', JSON.stringify(err));
        }
        client.close().catch((_: BusinessError) => {
        });
      });
    });
  }

  private async handle(line: string): Promise<BridgeResponse> {
    try {
      const request: BridgeRequest = JSON.parse(line) as BridgeRequest;
      if (request.op === 'device') {
        const local: TargetDevice | undefined = await InstallService.localDevice(this.filesDir);
        return local === undefined ?
          { ok: false, error: '无法获取本机 UDID：请开启无线调试并确认信任后重试（端口自动识别）' } :
          { ok: true, udid: local.udid, deviceName: local.name };
      }
      if (request.op !== 'material') {
        return { ok: false, error: `不支持的请求：${request.op ?? ''}` };
      }
      const bundleName: string = request.bundleName ?? '';
      if (!/^[A-Za-z][A-Za-z0-9_.]{2,127}$/.test(bundleName)) {
        return { ok: false, error: `无效的包名：${bundleName}` };
      }
      const acl: string[] = (request.acl ?? []).filter((name: string) => typeof name === 'string');
      const device: TargetDevice | undefined = await this.targetDevice(request);
      if (device === undefined) {
        return {
          ok: false,
          error: '无法获取本机 UDID：请开启无线调试并确认信任后重试（端口自动识别）'
        };
      }
      // 会话以文件为准：安装器窗口等其他进程可能刚登录过
      AccountService.getInstance().init(this.filesDir);
      const account: AccountService = AccountService.getInstance();
      if (request.refresh && account.current !== undefined) {
        SigningService.deleteProfile(this.filesDir, account.current.userId, bundleName);
      }
      let material: SigningMaterial | undefined = SigningService.cachedMaterial(this.filesDir, bundleName, acl, device.udid);
      const cached: boolean = material !== undefined;
      if (material === undefined) {
        const session: DevEcoSession = await account.ensureSilent();
        material = await SigningService.ensureMaterial(this.filesDir, session, bundleName, acl,
          device, (text: string) => hilog.info(DOMAIN, TAG, '%{public}s: %{public}s', bundleName, text));
      }
      hilog.info(DOMAIN, TAG, 'material sent for %{public}s', bundleName);
      return {
        ok: true,
        cached: cached,
        nickName: account.current?.nickName ?? '',
        keyAlias: KEY_ALIAS,
        password: material.password,
        keystore: CliBridge.readBase64(material.keystore),
        cert: CliBridge.readBase64(material.cert),
        profile: CliBridge.readBase64(material.profile)
      };
    } catch (err) {
      const message: string = (err as Error).message ?? String(err);
      hilog.warn(DOMAIN, TAG, 'request failed: %{public}s', message);
      return { ok: false, error: message };
    }
  }

  /** 请求里带 UDID 就用它（远程设备）；否则本机（见 InstallService.localDevice） */
  private async targetDevice(request: BridgeRequest): Promise<TargetDevice | undefined> {
    const udid: string = request.udid ?? '';
    if (udid.length > 0) {
      if (!/^[0-9A-Fa-f]{64}$/.test(udid)) {
        return undefined;
      }
      const name: string = (request.deviceName ?? '').replace(/[^A-Za-z0-9_-]/g, '-');
      return { udid: udid, name: name.length > 0 ? name : `hda-cli-${udid.substring(0, 6)}` };
    }
    return InstallService.localDevice(this.filesDir);
  }

  private static readBase64(path: string): string {
    const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const size: number = fs.statSync(file.fd).size;
      const data: ArrayBuffer = new ArrayBuffer(size);
      fs.readSync(file.fd, data);
      return new util.Base64Helper().encodeToStringSync(new Uint8Array(data));
    } finally {
      fs.closeSync(file);
    }
  }
}
