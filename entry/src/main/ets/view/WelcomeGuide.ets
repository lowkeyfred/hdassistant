import { common } from '@kit.AbilityKit';
import { AppColor, FontSize, IconSize, Radius, Spacing } from '../common/DesignTokens';
import { ConnState, DeviceInfo } from '../model/Models';
import { AccountService, AccountState, AccountStatus } from '../services/AccountService';
import { appSettings } from '../services/AppSettings';
import { LoginController } from '../services/LoginController';
import { GrantMode, PERMISSION_ITEMS, PermissionItem, PermissionService } from '../services/PermissionService';
import { ShellStore } from '../viewmodel/ShellStore';
import { LoginSheet, loginSheetOptions } from './LoginSheet';

const CARD_WIDTH: number = 584;
const CARD_HEIGHT: number = 680;
const PAGE_COUNT: number = 7;
const PAGE_PERMISSION: number = 3;
const PAGE_ACCOUNT: number = 5;
/** 页面左右留给翻页箭头 */
const PAGE_SIDE: number = 72;

interface Highlight {
  symbol: Resource;
  text: string;
}

/** 引导卡片中的一页：统一边距，底部留出导航点 */
@ComponentV2
struct GuidePage {
  @BuilderParam content: () => void = this.empty;

  @Builder
  empty() {
  }

  build() {
    Column({ space: Spacing.lg }) {
      this.content()
    }
    .width('100%')
    .height('100%')
    .padding({ left: PAGE_SIDE, right: PAGE_SIDE, top: PAGE_SIDE, bottom: 56 })
  }
}

/**
 * 首次使用引导：窗口内容区居中的卡片（参照设计规范「弹出框 · 电脑设备」：居中、阴影区分层级、
 * 最大高度为内容区 90%；「导航点」：页数少用圆点，当前页高亮，左右切换箭头）。
 *
 * 页面：欢迎 → 签名安装 → 设备管理 → 权限 → 连接本机 → 华为账号 → 完成。介绍页只讲一件事；
 * 配置页就地完成（授权、连接、登录）。按「隐私 · 弹框授权」要求不在引导里自动弹权限，由用户点按钮触发。
 */
@ComponentV2
export struct WelcomeGuide {
  @Param @Require store: ShellStore;
  @Event onFinish: () => void = () => {};
  @Local index: number = 0;
  @Local granted: Map<string, boolean> = new Map<string, boolean>();
  @Local port: string = '';
  @Local account: AccountStatus | undefined = undefined;
  @Local checkingAccount: boolean = false;
  @Local login: LoginController = new LoginController();
  private swiper: SwiperController = new SwiperController();

  aboutToAppear(): void {
    this.refreshPermissions();
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Swiper(this.swiper) {
        GuidePage() {
          this.welcomePage()
        }
        GuidePage() {
          this.featurePage($r('sys.symbol.square_and_arrow_down'), '签名安装，一步到位', [
            { symbol: $r('sys.symbol.doc_plaintext'), text: '双击 .hap 文件，自动申请调试证书并签名安装' },
            { symbol: $r('sys.symbol.key'), text: '签名配置长期复用，权限变化或快过期时自动续签' },
            { symbol: $r('sys.symbol.phone'), text: '也能装到无线连接的手机和平板上' }
          ])
        }
        GuidePage() {
          this.featurePage($r('sys.symbol.square_grid_2x2'), '设备与应用，尽在掌握', [
            { symbol: $r('sys.symbol.info_circle'), text: '设备概览：屏幕预览、系统信息、存储与内存' },
            { symbol: $r('sys.symbol.square_grid_2x2'), text: '应用管理：启动、停止、卸载，导入导出调试应用数据' },
            { symbol: $r('sys.symbol.doc_text'), text: '截图、实时日志、文件传输，调试更顺手' }
          ])
        }
        GuidePage() {
          this.permissionPage()
        }
        GuidePage() {
          this.connectPage()
        }
        GuidePage() {
          this.accountPage()
        }
        GuidePage() {
          this.donePage()
        }
      }
      .index(this.index)
      .loop(false)
      .width('100%')
      .height('100%')
      .displayArrow({
        showBackground: true,
        isSidebarMiddle: true,
        backgroundSize: 40,
        backgroundColor: AppColor.tagBg,
        arrowSize: 20,
        arrowColor: AppColor.textPrimary
      }, false)
      .indicator(new DotIndicator()
        .itemWidth(6)
        .itemHeight(6)
        .selectedItemWidth(16)
        .selectedItemHeight(6)
        .color(AppColor.divider)
        .selectedColor(AppColor.accent)
        .bottom(Spacing.lg))
      .onChange((index: number) => {
        this.index = index;
        if (index === PAGE_PERMISSION) {
          this.refreshPermissions();
        } else if (index === PAGE_ACCOUNT && this.account === undefined) {
          void this.checkAccount();
        }
      })

      // 跳过：直接结束引导（之后可在设置中重新打开）
      if (this.index < PAGE_COUNT - 1) {
        Button('跳过', { type: ButtonType.Capsule })
          .fontSize(FontSize.body2)
          .height(32)
          .backgroundColor(AppColor.tagBg)
          .fontColor(AppColor.textPrimary)
          .margin(Spacing.lg)
          .accessibilityText('跳过引导')
        .onClick(() => {
          this.finish();
        })
      }
    }
    .width(CARD_WIDTH)
    .height(CARD_HEIGHT)
    .constraintSize({ maxWidth: '92%', maxHeight: '90%' })
    .borderRadius(Radius.lg)
    .backgroundColor(AppColor.bgBase)
    .border({ width: 1, color: AppColor.divider })
    .shadow({ radius: 48, color: '#29000000', offsetY: 12 })
    .clip(true)
    .bindSheet(this.login.active, this.loginSheet(), loginSheetOptions(this.login))
  }

  @Builder
  loginSheet() {
    LoginSheet({ login: this.login })
  }

  // ---- 页面内容 ----

  @Builder
  welcomePage() {
    Blank()
    Image($r('app.media.layered_image'))
      .width(112)
      .height(112)
    Text('鸿蒙调试助手')
      .fontSize(30)
      .fontWeight(FontWeight.Bold)
      .fontColor(AppColor.textPrimary)
    Text('在鸿蒙电脑上管理手机、平板和本机的应用')
      .fontSize(FontSize.subtitle)
      .fontColor(AppColor.textSecondary)
    Blank()
    this.primary('开始使用', () => this.next())
  }

  @Builder
  featurePage(symbol: Resource, title: string, highlights: Highlight[]) {
    Stack() {
      Circle()
        .width(150)
        .height(150)
        .fill(AppColor.accentSoft)
      SymbolGlyph(symbol)
        .fontSize(76)
        .fontColor([AppColor.accent])
    }
    .margin({ top: Spacing.lg })
    Text(title)
      .fontSize(FontSize.display)
      .fontWeight(FontWeight.Bold)
      .fontColor(AppColor.textPrimary)
    Column({ space: Spacing.md }) {
      ForEach(highlights, (item: Highlight) => {
        Row({ space: Spacing.md }) {
          SymbolGlyph(item.symbol)
            .fontSize(IconSize.md)
            .fontColor([AppColor.accent])
          Text(item.text)
            .fontSize(FontSize.body1)
            .fontColor(AppColor.textSecondary)
            .layoutWeight(1)
        }
        .width('100%')
      }, (item: Highlight) => item.text)
    }
    .width('100%')
    .padding(Spacing.lg)
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  permissionPage() {
    Text('权限配置')
      .fontSize(FontSize.display)
      .fontWeight(FontWeight.Bold)
      .fontColor(AppColor.textPrimary)
    Text('系统授予的权限随安装生效，其余在需要时由你确认')
      .fontSize(FontSize.body2)
      .fontColor(AppColor.textSecondary)
    Column() {
      ForEach(PERMISSION_ITEMS, (item: PermissionItem) => {
        Row({ space: Spacing.md }) {
          SymbolGlyph(this.isGranted(item) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.info_circle_fill'))
            .fontSize(IconSize.md)
            .fontColor([this.isGranted(item) ? AppColor.success : AppColor.warning])
          Text(item.title)
            .fontSize(FontSize.body1)
            .fontColor(AppColor.textPrimary)
            .layoutWeight(1)
          if (!this.isGranted(item) && item.mode !== GrantMode.SYSTEM) {
            Button(item.mode === GrantMode.USER ? '授权' : '去设置', { type: ButtonType.Capsule })
              .fontSize(FontSize.body2)
              .height(28)
              .onClick(() => {
                void this.grant(item);
              })
          } else if (!this.isGranted(item)) {
            Text('随签名授予')
              .fontSize(FontSize.caption)
              .fontColor(AppColor.textTertiary)
          }
        }
        .width('100%')
        .height(44)
      }, (item: PermissionItem) => `${item.name}|${this.isGranted(item)}`)
    }
    .width('100%')
    .padding({ left: Spacing.lg, right: Spacing.lg })
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
    Blank()
    this.primary(this.allUserGranted() ? '下一步' : '授权需要的权限', () => {
      if (this.allUserGranted()) {
        this.next();
      } else {
        void this.grantAllUser();
      }
    })
  }

  @Builder
  connectPage() {
    SymbolGlyph($r('sys.symbol.computer'))
      .fontSize(64)
      .fontColor([AppColor.accent])
    Text('连接这台电脑')
      .fontSize(FontSize.display)
      .fontWeight(FontWeight.Bold)
      .fontColor(AppColor.textPrimary)
    Column({ space: Spacing.sm }) {
      this.tip('1', '「设置 → 系统 → 开发者选项」中开启开发者模式')
      this.tip('2', '打开「无线调试」，记下显示的端口号')
      this.tip('3', '输入端口并连接，首次连接在弹窗中点「信任」')
    }
    .width('100%')
    .padding(Spacing.lg)
    .borderRadius(Radius.md)
    .backgroundColor(AppColor.bgSurface)
    if (this.localDevice() !== undefined) {
      Row({ space: Spacing.sm }) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(IconSize.md)
          .fontColor([AppColor.success])
        Text(`已连接 ${(this.localDevice() as DeviceInfo).name}`)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
      }
    } else {
      Row({ space: Spacing.sm }) {
        TextInput({ text: this.port, placeholder: '调试端口，例如 46469' })
          .type(InputType.Number)
          .height(40)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.port = value;
          })
          .onSubmit(() => {
            void this.store.connect(this.port);
          })
        Button(this.store.connecting ? '连接中…' : '连接', { type: ButtonType.Capsule })
          .height(40)
          .enabled(!this.store.connecting && this.port.trim().length > 0)
          .onClick(() => {
            void this.store.connect(this.port);
          })
      }
      .width('100%')
      if (this.store.connectError.length > 0) {
        Text(this.store.connectError)
          .fontSize(FontSize.body2)
          .fontColor(AppColor.danger)
          .maxLines(2)
          .width('100%')
      }
    }
    Blank()
    this.primary(this.localDevice() !== undefined ? '下一步' : '稍后再说', () => this.next())
  }

  @Builder
  accountPage() {
    Stack() {
      Circle()
        .width(120)
        .height(120)
        .fill(AppColor.tagBg)
      SymbolGlyph($r('sys.symbol.person_crop_circle_fill_1'))
        .fontSize(96)
        .fontColor([this.accountOk() ? AppColor.accent : AppColor.textTertiary])
    }
    .margin({ top: Spacing.xl })
    Text(this.accountOk() ? `你好，${this.account?.nickName ?? ''}` : '登录华为开发者账号')
      .fontSize(FontSize.display)
      .fontWeight(FontWeight.Bold)
      .fontColor(AppColor.textPrimary)
    Text(this.accountOk() ? '已登录，安装时将自动申请签名' : '用于免费申请调试证书和签名配置，账号密码只保存在本机')
      .fontSize(FontSize.body1)
      .fontColor(AppColor.textSecondary)
      .textAlign(TextAlign.Center)
    if (this.checkingAccount) {
      LoadingProgress()
        .width(IconSize.lg)
        .height(IconSize.lg)
    }
    Blank()
    if (this.accountOk()) {
      this.primary('下一步', () => this.next())
    } else {
      this.primary('华为账号登录', () => {
        void this.loginNow();
      })
      Text('首次在这台电脑登录可能需要短信验证，之后会自动登录')
        .fontSize(FontSize.caption)
        .fontColor(AppColor.textTertiary)
    }
  }

  @Builder
  donePage() {
    Blank()
    SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
      .fontSize(88)
      .fontColor([AppColor.success])
    Text('准备就绪')
      .fontSize(FontSize.display)
      .fontWeight(FontWeight.Bold)
      .fontColor(AppColor.textPrimary)
    Text('双击 .hap 即可安装；手机和平板在侧栏「连接设备」中添加。\n随时可在「设置」中重新打开这份引导。')
      .fontSize(FontSize.body1)
      .fontColor(AppColor.textSecondary)
      .textAlign(TextAlign.Center)
    Blank()
    this.primary('开始使用', () => this.finish())
  }

  // ---- 部件 ----

  @Builder
  primary(title: string, action: () => void) {
    Button(title, { type: ButtonType.Capsule })
      .width(320)
      .height(44)
      .fontSize(FontSize.subtitle)
      .onClick(() => {
        action();
      })
  }

  @Builder
  tip(index: string, text: string) {
    Row({ space: Spacing.md }) {
      Text(index)
        .fontSize(FontSize.body2)
        .fontColor(AppColor.accent)
        .textAlign(TextAlign.Center)
        .width(22)
        .height(22)
        .borderRadius(Radius.full)
        .backgroundColor(AppColor.accentSoft)
      Text(text)
        .fontSize(FontSize.body2)
        .fontColor(AppColor.textPrimary)
        .layoutWeight(1)
    }
    .width('100%')
  }

  // ---- 行为 ----

  private next(): void {
    this.swiper.showNext();
  }

  private finish(): void {
    appSettings.setOnboarded(true);
    this.onFinish();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private refreshPermissions(): void {
    const context: common.UIAbilityContext = this.context();
    const next: Map<string, boolean> = new Map<string, boolean>();
    PERMISSION_ITEMS.forEach((item: PermissionItem) => {
      next.set(item.name, PermissionService.isGranted(context, item.name));
    });
    this.granted = next;
  }

  private isGranted(item: PermissionItem): boolean {
    return this.granted.get(item.name) === true;
  }

  private allUserGranted(): boolean {
    return PERMISSION_ITEMS.every((item: PermissionItem) => item.mode !== GrantMode.USER || this.isGranted(item));
  }

  private async grant(item: PermissionItem): Promise<void> {
    const context: common.UIAbilityContext = this.context();
    if (item.mode === GrantMode.USER) {
      await PermissionService.request(context, [item.name]);
    } else {
      await PermissionService.openAppSettings(context);
    }
    this.refreshPermissions();
  }

  private async grantAllUser(): Promise<void> {
    const pending = PERMISSION_ITEMS
      .filter((item: PermissionItem) => item.mode === GrantMode.USER && !this.isGranted(item))
      .map((item: PermissionItem) => item.name);
    if (pending.length > 0) {
      await PermissionService.request(this.context(), pending);
    }
    this.refreshPermissions();
  }

  private localDevice(): DeviceInfo | undefined {
    return this.store.devices.find((device: DeviceInfo) =>
      device.id.startsWith('127.0.0.1:') && device.state === ConnState.CONNECTED);
  }

  private async checkAccount(): Promise<void> {
    this.checkingAccount = true;
    try {
      this.account = await AccountService.getInstance().check();
    } finally {
      this.checkingAccount = false;
    }
  }

  private async loginNow(): Promise<void> {
    try {
      await AccountService.getInstance().ensure(this.login);
    } catch (_) {
      // 取消或失败：保持当前状态，可稍后再登录
    }
    await this.checkAccount();
  }

  private accountOk(): boolean {
    return this.account !== undefined &&
      (this.account.state === AccountState.VALID || this.account.state === AccountState.REFRESHABLE);
  }
}
