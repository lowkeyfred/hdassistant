import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AccountService, LoginPresenter } from './AccountService';
import { CredentialStore, SavedCredential } from './CredentialStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'LoginController';
const TICK_MS: number = 800;
/** 页面这么久没有进展就交给用户 */
const STALL_MS: number = 20000;
/** 同一个密码页最多自动提交几次（密码错误时页面不会跳走） */
const MAX_FILLS: number = 2;

export enum LoginPhase {
  /** 后台自动登录：网页不可见 */
  AUTO = 'auto',
  /** 需要账号密码：显示 ArkUI 表单 */
  FORM = 'form',
  /** 需要用户在网页里操作（首次验证、授权、异常） */
  WEB = 'web'
}

interface PageProbe {
  kind: string;
  url: string;
}

/** 到达回调页后多久还没拿到令牌就提示重试 */
const CALLBACK_TIMEOUT_MS: number = 15000;

/** 识别当前页面：callback / password / verify / authorize / loading / other */
const PROBE_SCRIPT: string = `(function() {
  var visible = function(el) {
    var s = window.getComputedStyle(el); var r = el.getBoundingClientRect();
    return s.display !== 'none' && s.visibility !== 'hidden' && r.width > 0 && r.height > 0;
  };
  var url = location.href || '';
  var text = (document.body ? document.body.innerText : '').toLowerCase();
  var kind = 'other';
  if (/^https?:\\/\\/(localhost|127\\.0\\.0\\.1)[:/]/.test(url)) {
    kind = 'callback';
  } else if (document.readyState !== 'complete') {
    kind = 'loading';
  } else if (Array.prototype.some.call(document.querySelectorAll('input[type="password"]'), visible)) {
    kind = 'password';
  } else if (text.indexOf('验证码') >= 0 || text.indexOf('短信') >= 0 || text.indexOf('verification code') >= 0) {
    kind = 'verify';
  } else if (url.indexOf('/console/DevEcoIDE/apply') >= 0 || text.indexOf('授权') >= 0) {
    kind = 'authorize';
  }
  return JSON.stringify({ kind: kind, url: url });
})()`;

/** 填写账号密码并点击登录（华为账号页面是 Vue 应用：必须走原生 setter + input 事件） */
function fillScript(account: string, password: string): string {
  return `(function() {
  var account = ${JSON.stringify(account)}; var password = ${JSON.stringify(password)};
  var visible = function(el) {
    var s = window.getComputedStyle(el); var r = el.getBoundingClientRect();
    return s.display !== 'none' && s.visibility !== 'hidden' && r.width > 0 && r.height > 0;
  };
  var inputs = Array.prototype.filter.call(document.querySelectorAll('input'), visible);
  var pwd = inputs.filter(function(i) { return (i.type || '').toLowerCase() === 'password'; })[0];
  var acc = inputs.filter(function(i) {
    var t = (i.type || 'text').toLowerCase();
    return i !== pwd && (t === 'text' || t === 'email' || t === 'tel' || t === 'number');
  })[0];
  if (!pwd || !acc) { return 'fields-missing'; }
  var set = function(el, v) {
    el.focus();
    var d = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value');
    if (d && d.set) { d.set.call(el, v); } else { el.value = v; }
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
    el.dispatchEvent(new Event('blur', { bubbles: true }));
  };
  set(acc, account); set(pwd, password);
  var disabled = function(el) {
    return el.disabled || el.getAttribute('aria-disabled') === 'true' || /disabled/.test(el.className || '');
  };
  var find = function() {
    var nodes = Array.prototype.filter.call(document.querySelectorAll(
      '[ht="click_pwdlogin_submitLogin"],.hwid-login-btn,button,[role="button"],input[type="submit"]'), visible);
    return nodes.filter(function(n) {
      var t = (n.innerText || n.value || '').replace(/\\s+/g, '');
      return n.getAttribute('ht') === 'click_pwdlogin_submitLogin' || /hwid-login-btn/.test(n.className || '') ||
        t === '登录' || t.toLowerCase() === 'login' || t.toLowerCase() === 'signin';
    })[0];
  };
  var click = function(attempt) {
    var b = find();
    if (b && !disabled(b)) { b.click(); return; }
    if (attempt < 10) { setTimeout(function() { click(attempt + 1); }, 200); }
  };
  setTimeout(function() { click(0); }, 300);
  return 'filled';
})()`;
}

/** DevEco 授权页：点「允许 / 同意 / 授权」 */
const AUTHORIZE_SCRIPT: string = `(function() {
  var visible = function(el) {
    var s = window.getComputedStyle(el); var r = el.getBoundingClientRect();
    return s.display !== 'none' && s.visibility !== 'hidden' && r.width > 0 && r.height > 0;
  };
  var nodes = Array.prototype.filter.call(document.querySelectorAll('button,[role="button"],a,input[type="button"]'), visible);
  var b = nodes.filter(function(n) {
    var t = (n.innerText || n.value || '').replace(/\\s+/g, '').toLowerCase();
    return t === '允许' || t === '同意' || t === '授权' || t === '同意并授权' || t === 'allow' || t === 'authorize';
  })[0];
  if (!b) { return 'none'; }
  b.click();
  return 'clicked';
})()`;

/**
 * 应用内 DevEco 登录（每个窗口一个）：网页先在后台跑，能自动走完就不打扰用户。
 *
 * - 有保存的账号密码：自动填写并提交；DevEco 授权页在此设备授权过一次后自动确认；
 * - 首次在此设备登录要短信 / 设备验证，或页面停住：把网页交给用户；
 * - 登录成功后保存 Cookie，华为账号会记住这台设备，之后通常不再需要验证。
 */
@ObservedV2
export class LoginController implements LoginPresenter {
  @Trace active: boolean = false;
  @Trace phase: LoginPhase = LoginPhase.AUTO;
  @Trace status: string = '';
  @Trace url: string = '';
  @Trace account: string = '';
  @Trace password: string = '';
  @Trace remember: boolean = true;
  /** 每次登录换一个控制器，避免复用上次已销毁的网页 */
  @Trace controller: webview.WebviewController = new webview.WebviewController();

  private timer: number = -1;
  private credential: SavedCredential | undefined = undefined;
  private fills: number = 0;
  private lastKind: string = '';
  private lastChangeAt: number = 0;
  private authorizeClicked: boolean = false;
  private probing: boolean = false;

  // ---- LoginPresenter（AccountService 调用）----

  begin(url: string): void {
    this.credential = CredentialStore.load();
    this.account = this.credential?.account ?? '';
    this.password = this.credential?.password ?? '';
    this.controller = new webview.WebviewController();
    this.url = url;
    this.fills = 0;
    this.lastKind = '';
    this.lastChangeAt = Date.now();
    this.authorizeClicked = false;
    this.phase = LoginPhase.AUTO;
    this.status = '正在登录华为开发者账号…';
    this.active = true;
    this.stopTimer();
    this.timer = setInterval(() => {
      void this.tick();
    }, TICK_MS);
  }

  end(success: boolean): void {
    this.stopTimer();
    if (success) {
      CredentialStore.markAuthorized();
      // 持久化 Cookie：华为账号据此记住这台设备
      webview.WebCookieManager.saveCookieAsync().catch(() => {});
    }
    this.active = false;
    this.url = '';
  }

  // ---- 界面操作 ----

  /** ArkUI 表单提交：保存（可选）后回到自动模式继续填写 */
  submitForm(): void {
    const account: string = this.account.trim();
    if (account.length === 0 || this.password.length === 0) {
      this.status = '请输入账号和密码';
      return;
    }
    if (this.remember) {
      try {
        CredentialStore.save(account, this.password);
      } catch (_) {
        // 保存失败不影响本次登录
      }
    }
    this.credential = { account: account, password: this.password, authorized: this.credential?.authorized ?? false };
    this.fills = 0;
    this.lastKind = '';
    this.phase = LoginPhase.AUTO;
    this.status = '正在登录…';
  }

  showWeb(): void {
    this.phase = LoginPhase.WEB;
    this.status = '请在网页中完成登录';
  }

  cancel(): void {
    AccountService.getInstance().cancelLogin();
  }

  // ---- 自动推进 ----

  private async tick(): Promise<void> {
    if (!this.active || this.probing || this.url.length === 0) {
      return;
    }
    this.probing = true;
    try {
      const probe: PageProbe | undefined = await this.probe();
      if (probe !== undefined) {
        await this.advance(probe);
      }
    } finally {
      this.probing = false;
    }
  }

  private async probe(): Promise<PageProbe | undefined> {
    try {
      const raw: string = await this.controller.runJavaScript(PROBE_SCRIPT);
      // runJavaScript 返回 JSON 编码后的结果：字符串会多一层引号
      const text: string = raw.startsWith('"') ? JSON.parse(raw) as string : raw;
      return JSON.parse(text) as PageProbe;
    } catch (_) {
      return undefined;  // 网页还没挂上 / 正在跳转
    }
  }

  private async advance(probe: PageProbe): Promise<void> {
    const key: string = `${probe.kind}|${probe.url.split('?')[0]}`;
    if (key !== this.lastKind) {
      hilog.info(DOMAIN, TAG, 'page %{public}s', probe.kind);
      this.lastKind = key;
      this.lastChangeAt = Date.now();
    }
    // 回调页（127.0.0.1）是空白页：不论是否交给了用户，都换成「正在获取令牌」，令牌到手后面板自动关闭
    if (probe.kind === 'callback') {
      this.phase = LoginPhase.AUTO;
      this.status = Date.now() - this.lastChangeAt > CALLBACK_TIMEOUT_MS ?
        '没有收到登录结果，请取消后重新登录' : '登录成功，正在获取令牌…';
      return;
    }
    if (this.phase !== LoginPhase.AUTO) {
      return;  // 交给用户的阶段不再自动操作
    }
    switch (probe.kind) {
      case 'password':
        if (this.credential === undefined) {
          this.phase = LoginPhase.FORM;
          this.status = '输入华为账号和密码（仅保存在本机）';
        } else if (this.fills < MAX_FILLS) {
          this.fills++;
          this.status = '正在填写账号密码…';
          await this.run(fillScript(this.credential.account, this.credential.password));
        } else if (Date.now() - this.lastChangeAt > 4000) {
          this.phase = LoginPhase.WEB;
          this.status = '自动登录未成功（账号或密码可能有误），请在网页中登录';
        }
        return;
      case 'verify':
        this.phase = LoginPhase.WEB;
        this.status = '首次在此设备登录需要验证，完成后会记住这台设备';
        return;
      case 'authorize':
        if (this.credential?.authorized === true && !this.authorizeClicked) {
          this.authorizeClicked = true;
          this.status = '正在确认授权…';
          await this.run(AUTHORIZE_SCRIPT);
        } else if (this.credential?.authorized !== true) {
          this.phase = LoginPhase.WEB;
          this.status = '请在网页中确认授权（只需一次）';
        }
        return;
      default:
        if (Date.now() - this.lastChangeAt > STALL_MS) {
          this.phase = LoginPhase.WEB;
          this.status = '请在网页中继续';
        }
    }
  }

  private async run(script: string): Promise<void> {
    try {
      await this.controller.runJavaScript(script);
    } catch (_) {
      // 页面跳转中，下一轮再试
    }
  }

  private stopTimer(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }
}
