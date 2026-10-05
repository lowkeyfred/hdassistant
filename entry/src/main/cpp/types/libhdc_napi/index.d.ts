/**
 * libhdc_napi.so 的类型声明。
 *
 * 只声明新代码用到的接口。core* 系列来自 hda_core_napi.cpp（与 hda CLI 共用 Native/hda_core），
 * 全部返回 JSON 字符串、失败时 reject Error(message)。
 */
export interface ExecResult {
  code: number;
  stdout: string;
  stderr: string;
}

/** 直连 exec（pipe + fork + execve）：不经过 shell、不分配 PTY，应用沙箱里可用 */
export const execFileOnceAsync: (path: string, args: string[], timeoutMs: number) => Promise<ExecResult>;

export interface HdcClientResult {
  code: number;
  /** hdc 客户端的控制台输出（stdout + stderr） */
  output: string;
}

/**
 * 以 hdc 客户端身份对子进程里的 hdc server 执行一条命令（等价于 `hdc -t <connectKey> <command>`）。
 * 进程内串行执行（会重定向 stdout），capturePath 是可写的临时文件路径。
 */
export const hdcClientAsync: (command: string, connectKey: string, serverPort: number,
  capturePath: string) => Promise<HdcClientResult>;

// ---------------------------------------------------------------- 签名（hapsigntool_cpp）；code 0 为成功，失败信息在 stderr

export const signingGenerateKeystoreAsync: (alias: string, password: string, subject: string,
  p12Path: string) => Promise<ExecResult>;
export const signingGenerateCsrAsync: (p12Path: string, password: string, subject: string,
  csrPath: string) => Promise<ExecResult>;
export const signingImportCertificateAsync: (p12Path: string, password: string, certPath: string,
  outputP12Path: string) => Promise<ExecResult>;
export const signingSignAppAsync: (keyAlias: string, keyPwd: string, keystoreFile: string, keystorePwd: string,
  appCertFile: string, profileFile: string, inFile: string, outFile: string, signAlg: string, inForm: string,
  signCode: string, compatibleVersion: string) => Promise<ExecResult>;

// ---------------------------------------------------------------- hda_core

/**
 * → `{bundleName, versionName, versionCode, minApiVersion, targetApiVersion, mainElement, permissions, acl, label, icon,
 * foreground, background}`。acl 为需要写进 profile 的受限权限；iconDir 非空时解析应用名并把图标解出到该目录
 * （单层图标在 icon，分层图标在 foreground / background，取不到为空串）。
 */
export const coreHapMetaAsync: (hapPath: string, iconDir: string) => Promise<string>;

/**
 * .app（多模块安装包）：把各模块（HAP / 应用内 HSP）解到 outDir，entry 在前。
 * 返回 JSON：{isApp, modules: [{name, moduleType, path, deviceTypes}]}；不是 .app 时 isApp=false。
 */
export const coreAppModulesAsync: (path: string, outDir: string) => Promise<string>;

/**
 * .app：把签名后的模块（modules，entry 在前）与原始 pack.info / pac.json 回包成 outPath。
 * bm 安装 .app 还要校验 APP 包签名，调用方随后要用同一份材料对 outPath 再签一次。
 * 成功返回 "ok"，失败抛错。
 */
export const corePackAppAsync: (sourceApp: string, modules: string[], outPath: string) => Promise<string>;

/**
 * DevEco 浏览器登录：本地监听回调端口，拿到登录链接后调用 onUrl（由调用方打开浏览器），
 * 完成后 → `{userId, nickName, teamId, accessToken, jwtToken}`。同一时间只能有一个登录。
 */
export const coreLoginAsync: (port: number, timeoutMs: number, onUrl: (url: string) => void) => Promise<string>;
export const coreCancelLogin: () => void;

/** 用保存的 JWT 重新换取 accessToken → session */
export const coreRefreshSessionAsync: (jwt: string) => Promise<string>;

/**
 * AGC 签名接口。op / args → 结果：
 * - listDevices `{}` → `[{id, deviceName, udid}]`
 * - addDevice `{udid, deviceName, deviceType}` → `{}`
 * - addCert `{certName, csrPem, certType}` → `{id, certName, certObjectId}`
 * - deleteCert `{certId}` → `{}`
 * - createProvision `{provisionName, certId, deviceIds, packageName, acl}` → `{provisionFileUrl}`
 * - download `{sourceUrl, outPath}` → `{}`
 */
export const coreAgcAsync: (sessionJson: string, op: string, argsJson: string) => Promise<string>;
