import { AppColor, FontSize, Spacing } from '../common/DesignTokens';
import { describePermission, PermissionInfo } from '../services/PermissionCatalog';

/** 一行权限：中文名称 + 用途 / 原始权限名；需要用户同意的标「敏感」，写进签名配置的标「受限」 */
@ComponentV2
export struct PermissionRow {
  @Param name: string = '';
  @Param restricted: boolean = false;

  build() {
    Row({ space: Spacing.sm }) {
      Column({ space: 2 }) {
        Text(this.info().title)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.info().desc.length > 0 ? `${this.info().desc} · ${this.shortName()}` : this.shortName())
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.info().userGrant) {
        Text('敏感')
          .fontSize(FontSize.caption)
          .fontColor(AppColor.warning)
      }
      if (this.restricted) {
        Text('受限')
          .fontSize(FontSize.caption)
          .fontColor(AppColor.accent)
      }
    }
    .width('100%')
    .padding({ top: Spacing.xs, bottom: Spacing.xs })
  }

  private info(): PermissionInfo {
    return describePermission(this.name);
  }

  private shortName(): string {
    return this.name.replace('ohos.permission.', '');
  }
}
