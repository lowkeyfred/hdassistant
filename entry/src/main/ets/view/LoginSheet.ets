import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { LoginController, LoginPhase } from '../services/LoginController';

/**
 * 登录面板的半模态参数：电脑上用居中面板（设计规范：底部面板是手机形态）；
 * 华为账号网页按桌面宽度排版，面板给足 800vp，避免页面需要横向滚动。
 */
export function loginSheetOptions(login: LoginController): SheetOptions {
  return {
    preferType: SheetType.CENTER,
    width: 800,
    height: 680,
    title: { title: '登录华为开发者账号' },
    shouldDismiss: () => {
      login.cancel();
    }
  };
}

/**
 * 登录面板内容（放在 bindSheet 里）。网页始终挂在树上（自动模式下透明、不接收点击），
 * 这样后台自动登录和用户手动操作用的是同一个页面，不会中途重载。
 */
@ComponentV2
export struct LoginSheet {
  @Param @Require login: LoginController;

  build() {
    Column({ space: Spacing.md }) {
      // 状态行
      Row({ space: Spacing.sm }) {
        if (this.login.phase === LoginPhase.AUTO) {
          LoadingProgress()
            .width(IconSize.sm)
            .height(IconSize.sm)
        }
        Text(this.login.status)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
          .layoutWeight(1)
      }
      .width('100%')

      Stack() {
        if (this.login.url.length > 0) {
          Web({ src: this.login.url, controller: this.login.controller })
            .width('100%')
            .height('100%')
            .javaScriptAccess(true)
            .domStorageAccess(true)
            // 宽页面缩放到视口宽度：授权页的按钮不用横向滚动才能点到
            .overviewModeAccess(true)
            .fileAccess(false)
            .geolocationAccess(false)
            .opacity(this.login.phase === LoginPhase.WEB ? 1 : 0)
            .hitTestBehavior(this.login.phase === LoginPhase.WEB ? HitTestMode.Default : HitTestMode.None)
        }
        if (this.login.phase === LoginPhase.FORM) {
          this.form()
        } else if (this.login.phase === LoginPhase.AUTO) {
          Column({ space: Spacing.md }) {
            SymbolGlyph($r('sys.symbol.person_crop_circle_fill_1'))
              .fontSize(64)
              .fontColor([AppColor.accent])
            Text(this.login.status.length > 0 ? this.login.status : '正在自动登录，通常几秒钟完成')
              .fontSize(FontSize.body1)
              .fontColor(AppColor.textPrimary)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(AppColor.bgBase)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .borderRadius(Radius.md)
      .clip(true)

      Row({ space: Spacing.sm }) {
        if (this.login.phase !== LoginPhase.WEB) {
          Button('在网页中登录', { type: ButtonType.Capsule })
            .fontSize(FontSize.body2)
            .height(32)
            .backgroundColor(AppColor.tagBg)
            .fontColor(AppColor.textPrimary)
            .onClick(() => {
              this.login.showWeb();
            })
        }
        Blank()
        Button('取消', { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(32)
          .backgroundColor(AppColor.tagBg)
          .fontColor(AppColor.textPrimary)
          .onClick(() => {
            this.login.cancel();
          })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.lg)
  }

  @Builder
  form() {
    Column({ space: Spacing.md }) {
      TextInput({ text: this.login.account, placeholder: '手机号 / 邮箱' })
        .height(40)
        .type(InputType.USER_NAME)
        .onChange((value: string) => {
          this.login.account = value;
        })
      TextInput({ text: this.login.password, placeholder: '密码' })
        .height(40)
        .type(InputType.Password)
        .enterKeyType(EnterKeyType.Go)
        .onChange((value: string) => {
          this.login.password = value;
        })
        .onSubmit(() => {
          this.login.submitForm();
        })
      Row({ space: Spacing.sm }) {
        Checkbox()
          .select(this.login.remember)
          .onChange((value: boolean) => {
            this.login.remember = value;
          })
        Text('保存账号密码，以后自动登录')
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
      }
      .width('100%')
      Button('登录', { type: ButtonType.Capsule })
        .width('100%')
        .height(40)
        .onClick(() => {
          this.login.submitForm();
        })
      Text('账号密码只保存在本机应用沙箱中。首次在这台设备登录时，华为账号可能要求短信验证。')
        .fontSize(FontSize.caption)
        .fontColor(AppColor.textTertiary)
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.xl)
    .backgroundColor(AppColor.bgBase)
  }
}
