import { JsonFile } from '../common/JsonFile';
import { HdcService } from './HdcService';

export interface Screenshot {
  target: string;
  /** 本应用沙箱里的文件路径 */
  path: string;
  width: number;
  height: number;
  takenAt: number;
}

/**
 * 设备控制（经 hdc shell，shell 身份）：截图、重启、关机。
 * 截图先写到设备的 /data/local/tmp，再 file recv 回本应用沙箱（hdc 客户端在本进程，文件直接落到沙箱），最后删掉设备上的临时文件。
 */
export class DeviceControl {
  static async screenshot(target: string, cacheDir: string): Promise<Screenshot> {
    const hdc: HdcService = HdcService.getInstance();
    const stamp: number = Date.now();
    const remote: string = `/data/local/tmp/hda_shot_${stamp}.jpeg`;
    const output: string = await hdc.shell(target, `snapshot_display -f ${remote}`);
    if (!output.toLowerCase().includes('success')) {
      throw new Error(output.length > 0 ? output.split('\n')[0] : '截图失败');
    }
    const size: RegExpExecArray | null = /width:\s*(\d+),\s*height:\s*(\d+)/.exec(output);
    const dir: string = `${cacheDir}/shots`;
    JsonFile.ensureDir(dir);
    const local: string = `${dir}/${target.replace(/[^A-Za-z0-9]/g, '_')}_${stamp}.jpeg`;
    try {
      const recv: string = await hdc.recv(target, remote, local);
      if (!JsonFile.exists(local)) {
        throw new Error(recv.length > 0 ? recv.split('\n')[0] : '取回截图失败');
      }
    } finally {
      await hdc.shell(target, `rm -f ${remote}`);
    }
    return {
      target: target,
      path: local,
      width: size !== null ? Number(size[1]) : 0,
      height: size !== null ? Number(size[2]) : 0,
      takenAt: stamp
    };
  }

  static async reboot(target: string): Promise<void> {
    await HdcService.getInstance().shell(target, 'reboot');
  }

  static async shutdown(target: string): Promise<void> {
    await HdcService.getInstance().shell(target, 'reboot shutdown');
  }
}
