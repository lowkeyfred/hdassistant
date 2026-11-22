import { common, Want } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AccountService } from '../services/AccountService';
import { IconCache } from '../services/IconCache';
import { InstallService, InstallTarget, LOCAL_TARGET, PreparedHap } from '../services/InstallService';
import { LoginController } from '../services/LoginController';
import { PermissionService } from '../services/PermissionService';
import { CheckItem, CheckState, PreflightService } from '../services/PreflightService';

const DOMAIN: number = 0x0000;
const TAG: string = 'InstallerStore';

/** 安装完成后通知主窗口刷新应用列表 */
export const EVENT_INSTALLED: string = 'hda.installed';

export enum TaskState {
  PREPARING = 'preparing',
  READY = 'ready',
  INSTALLING = 'installing',
  DONE = 'done',
  FAILED = 'failed'
}

@ObservedV2
export class InstallTask {
  readonly id: number;
  readonly uri: string;
  readonly target: InstallTarget;
  @Trace state: TaskState = TaskState.PREPARING;
  @Trace resign: boolean = false;
  @Trace hap: PreparedHap | undefined = undefined;
  @Trace fileName: string = '';
  @Trace checks: CheckItem[] = [];
  @Trace steps: string[] = [];
  @Trace error: string = '';

  constructor(id: number, uri: string, target: InstallTarget) {
    this.id = id;
    this.uri = uri;
    this.target = target;
    this.checks = PreflightService.pending(target);
    try {
      const path: string = uri.startsWith('file://') ? new fileUri.FileUri(uri).path : uri;
      this.fileName = decodeURIComponent(path.substring(path.lastIndexOf('/') + 1));
    } catch (_) {
      this.fileName = uri;
    }
  }

  get title(): string {
    const meta = this.hap?.meta;
    return meta === undefined ? this.fileName : (meta.label.length > 0 ? meta.label : meta.bundleName);
  }

  get checking(): boolean {
    return this.checks.some((item: CheckItem) => item.state === CheckState.RUNNING);
  }

  get canInstall(): boolean {
    return (this.state === TaskState.READY || this.state === TaskState.FAILED) && this.hap !== undefined &&
      !this.checking && !PreflightService.blocking(this.checks);
  }
}

/**
 * 安装器窗口的状态（InstallerAbility 与安装器页面共用 InstallerStore.shared）。
 *
 * 不用 AppStorage：主窗口和安装器同进程，全局状态会互相覆盖（旧版的问题）。
 * 新的文件只追加到队列，不打断正在进行的安装；同一时间只安装一个。
 */
@ObservedV2
export class InstallerStore {
  /** InstallerAbility 是 singleton，进程内只有一个安装器窗口 */
  static readonly shared: InstallerStore = new InstallerStore();

  @Trace tasks: InstallTask[] = [];
  @Trace selectedId: number = 0;
  @Trace installing: boolean = false;
  @Trace closing: boolean = false;
  readonly login: LoginController = new LoginController();

  private context: common.UIAbilityContext | undefined = undefined;
  private nextId: number = 1;
  private owner: number = 0;

  get selected(): InstallTask | undefined {
    return this.tasks.find((task: InstallTask) => task.id === this.selectedId) ?? this.tasks[0];
  }

  /**
   * 新的安装器实例接管；返回所有权令牌。旧实例可能稍后才销毁，
   * 它的 dispose 带着旧令牌，不会清掉新实例的任务。
   */
  attach(context: common.UIAbilityContext): number {
    this.context = context;
    this.owner++;
    if (!this.tasks.some((task: InstallTask) => task.state === TaskState.INSTALLING)) {
      InstallService.sweepStale(context.cacheDir);
    }
    return this.owner;
  }

  /** 收到一个文件（冷启动或再次双击） */
  enqueue(uri: string, target: InstallTarget = LOCAL_TARGET): void {
    if (uri.length === 0 || this.context === undefined) {
      return;
    }
    const pending: InstallTask | undefined = this.tasks.find((task: InstallTask) =>
      task.uri === uri && task.target.connectKey === target.connectKey && task.state !== TaskState.DONE);
    if (pending !== undefined) {
      this.selectedId = pending.id;
      return;
    }
    const task: InstallTask = new InstallTask(this.nextId++, uri, target);
    this.tasks = this.tasks.concat([task]);
    this.selectedId = task.id;
    void this.prepare(task);
  }

  select(task: InstallTask): void {
    this.selectedId = task.id;
  }

  async recheck(task: InstallTask): Promise<void> {
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined || task.hap === undefined || task.state === TaskState.INSTALLING) {
      return;
    }
    task.checks = PreflightService.pending(task.target);
    const hap: PreparedHap = task.hap;
    await PreflightService.run(context, hap, task.target, (item: CheckItem) => {
      task.checks = task.checks.map((old: CheckItem) => old.id === item.id ? item : old);
    }, task.resign);
  }

  /** 预检里的「登录」：先登录，安装时就不用再等 */
  async loginNow(task: InstallTask): Promise<void> {
    try {
      await AccountService.getInstance().ensure(this.login);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'login failed: %{public}s', (err as Error).message);
    }
    await this.recheck(task);
  }

  async openSettings(): Promise<void> {
    if (this.context !== undefined) {
      await PermissionService.openAppSettings(this.context);
    }
  }

  async install(task: InstallTask): Promise<void> {
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined || task.hap === undefined || this.installing || this.closing || !task.canInstall) {
      return;
    }
    const hap: PreparedHap = task.hap;
    this.installing = true;
    task.state = TaskState.INSTALLING;
    task.steps = [];
    task.error = '';
    try {
      await InstallService.install(hap, {
        resign: task.resign,
        filesDir: context.filesDir,
        target: task.target,
        localTarget: '',
        presenter: this.login,
        log: (line: string) => {
          task.steps = task.steps.concat([line]);
        }
      });
      task.state = TaskState.DONE;
      // 图标缓存只对本机列表有意义，但远程设备的应用列表同样按包名查，一并保存
      IconCache.save(hap.meta.bundleName, hap.meta.versionCode, hap.meta.icon, hap.meta.foreground, hap.meta.background);
      emitter.emit(EVENT_INSTALLED, { data: { bundleName: hap.meta.bundleName } });
    } catch (err) {
      task.error = (err as Error).message ?? String(err);
      hilog.warn(DOMAIN, TAG, 'install failed: %{public}s', task.error);
      task.state = TaskState.FAILED;
    } finally {
      this.installing = false;
    }
  }

  /** 打开刚装好的应用 */
  async launch(task: InstallTask): Promise<string> {
    const meta = task.hap?.meta;
    if (this.context === undefined || meta === undefined || meta.mainElement.length === 0) {
      return '这个应用没有可启动的入口';
    }
    const want: Want = { bundleName: meta.bundleName, abilityName: meta.mainElement };
    try {
      await this.context.startAbility(want);
      return '';
    } catch (err) {
      return `无法打开：${(err as Error).message ?? String(err)}`;
    }
  }

  /** 使用 Ability 持有的上下文关闭；失败保留最后一个任务，允许重试。 */
  async closeTask(task: InstallTask): Promise<string> {
    if (this.closing || task.state === TaskState.INSTALLING) {
      return '';
    }
    if (!this.tasks.some((item: InstallTask) => item.id === task.id)) {
      return '';
    }
    if (this.tasks.length > 1) {
      this.remove(task);
      return '';
    }
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined) {
      return '无法关闭：安装窗口上下文不可用';
    }
    this.closing = true;
    try {
      // 不先修改页面条件渲染所依赖的 tasks；清理由 onDestroy 的 dispose 负责。
      await context.terminateSelf();
      return '';
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'terminateSelf failed: %{public}s', JSON.stringify(err));
      return `无法关闭安装窗口，请重试：${(err as Error).message ?? String(err)}`;
    } finally {
      this.closing = false;
    }
  }

  /** 从队列移除（安装中的不能移除）；返回是否已经没有任务 */
  remove(task: InstallTask): boolean {
    if (task.state === TaskState.INSTALLING) {
      return false;
    }
    if (task.hap !== undefined) {
      InstallService.cleanup(task.hap);
    }
    this.tasks = this.tasks.filter((item: InstallTask) => item.id !== task.id);
    if (this.selectedId === task.id) {
      this.selectedId = this.tasks.length > 0 ? this.tasks[this.tasks.length - 1].id : 0;
    }
    return this.tasks.length === 0;
  }

  /** 窗口关闭：清理所有工作目录，取消等待中的登录（只有当前持有者才清理） */
  dispose(owner: number): void {
    if (owner !== this.owner) {
      return;
    }
    if (this.login.active) {
      this.login.cancel();
    }
    this.tasks.forEach((task: InstallTask) => {
      if (task.hap !== undefined && task.state !== TaskState.INSTALLING) {
        InstallService.cleanup(task.hap);
      }
    });
    // 实例是进程级的：下次打开安装器从空队列开始
    this.tasks = [];
    this.selectedId = 0;
    this.context = undefined;
  }

  private async prepare(task: InstallTask): Promise<void> {
    if (this.context === undefined) {
      return;
    }
    try {
      task.hap = await InstallService.prepare(task.uri, this.context.cacheDir);
      task.state = TaskState.READY;
    } catch (err) {
      task.error = (err as Error).message ?? String(err);
      hilog.warn(DOMAIN, TAG, 'prepare failed: %{public}s', task.error);
      task.state = TaskState.FAILED;
      task.checks = [];
      return;
    }
    await this.recheck(task);
  }
}
