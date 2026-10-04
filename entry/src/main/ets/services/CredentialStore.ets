import { JsonFile } from '../common/JsonFile';

export interface SavedCredential {
  account: string;
  password: string;
  /** 已在此设备上完成过一次 DevEco 授权：之后的授权页自动确认 */
  authorized: boolean;
}

/**
 * 华为账号密码：永久存在沙箱 filesDir/account/credential.json（覆盖安装保留，卸载才清除）。
 * 不用 Asset：Asset 归属 appId（含签名证书），换签名覆盖安装后会读不到。
 */
export class CredentialStore {
  private static path: string = '';

  static init(filesDir: string): void {
    JsonFile.ensureDir(`${filesDir}/account`);
    CredentialStore.path = `${filesDir}/account/credential.json`;
  }

  static load(): SavedCredential | undefined {
    const saved: SavedCredential | undefined = JsonFile.read<SavedCredential>(CredentialStore.path);
    if (saved === undefined || typeof saved.account !== 'string' || saved.account.length === 0 ||
      typeof saved.password !== 'string' || saved.password.length === 0) {
      return undefined;
    }
    return saved;
  }

  static save(account: string, password: string): void {
    const previous: SavedCredential | undefined = CredentialStore.load();
    const value: SavedCredential = {
      account: account,
      password: password,
      authorized: previous !== undefined && previous.account === account && previous.authorized
    };
    JsonFile.write(CredentialStore.path, value);
  }

  static markAuthorized(): void {
    const saved: SavedCredential | undefined = CredentialStore.load();
    if (saved !== undefined && !saved.authorized) {
      saved.authorized = true;
      JsonFile.write(CredentialStore.path, saved);
    }
  }

  static clear(): void {
    JsonFile.remove(CredentialStore.path);
  }
}
