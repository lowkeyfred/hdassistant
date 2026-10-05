import { common, Want, wantConstant } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { ConnState, DeviceInfo, DeviceOverview } from '../model/Models';
import { ShellStore } from '../viewmodel/ShellStore';

/** 交给安装器的目标设备参数（空 = 本机） */
export const PARAM_TARGET: string = 'hda.target';
export const PARAM_TARGET_NAME: string = 'hda.targetName';
export const PARAM_TARGET_UDID: string = 'hda.udid';
export const PARAM_TARGET_API: string = 'hda.api';
/** 设备类型（phone / tablet / 2in1），.app 按它挑模块 */
export const PARAM_TARGET_TYPE: string = 'hda.deviceType';

/**
 * 选择 HAP / .app 后打开安装器窗口（与双击安装包同一套界面）。
 * 当前设备是已连接的远程设备时装到它上面，否则装到本机。
 */
export async function pickAndInstall(context: common.UIAbilityContext, store: ShellStore): Promise<void> {
  let uris: string[] = [];
  try {
    uris = await new picker.DocumentViewPicker(context).select({
      maxSelectNumber: 1,
      fileSuffixFilters: ['安装包|.hap,.app']
    });
  } catch (_) {
    return;
  }
  if (uris.length === 0) {
    return;
  }
  const want: Want = {
    bundleName: context.abilityInfo.bundleName,
    abilityName: 'InstallerAbility',
    uri: uris[0],
    flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
  };
  const device: DeviceInfo | undefined = store.currentDevice;
  const overview: DeviceOverview | undefined = store.currentOverview;
  if (device !== undefined && !device.id.startsWith('127.0.0.1:') && device.state === ConnState.CONNECTED) {
    want.parameters = {
      'hda.target': device.target,
      'hda.targetName': device.name,
      'hda.udid': overview?.udid ?? '',
      'hda.api': Number(overview?.apiVersion ?? '0') || 0,
      'hda.deviceType': deviceTypeOf(device.kind)
    };
  }
  try {
    await context.startAbility(want);
  } catch (err) {
    store.toast = `无法打开安装器：${(err as Error).message ?? String(err)}`;
  }
}

/** 按钮文案：装到哪里 */
export function installLabel(store: ShellStore): string {
  const device: DeviceInfo | undefined = store.currentDevice;
  return device !== undefined && !device.id.startsWith('127.0.0.1:') && device.state === ConnState.CONNECTED ?
    '安装 HAP 到此设备' : '安装 HAP 到本机';
}

/** DeviceKind → module.json 的 deviceTypes 取值 */
export function deviceTypeOf(kind: string): string {
  return kind === 'pc' ? '2in1' : kind;
}
