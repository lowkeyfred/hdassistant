import { hvigor, HvigorNode, HvigorPlugin } from '@ohos/hvigor';
import { appTasks, OhosHapContext, OhosPluginId, Target } from '@ohos/hvigor-ohos-plugin';
import * as fs from 'fs';
import * as path from 'path';

/**
 * 把命令行工具 hda 打成 hnp 注入未签名 HAP（hnp/arm64-v8a/hda.hnp）。
 * 需要先运行 scripts/build-hda-cli.sh 生成 build/hda-cli/hda-cli-hnp。
 */
function packHnpPlugin(): HvigorPlugin {
  return {
    pluginId: 'packHnpPlugin',
    async apply(currentNode: HvigorNode): Promise<void> {
      hvigor.nodesEvaluated(async () => {
        currentNode.subNodes((node: HvigorNode) => {
          const hapContext = node.getContext(OhosPluginId.OHOS_HAP_PLUGIN) as OhosHapContext;
          if (hapContext === undefined) {
            return;
          }
          const moduleName: string = hapContext.getModuleName();
          const projectRoot: string = path.resolve(node.getNodePath(), '..');
          hapContext.targets((target: Target) => {
            const targetName: string = target.getTargetName();
            const outputPath: string = target.getBuildTargetOutputPath();
            node.registerTask({
              name: `${targetName}@PackHnp`,
              run() {
                const { execFileSync } = require('child_process');
                const cli: string = path.join(projectRoot, 'build', 'hda-cli', 'hda-cli-hnp');
                if (!fs.existsSync(cli)) {
                  throw new Error(`找不到 ${cli}：请先运行 scripts/build-hda-cli.sh`);
                }
                const appJson: string = fs.readFileSync(path.join(projectRoot, 'AppScope', 'app.json5'), 'utf-8');
                const version: string = (/"versionName"\s*:\s*"([^"]+)"/.exec(appJson) ?? ['', '0.0.0'])[1];
                execFileSync('python3', [
                  path.join(projectRoot, 'scripts', 'pack-hnp.py'),
                  '--hap', path.join(outputPath, `${moduleName}-${targetName}-unsigned.hap`),
                  '--cli', cli,
                  '--script', path.join(projectRoot, 'scripts', 'hda'),
                  '--version', version
                ], { stdio: 'inherit' });
              },
              dependencies: [`${targetName}@PackageHap`],
              postDependencies: [`${targetName}@SignHap`]
            });
          });
        });
      });
    }
  };
}

export default {
  system: appTasks,
  plugins: [packHnpPlugin()]
};
