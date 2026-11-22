import {
  ExecResult,
  signingGenerateCsrAsync,
  signingGenerateKeystoreAsync,
  signingImportCertificateAsync,
  signingSignAppAsync
} from 'libhdc_napi.so';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { JsonFile } from '../common/JsonFile';
import { AccountService, DevEcoSession } from './AccountService';

/** 签名密钥在 p12 里的别名（终端 CLI 用应用的签名材料时也要用它） */
export const KEY_ALIAS: string = 'hda';
const SUBJECT: string = 'C=CN,O=HDA,OU=Debug,CN=Harmony Debug Assistant';
/** AGC 设备类型：DevEco 对鸿蒙设备（手机、平板、PC）统一用 4 */
const DEVICE_TYPE_HARMONY: number = 4;
/** AGC 调试证书类型 */
const CERT_TYPE_DEBUG: number = 1;

/** 账号级：一个密钥 + 一张调试证书，所有应用共用（AGC 调试证书数量有限） */
interface CertRecord {
  certId: string;
  certName: string;
  password: string;
  createdAt: number;
}

/** 应用级：profile 绑定包名 + 设备 + ACL 权限 */
interface ProfileRecord {
  bundleName: string;
  udid: string;
  acl: string[];
  certId: string;
  createdAt: number;
}

interface AgcDevice {
  id: string;
  deviceName: string;
  udid: string;
}

interface AgcCert {
  id: string;
  certName: string;
  certObjectId: string;
}

interface ProvisionResult {
  provisionFileUrl: string;
}

/** Profile（p7b）里内嵌的 JSON 中用到的字段 */
/** 键名里的 '-' 在解析前换成 '_'（ArkTS 不支持按字符串下标取字段） */
interface ProfileValidity {
  not_before?: number;
  not_after?: number;
}

interface ProfileBundleInfo {
  bundle_name?: string;
}

interface ProfileDebugInfo {
  device_ids?: string[];
}

interface ProfileAcls {
  allowed_acls?: string[];
}

interface ProfileContent {
  validity?: ProfileValidity;
  bundle_info?: ProfileBundleInfo;
  debug_info?: ProfileDebugInfo;
  acls?: ProfileAcls;
}

/** 已有签名材料对某次安装是否可用（预检与签名共用一套判断） */
export interface MaterialStatus {
  hasCert: boolean;
  certCreatedAt: number;
  /** 可直接复用 profile */
  profileReusable: boolean;
  /** 不能复用的原因；可复用时为空 */
  profileReason: string;
  /** profile 到期时间（毫秒），没有为 0 */
  profileExpiresAt: number;
}

/** 云端（AGC）证书 */
export interface CloudCert {
  id: string;
  certName: string;
  /** 1 调试，2 发布 */
  certType: number;
  createTime: number;
  expireTime: number;
}

/** 云端登记的设备（调试 profile 只能装到这些设备上） */
export interface CloudDevice {
  id: string;
  deviceName: string;
  udid: string;
}

export interface CertSummary {
  certId: string;
  certName: string;
  createdAt: number;
  /** 本地密钥与证书文件都在 */
  usable: boolean;
}

export interface ProfileSummary {
  bundleName: string;
  createdAt: number;
  expiresAt: number;
  deviceCount: number;
  aclCount: number;
  /** 申请时用的证书仍是当前证书 */
  certMatches: boolean;
}


export interface TargetDevice {
  udid: string;
  name: string;
}

/** 签名一个 HAP 需要的全部材料 */
export interface SigningMaterial {
  keystore: string;
  password: string;
  cert: string;
  profile: string;
}

/**
 * 签名材料（永久存在沙箱 filesDir/signing/<userId>/，覆盖安装保留）：
 * - 有则复用；应用申请的 ACL 权限或目标设备变化时视为没有，重新申请 profile；
 * - 证书在云端被删（申请 profile 失败）时重建证书再试一次。
 */
export class SigningService {
  /** 仅依据本地 Profile 有效期、包名、设备及 ACL，不触发登录或云端校验。 */
  static cachedMaterial(filesDir: string, bundleName: string, acl: string[], udid: string): SigningMaterial | undefined {
    const session: DevEcoSession | undefined = AccountService.getInstance().current;
    if (session === undefined || !SigningService.status(filesDir, session.userId, bundleName, acl, udid).profileReusable) {
      return undefined;
    }
    const dir: string = `${filesDir}/signing/${session.userId}`;
    const cert: CertRecord | undefined = JsonFile.read<CertRecord>(`${dir}/cert.json`);
    if (cert === undefined) {
      return undefined;
    }
    return { keystore: `${dir}/key.p12`, password: cert.password, cert: `${dir}/cert.cer`,
      profile: `${dir}/profiles/${bundleName}.p7b` };
  }

  static async ensureMaterial(filesDir: string, session: DevEcoSession, bundleName: string, acl: string[],
    device: TargetDevice, log: (line: string) => void): Promise<SigningMaterial> {
    const dir: string = `${filesDir}/signing/${session.userId}`;
    JsonFile.ensureDir(`${dir}/profiles`);
    let cert: CertRecord = await SigningService.ensureCert(dir, session, false, log);
    const material: SigningMaterial = {
      keystore: `${dir}/key.p12`,
      password: cert.password,
      cert: `${dir}/cert.cer`,
      profile: `${dir}/profiles/${bundleName}.p7b`
    };
    const recordPath: string = `${dir}/profiles/${bundleName}.json`;
    const wantAcl: string[] = acl.slice().sort();
    const status: MaterialStatus = SigningService.status(filesDir, session.userId, bundleName, wantAcl, device.udid);
    if (status.profileReusable) {
      log(`复用已有的签名配置（有效期至 ${SigningService.formatDate(status.profileExpiresAt)}）`);
      return material;
    }
    log(`重新申请签名配置：${status.profileReason}`);

    const deviceIds: string[] = await SigningService.ensureDevice(session, device, log);
    log('申请调试 Profile');
    let url: string;
    try {
      url = await SigningService.createProvision(session, cert, deviceIds, bundleName, wantAcl);
    } catch (err) {
      log(`申请失败（${(err as Error).message}），重建调试证书后重试`);
      cert = await SigningService.ensureCert(dir, session, true, log);
      material.password = cert.password;
      url = await SigningService.createProvision(session, cert, deviceIds, bundleName, wantAcl);
    }
    await AccountService.agc<Object>(session, 'download', { sourceUrl: url, outPath: material.profile });
    const record: ProfileRecord = {
      bundleName: bundleName,
      udid: device.udid,
      acl: wantAcl,
      certId: cert.certId,
      createdAt: Date.now()
    };
    JsonFile.write(recordPath, record);
    return material;
  }

  /** 不联网：只看本地材料 */
  static status(filesDir: string, userId: string, bundleName: string, acl: string[], udid: string): MaterialStatus {
    const dir: string = `${filesDir}/signing/${userId}`;
    const cert: CertRecord | undefined = JsonFile.read<CertRecord>(`${dir}/cert.json`);
    const hasCert: boolean = cert !== undefined && JsonFile.exists(`${dir}/key.p12`) && JsonFile.exists(`${dir}/cert.cer`);
    const result: MaterialStatus = {
      hasCert: hasCert,
      certCreatedAt: cert?.createdAt ?? 0,
      profileReusable: false,
      profileReason: '',
      profileExpiresAt: 0
    };
    const record: ProfileRecord | undefined = JsonFile.read<ProfileRecord>(`${dir}/profiles/${bundleName}.json`);
    const content: ProfileContent | undefined = SigningService.readProfile(`${dir}/profiles/${bundleName}.p7b`);
    if (!hasCert) {
      result.profileReason = '还没有调试证书';
    } else if (record === undefined || content === undefined) {
      result.profileReason = '这个应用还没有签名配置';
    } else {
      result.profileExpiresAt = (content.validity?.not_after ?? 0) * 1000;
      const allowed: string[] = content.acls?.allowed_acls ?? [];
      const devices: string[] = (content.debug_info?.device_ids ?? []).map((id: string) => id.toLowerCase());
      if (record.certId !== cert?.certId) {
        result.profileReason = '调试证书已更换';
      } else if (content.bundle_info?.bundle_name !== bundleName) {
        result.profileReason = '包名不一致';
      } else if (!devices.includes(udid.toLowerCase())) {
        result.profileReason = '未包含当前设备';
      } else if (acl.some((perm: string) => !allowed.includes(perm))) {
        result.profileReason = '应用申请的受限权限有变化';
      } else if ((content.validity?.not_before ?? 0) * 1000 > Date.now()) {
        result.profileReason = '尚未生效';
      } else if (result.profileExpiresAt <= Date.now()) {
        result.profileReason = '已过期';
      } else {
        result.profileReusable = true;
      }
    }
    return result;
  }

  // ---- 签名管理页 ----

  static certInfo(filesDir: string, userId: string): CertSummary | undefined {
    const dir: string = `${filesDir}/signing/${userId}`;
    const cert: CertRecord | undefined = JsonFile.read<CertRecord>(`${dir}/cert.json`);
    if (cert === undefined) {
      return undefined;
    }
    return {
      certId: cert.certId,
      certName: cert.certName,
      createdAt: cert.createdAt,
      usable: JsonFile.exists(`${dir}/key.p12`) && JsonFile.exists(`${dir}/cert.cer`)
    };
  }

  static listProfiles(filesDir: string, userId: string): ProfileSummary[] {
    const dir: string = `${filesDir}/signing/${userId}/profiles`;
    const cert: CertRecord | undefined = JsonFile.read<CertRecord>(`${filesDir}/signing/${userId}/cert.json`);
    const result: ProfileSummary[] = [];
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir).filter((name: string) => name.endsWith('.json'));
    } catch (_) {
      return result;
    }
    for (const name of names) {
      const bundleName: string = name.substring(0, name.length - '.json'.length);
      const record: ProfileRecord | undefined = JsonFile.read<ProfileRecord>(`${dir}/${name}`);
      const content: ProfileContent | undefined = SigningService.readProfile(`${dir}/${bundleName}.p7b`);
      if (record === undefined) {
        continue;
      }
      result.push({
        bundleName: bundleName,
        createdAt: record.createdAt,
        expiresAt: (content?.validity?.not_after ?? 0) * 1000,
        deviceCount: content?.debug_info?.device_ids?.length ?? 0,
        aclCount: content?.acls?.allowed_acls?.length ?? record.acl.length,
        certMatches: cert !== undefined && record.certId === cert.certId
      });
    }
    result.sort((a: ProfileSummary, b: ProfileSummary) => a.bundleName.localeCompare(b.bundleName));
    return result;
  }

  /** 只删本地文件：下次安装这个应用时自动重新申请 */
  static deleteProfile(filesDir: string, userId: string, bundleName: string): void {
    const dir: string = `${filesDir}/signing/${userId}/profiles`;
    JsonFile.remove(`${dir}/${bundleName}.json`);
    JsonFile.remove(`${dir}/${bundleName}.p7b`);
  }

  // ---- 云端签名管理 ----

  static async listCloudCerts(session: DevEcoSession): Promise<CloudCert[]> {
    const certs: CloudCert[] = await AccountService.agc<CloudCert[]>(session, 'listCerts', {});
    return certs.sort((a: CloudCert, b: CloudCert) => b.createTime - a.createTime);
  }

  static async listCloudDevices(session: DevEcoSession): Promise<CloudDevice[]> {
    return AccountService.agc<CloudDevice[]>(session, 'listDevices', {});
  }

  /**
   * 删除云端证书（调试证书有数量上限，中断的安装可能留下临时证书）。
   * 删的是本机正在用的那张时，本地密钥、证书和所有签名配置一起清掉，下次安装自动重新申请。
   */
  static async deleteCloudCert(filesDir: string, session: DevEcoSession, certId: string): Promise<void> {
    await AccountService.agc<Object>(session, 'deleteCert', { certId: certId });
    const dir: string = `${filesDir}/signing/${session.userId}`;
    const local: CertRecord | undefined = JsonFile.read<CertRecord>(`${dir}/cert.json`);
    if (local !== undefined && local.certId === certId) {
      JsonFile.remove(`${dir}/cert.json`);
      JsonFile.remove(`${dir}/key.p12`);
      JsonFile.remove(`${dir}/cert.cer`);
      SigningService.listProfiles(filesDir, session.userId).forEach((profile: ProfileSummary) => {
        SigningService.deleteProfile(filesDir, session.userId, profile.bundleName);
      });
    }
  }

  /** 重新申请调试证书（删除云端旧证书）；所有应用的签名配置随之失效，安装时自动重新申请 */
  static async renewCert(filesDir: string, session: DevEcoSession, log: (line: string) => void): Promise<void> {
    const dir: string = `${filesDir}/signing/${session.userId}`;
    JsonFile.ensureDir(`${dir}/profiles`);
    await SigningService.ensureCert(dir, session, true, log);
  }

  static formatDate(ms: number): string {
    if (ms <= 0) {
      return '—';
    }
    const date: Date = new Date(ms);
    return `${date.getFullYear()}-${date.getMonth() + 1}-${date.getDate()}`;
  }

  /** p7b 的内容是一段 JSON：从第一个 '{' 起按括号配对截出来 */
  private static readProfile(path: string): ProfileContent | undefined {
    try {
      if (!JsonFile.exists(path)) {
        return undefined;
      }
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const size: number = fs.statSync(file.fd).size;
      const buffer: ArrayBuffer = new ArrayBuffer(size);
      fs.readSync(file.fd, buffer);
      fs.closeSync(file);
      const bytes: Uint8Array = new Uint8Array(buffer);
      const start: number = bytes.indexOf(0x7b);
      if (start < 0) {
        return undefined;
      }
      let depth: number = 0;
      let inString: boolean = false;
      let end: number = -1;
      for (let i = start; i < bytes.length && end < 0; i++) {
        const c: number = bytes[i];
        if (inString) {
          if (c === 0x5c) {
            i++;
          } else if (c === 0x22) {
            inString = false;
          }
        } else if (c === 0x22) {
          inString = true;
        } else if (c === 0x7b) {
          depth++;
        } else if (c === 0x7d && --depth === 0) {
          end = i;
        }
      }
      if (end < 0) {
        return undefined;
      }
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes.subarray(start, end + 1));
      const normalized: string = text.replace(/"(not-before|not-after|bundle-info|bundle-name|debug-info|device-ids|allowed-acls)"\s*:/g,
        (_match: string, key: string) => `"${key.replace(/-/g, '_')}":`);
      return JSON.parse(normalized) as ProfileContent;
    } catch (_) {
      return undefined;
    }
  }

  static async sign(material: SigningMaterial, input: string, output: string): Promise<void> {
    SigningService.check(await signingSignAppAsync(KEY_ALIAS, material.password, material.keystore,
      material.password, material.cert, material.profile, input, output, 'SHA256withECDSA', 'zip', '1', '9'), '签名');
  }

  private static async ensureCert(dir: string, session: DevEcoSession, renew: boolean,
    log: (line: string) => void): Promise<CertRecord> {
    const recordPath: string = `${dir}/cert.json`;
    const keystore: string = `${dir}/key.p12`;
    const certPath: string = `${dir}/cert.cer`;
    const saved: CertRecord | undefined = JsonFile.read<CertRecord>(recordPath);
    if (!renew && saved !== undefined && JsonFile.exists(keystore) && JsonFile.exists(certPath)) {
      return saved;
    }
    if (saved !== undefined) {
      try {
        await AccountService.agc<Object>(session, 'deleteCert', { certId: saved.certId });
      } catch (_) {
        // 云端已不存在
      }
    }
    log('生成密钥并申请调试证书');
    const password: string = SigningService.randomPassword();
    const csrPath: string = `${dir}/cert.csr`;
    JsonFile.remove(keystore);
    SigningService.check(await signingGenerateKeystoreAsync(KEY_ALIAS, password, SUBJECT, keystore), '生成密钥');
    SigningService.check(await signingGenerateCsrAsync(keystore, password, SUBJECT, csrPath), '生成 CSR');
    const csrPem: string = fs.readTextSync(csrPath);
    const cert: AgcCert = await AccountService.agc<AgcCert>(session, 'addCert', {
      certName: `hda_${Date.now()}`,
      csrPem: csrPem,
      certType: CERT_TYPE_DEBUG
    });
    await AccountService.agc<Object>(session, 'download', { sourceUrl: cert.certObjectId, outPath: certPath });
    SigningService.check(await signingImportCertificateAsync(keystore, password, certPath, keystore), '导入证书');
    JsonFile.remove(csrPath);
    const record: CertRecord = {
      certId: cert.id,
      certName: cert.certName,
      password: password,
      createdAt: Date.now()
    };
    JsonFile.write(recordPath, record);
    return record;
  }

  /**
   * 确保目标设备已注册，返回写进 profile 的设备 id：账号下的全部设备（含目标）。
   * 一个应用的 profile 覆盖所有设备，在电脑、平板、手机间来回安装都不用重新申请。
   */
  private static async ensureDevice(session: DevEcoSession, device: TargetDevice,
    log: (line: string) => void): Promise<string[]> {
    const list = async (): Promise<AgcDevice[]> => AccountService.agc<AgcDevice[]>(session, 'listDevices', {});
    const has = (devices: AgcDevice[]): boolean =>
      devices.some((item: AgcDevice) => item.udid.toLowerCase() === device.udid.toLowerCase());
    let devices: AgcDevice[] = await list();
    if (!has(devices)) {
      log(`注册设备 ${device.name}`);
      await AccountService.agc<Object>(session, 'addDevice', {
        udid: device.udid,
        deviceName: device.name,
        deviceType: DEVICE_TYPE_HARMONY
      });
      devices = await list();
      if (!has(devices)) {
        throw new Error('设备注册成功，但设备列表中找不到它');
      }
    }
    return devices.map((item: AgcDevice) => item.id);
  }

  private static async createProvision(session: DevEcoSession, cert: CertRecord, deviceIds: string[],
    bundleName: string, acl: string[]): Promise<string> {
    const result: ProvisionResult = await AccountService.agc<ProvisionResult>(session, 'createProvision', {
      provisionName: `hda_${bundleName.replace(/\./g, '_')}_${Date.now()}`,
      certId: cert.certId,
      deviceIds: deviceIds,
      packageName: bundleName,
      acl: acl
    });
    return result.provisionFileUrl;
  }

  private static check(result: ExecResult, what: string): void {
    if (result.code !== 0) {
      const detail: string = `${result.stderr ?? ''}\n${result.stdout ?? ''}`.trim();
      throw new Error(`${what}失败：${detail.length > 0 ? detail : `code ${result.code}`}`);
    }
  }

  private static randomPassword(): string {
    const bytes: Uint8Array = cryptoFramework.createRandom().generateRandomSync(16).data;
    return Array.from(bytes).map((b: number) => b.toString(16).padStart(2, '0')).join('');
  }
}
