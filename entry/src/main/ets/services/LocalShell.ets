import { execFileOnceAsync, ExecResult } from 'libhdc_napi.so';

/** 系统工具的绝对路径：应用里不经过 shell，PATH 不可靠 */
const BM: string = '/system/bin/bm';
const AA: string = '/system/bin/aa';

export interface ShellResult {
  code: number;
  /** stdout + stderr 合并，bm/aa 的错误信息有时写在 stdout */
  output: string;
}

/**
 * 本机命令执行（直连 exec）。
 *
 * - bm 需要 ALLOW_USE_BM + CUSTOM_SANDBOX，涉及文件路径时路径必须在用户目录（系统服务看不到沙箱）。
 * - aa 只有 start 可用；force-stop / dump 会被拒绝且**无输出、退出码 0**，调用方必须回查效果。
 */
export class LocalShell {
  /** 每次连接重新读取，避免无线调试重启后沿用旧端口。 */
  static async localDebugTarget(): Promise<string> {
    const result: ExecResult = await execFileOnceAsync('/system/bin/param', ['get', 'persist.hdc.port'], 5000);
    const portText: string = (result.stdout ?? '').trim();
    const port: number = Number(portText);
    if (result.code !== 0 || !/^\d{1,5}$/.test(portText) || port < 1 || port > 65535) {
      throw new Error('未读取到本机调试端口：请先开启开发者模式和无线调试，然后重试；连接时请确认信任');
    }
    return `127.0.0.1:${port}`;
  }

  static async bm(args: string[], timeoutMs: number = 30000): Promise<ShellResult> {
    return LocalShell.run(BM, args, timeoutMs);
  }

  static async aa(args: string[], timeoutMs: number = 15000): Promise<ShellResult> {
    return LocalShell.run(AA, args, timeoutMs);
  }

  private static async run(path: string, args: string[], timeoutMs: number): Promise<ShellResult> {
    try {
      const result: ExecResult = await execFileOnceAsync(path, args, timeoutMs);
      const output: string = `${result.stdout ?? ''}\n${result.stderr ?? ''}`.trim();
      return { code: result.code, output: output };
    } catch (err) {
      return { code: -1, output: `exec ${path} failed: ${JSON.stringify(err)}` };
    }
  }
}
