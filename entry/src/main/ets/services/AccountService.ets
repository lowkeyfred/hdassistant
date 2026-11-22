import { coreAgcAsync, coreCancelLogin, coreLoginAsync, coreRefreshSessionAsync } from 'libhdc_napi.so';
import { util } from '@kit.ArkTS';
import { JsonFile } from '../common/JsonFile';

interface JwtPayload {
  exp?: number;
}

/** 登录回调端口：被占用时 core 会顺延 */
const LOGIN_PORT: number = 3904;
const LOGIN_TIMEOUT_MS: number = 300000;

export interface DevEcoSession {
  userId: string;
  nickName: string;
  teamId: string;
  accessToken: string;
  jwtToken: string;
}

/** 显示登录界面的一方（每个窗口一个 LoginController） */
export interface LoginPresenter {
  /** 登录回调服务已就绪，url 为登录页 */
  begin(url: string): void;
  end(success: boolean): void;
}

export enum AccountState {
  /** 会话可直接使用 */
  VALID = 'valid',
  /** accessToken 过期但 JWT 还能换新 */
  REFRESHABLE = 'refreshable',
  /** 需要登录 */
  LOGIN = 'login',
  /** 网络或接口错误：状态未知 */
  UNKNOWN = 'unknown'
}

export interface AccountStatus {
  state: AccountState;
  nickName: string;
  /** JWT 到期时间（毫秒），解析不到为 0 */
  jwtExpiresAt: number;
  message: string;
}

/** coreAgcAsync 各操作的参数（字段按操作取用，见 libhdc_napi 的类型声明） */
export interface AgcArgs {
  udid?: string;
  deviceName?: string;
  deviceType?: number;
  certName?: string;
  csrPem?: string;
  certType?: number;
  certId?: string;
  provisionName?: string;
  deviceIds?: string[];
  packageName?: string;
  acl?: string[];
  sourceUrl?: string;
  outPath?: string;
}

/**
 * 华为开发者账号（DevEco 浏览器登录）。
 *
 * 会话永久存在沙箱 filesDir/account/session.json：覆盖安装保留，卸载才清除。
 * 使用前先用设备列表接口校验，失效时用 JWT 换新的 accessToken，JWT 也失效才重新走浏览器登录。
 * 以后支持多账户时按 userId 分目录（签名材料已按 userId 分开）。
 */
export class AccountService {
  private static instance: AccountService | null = null;
  private dir: string = '';
  private session: DevEcoSession | undefined = undefined;

  static getInstance(): AccountService {
    if (AccountService.instance === null) {
      AccountService.instance = new AccountService();
    }
    return AccountService.instance;
  }

  init(filesDir: string): void {
    this.dir = `${filesDir}/account`;
    this.session = JsonFile.read<DevEcoSession>(this.sessionPath());
  }

  get current(): DevEcoSession | undefined {
    return this.session;
  }

  /** 拿到可用的会话；需要登录时由 presenter 显示登录界面 */
  async ensure(presenter: LoginPresenter): Promise<DevEcoSession> {
    const session: DevEcoSession | undefined = await this.reuse();
    return session !== undefined ? session : this.login(presenter);
  }

  /** 不弹登录：校验或用 JWT 续期现有会话，不可用时抛错（给终端 CLI 通道用） */
  async ensureSilent(): Promise<DevEcoSession> {
    const session: DevEcoSession | undefined = await this.reuse();
    if (session === undefined) {
      throw new Error('鸿蒙调试助手还没有登录华为开发者账号：请先在应用里登录一次');
    }
    return session;
  }

  /** 现有会话可用就用，过期则用 JWT 续期；都不行返回 undefined */
  private async reuse(): Promise<DevEcoSession | undefined> {
    const saved: DevEcoSession | undefined = this.session;
    if (saved === undefined) {
      return undefined;
    }
    if (await AccountService.isValid(saved)) {
      return saved;
    }
    if (saved.jwtToken.length > 0) {
      try {
        const refreshed: DevEcoSession = JSON.parse(await coreRefreshSessionAsync(saved.jwtToken)) as DevEcoSession;
        if (await AccountService.isValid(refreshed)) {
          this.save(refreshed);
          return refreshed;
        }
      } catch (_) {
        // JWT 也失效：需要重新登录
      }
    }
    return undefined;
  }

  async login(presenter: LoginPresenter): Promise<DevEcoSession> {
    let success: boolean = false;
    try {
      const session: DevEcoSession = JSON.parse(await coreLoginAsync(LOGIN_PORT, LOGIN_TIMEOUT_MS,
        (url: string) => presenter.begin(url))) as DevEcoSession;
      this.save(session);
      success = true;
      return session;
    } finally {
      presenter.end(success);
    }
  }

  /** 预检用：不弹登录，只判断当前会话能否直接用 / 能否刷新 */
  async check(online: boolean = true): Promise<AccountStatus> {
    const saved: DevEcoSession | undefined = this.session;
    if (saved === undefined) {
      return { state: AccountState.LOGIN, nickName: '', jwtExpiresAt: 0, message: '未登录' };
    }
    const jwtExpiresAt: number = AccountService.jwtExpiry(saved.jwtToken);
    if (!online) {
      return { state: AccountState.UNKNOWN, nickName: saved.nickName, jwtExpiresAt: jwtExpiresAt,
        message: '安装需要申请新签名配置时才校验登录' };
    }
    try {
      await AccountService.agc<Object>(saved, 'listDevices', {});
      return { state: AccountState.VALID, nickName: saved.nickName, jwtExpiresAt: jwtExpiresAt, message: '' };
    } catch (err) {
      const message: string = (err as Error).message ?? String(err);
      if (AccountService.isNetworkError(message)) {
        return { state: AccountState.UNKNOWN, nickName: saved.nickName, jwtExpiresAt: jwtExpiresAt, message: message };
      }
      const refreshable: boolean = saved.jwtToken.length > 0 && (jwtExpiresAt === 0 || jwtExpiresAt > Date.now());
      return {
        state: refreshable ? AccountState.REFRESHABLE : AccountState.LOGIN,
        nickName: saved.nickName,
        jwtExpiresAt: jwtExpiresAt,
        message: message
      };
    }
  }

  /** JWT 的 exp（秒）→ 毫秒；不是标准 JWT 时返回 0 */
  static jwtExpiry(jwt: string): number {
    const parts: string[] = jwt.split('.');
    if (parts.length < 2) {
      return 0;
    }
    try {
      const base64: string = parts[1].replace(/-/g, '+').replace(/_/g, '/');
      const padded: string = base64 + '='.repeat((4 - base64.length % 4) % 4);
      const bytes: Uint8Array = new util.Base64Helper().decodeSync(padded);
      const payload: JwtPayload = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(bytes)) as JwtPayload;
      return typeof payload.exp === 'number' ? payload.exp * 1000 : 0;
    } catch (_) {
      return 0;
    }
  }

  private static isNetworkError(message: string): boolean {
    const text: string = message.toLowerCase();
    return text.includes('timed out') || text.includes('timeout') || text.includes('connect') ||
      text.includes('resolve') || text.includes('network');
  }

  cancelLogin(): void {
    coreCancelLogin();
  }

  logout(): void {
    this.session = undefined;
    JsonFile.remove(this.sessionPath());
  }

  /** 调用 AGC 接口（见 libhdc_napi 的 coreAgcAsync） */
  static async agc<T>(session: DevEcoSession, op: string, args: AgcArgs): Promise<T> {
    return JSON.parse(await coreAgcAsync(JSON.stringify(session), op, JSON.stringify(args))) as T;
  }

  private static async isValid(session: DevEcoSession): Promise<boolean> {
    try {
      await AccountService.agc<Object>(session, 'listDevices', {});
      return true;
    } catch (_) {
      return false;
    }
  }

  private save(session: DevEcoSession): void {
    this.session = session;
    JsonFile.ensureDir(this.dir);
    JsonFile.write(this.sessionPath(), session);
  }

  private sessionPath(): string {
    return `${this.dir}/session.json`;
  }
}
