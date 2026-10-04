import { WindowEnv } from '../common/WindowEnv';
import { WindowImmersive } from '../common/WindowImmersive';

/** 安装器一体化标题栏高度（vp），合法区间 [37, 112] */
export const INSTALLER_BAR_VP: number = 48;

/** 安装器窗口自己的环境状态与沉浸式控制（与主窗口的互不覆盖） */
export const installerEnv: WindowEnv = new WindowEnv();
export const installerImmersive: WindowImmersive = new WindowImmersive(installerEnv, INSTALLER_BAR_VP);
