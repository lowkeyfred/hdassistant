import { AppColor, FontSize, IconSize, PaneWidth, Radius, Spacing } from '../common/DesignTokens';
import { AccountService, AccountState, AccountStatus, DevEcoSession } from '../services/AccountService';
import { CredentialStore } from '../services/CredentialStore';
import { LoginController } from '../services/LoginController';
import { CertSummary, CloudCert, CloudDevice, ProfileSummary, SigningService } from '../services/SigningService';
import { ShellStore } from '../viewmodel/ShellStore';
import { EmptyState, Tag } from './CommonWidgets';
import { LoginSheet, loginSheetOptions } from './LoginSheet';

const TAB_PROFILES: string = 'profiles';
const TAB_CERTS: string = 'certs';
const TAB_DEVICES: string = 'devices';

/**
 * 签名管理：华为账号、调试证书、各应用的签名配置（profile）。
 * 删除只动本机文件（下次安装自动重新申请）；重新申请证书会删除云端旧证书，需确认。
 */
@ComponentV2
export struct SigningPane {
  @Param @Require store: ShellStore;
  @Local status: AccountStatus | undefined = undefined;
  @Local cert: CertSummary | undefined = undefined;
  @Local profiles: ProfileSummary[] = [];
  @Local hasPassword: boolean = false;
  @Local busy: string = '';
  @Local login: LoginController = new LoginController();
  /** 下方列表：本机签名配置 / 云端证书 / 云端登记的设备 */
  @Local tab: string = TAB_PROFILES;
  @Local cloudCerts: CloudCert[] = [];
  @Local cloudDevices: CloudDevice[] = [];
  @Local cloudLoading: boolean = false;
  @Local cloudError: string = '';

  aboutToAppear(): void {
    void this.refresh();
  }

  build() {
    Column({ space: Spacing.lg }) {
      this.accountCard()
      this.certCard()
      this.tabBar()
      if (this.tab === TAB_CERTS) {
        this.cloudCertList()
      } else if (this.tab === TAB_DEVICES) {
        this.cloudDeviceList()
      } else if (this.profiles.length === 0) {
        EmptyState({
          symbol: $r('sys.symbol.key'),
          title: '还没有签名配置',
          message: '通过鸿蒙调试助手安装应用时会自动申请'
        })
          .layoutWeight(1)
      } else {
        List() {
          ForEach(this.profiles, (profile: ProfileSummary) => {
            ListItem() {
              this.profileRow(profile)
            }
          }, (profile: ProfileSummary) => `${profile.bundleName}|${profile.expiresAt}|${profile.certMatches}`)
        }
        .layoutWeight(1)
        .width('100%')
        .borderRadius(Radius.md)
        .backgroundColor(AppColor.bgSurface)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .padding(Spacing.xl)
    .backgroundColor(AppColor.bgGrid)
    .bindSheet(this.login.active, this.loginSheet(), loginSheetOptions(this.login))
  }

  @Builder
  tabBar() {
    Row({ space: Spacing.sm }) {
      this.tabButton(TAB_PROFILES, `签名配置 ${this.profiles.length}`)
      this.tabButton(TAB_CERTS, `云端证书${this.cloudLoaded() ? ` ${this.cloudCerts.length}` : ''}`)
      this.tabButton(TAB_DEVICES, `已登记设备${this.cloudLoaded() ? ` ${this.cloudDevices.length}` : ''}`)
      Blank()
      if (this.tab !== TAB_PROFILES) {
        if (this.cloudLoading) {
          LoadingProgress()
            .width(IconSize.md)
            .height(IconSize.md)
        }
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(IconSize.sm)
            .fontColor([AppColor.textPrimary])
        }
        .width(32)
        .height(32)
        .backgroundColor(AppColor.tagBg)
        .enabled(!this.cloudLoading)
        .accessibilityText('刷新')
        .onClick(() => {
          void this.loadCloud();
        })
      }
    }
    .width('100%')
  }

  @Builder
  tabButton(tab: string, title: string) {
    Text(title)
      .fontSize(FontSize.body2)
      .fontColor(this.tab === tab ? AppColor.textPrimary : AppColor.textSecondary)
      .fontWeight(this.tab === tab ? FontWeight.Medium : FontWeight.Normal)
      .padding({ left: Spacing.md, right: Spacing.md, top: 6, bottom: 6 })
      .borderRadius(16)
      .backgroundColor(this.tab === tab ? AppColor.selected : Color.Transparent)
      .accessibilitySelected(this.tab === tab)
      .onClick(() => {
        this.tab = tab;
        if (tab !== TAB_PROFILES && !this.cloudLoaded() && !this.cloudLoading) {
          void this.loadCloud();
        }
      })
  }

  @Builder
  cloudCertList() {
    if (this.cloudError.length > 0) {
      EmptyState({ symbol: $r('sys.symbol.exclamationmark_triangle'), title: '无法读取云端证书', message: this.cloudError })
        .layoutWeight(1)
    } else if (this.cloudCerts.length === 0) {
      EmptyState({
        symbol: $r('sys.symbol.key'),
        title: this.cloudLoading ? '正在读取…' : '云端没有证书',
        message: '安装应用时会自动申请调试证书'
      })
        .layoutWeight(1)
    } else {
      List() {
        ForEach(this.cloudCerts, (cert: CloudCert) => {
          ListItem() {
            this.cloudCertRow(cert)
          }
        }, (cert: CloudCert) => cert.id)
      }
      .layoutWeight(1)
      .width('100%')
      .borderRadius(Radius.md)
      .backgroundColor(AppColor.bgSurface)
      .scrollBar(BarState.Auto)
    }
  }

  @Builder
  cloudCertRow(cert: CloudCert) {
    Row({ space: Spacing.md }) {
      Column({ space: Spacing.xxs }) {
        Text(cert.certName)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${cert.certType === 1 ? '调试证书' : '发布证书'} · 创建于 ${SigningService.formatDate(cert.createTime)}` +
          ` · 有效期至 ${SigningService.formatDate(cert.expireTime)}`)
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.cert !== undefined && this.cert.certId === cert.id) {
        Tag({ text: '本机在用' })
      }
      if (cert.certType === 1) {
        this.button('删除', true, () => {
          const inUse: boolean = this.cert !== undefined && this.cert.certId === cert.id;
          void this.confirm('删除云端证书？', inUse ?
            '这是本机正在使用的调试证书：删除后本机的签名配置全部失效，下次安装应用时自动重新申请。' :
            '用这张证书签名的应用已经安装的不受影响；之后无法再用它签名。', '删除', () => {
              void this.deleteCloudCert(cert.id);
            });
        })
      }
    }
    .width('100%')
    .height(PaneWidth.appRow)
    .padding({ left: Spacing.lg, right: Spacing.lg })
  }

  @Builder
  cloudDeviceList() {
    if (this.cloudError.length > 0) {
      EmptyState({ symbol: $r('sys.symbol.exclamationmark_triangle'), title: '无法读取设备列表', message: this.cloudError })
        .layoutWeight(1)
    } else if (this.cloudDevices.length === 0) {
      EmptyState({
        symbol: $r('sys.symbol.phone'),
        title: this.cloudLoading ? '正在读取…' : '还没有登记设备',
        message: '安装到某台设备时会自动登记'
      })
        .layoutWeight(1)
    } else {
      List() {
        ForEach(this.cloudDevices, (device: CloudDevice) => {
          ListItem() {
            Column({ space: Spacing.xxs }) {
              Text(device.deviceName)
                .fontSize(FontSize.body1)
                .fontColor(AppColor.textPrimary)
              Text(device.udid)
                .fontSize(FontSize.caption)
                .fontColor(AppColor.textSecondary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .ellipsisMode(EllipsisMode.CENTER)
                .copyOption(CopyOptions.LocalDevice)
            }
            .alignItems(HorizontalAlign.Start)
            .justifyContent(FlexAlign.Center)
            .width('100%')
            .height(PaneWidth.appRow)
            .padding({ left: Spacing.lg, right: Spacing.lg })
          }
        }, (device: CloudDevice) => device.id)
      }
      .layoutWeight(1)
      .width('100%')
      .borderRadius(Radius.md)
      .backgroundColor(AppColor.bgSurface)
      .scrollBar(BarState.Auto)
    }
  }

  @Builder
  loginSheet() {
    LoginSheet({ login: this.login })
  }

  @Builder
  accountCard() {
    Row({ space: Spacing.lg }) {
      SymbolGlyph($r('sys.symbol.person_crop_circle_fill_1'))
        .fontSize(40)
        .fontColor([AppColor.accent])
      Column({ space: Spacing.xs }) {
        Text(this.accountTitle())
          .fontSize(FontSize.subtitle)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppColor.textPrimary)
        Text(this.accountDetail())
          .fontSize(FontSize.body2)
          .fontColor(AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.busy.length > 0) {
        LoadingProgress()
          .width(IconSize.md)
          .height(IconSize.md)
      }
      if (this.status === undefined || this.status.state === AccountState.LOGIN) {
        this.button('登录', false, () => {
          void this.loginNow();
        })
      } else {
        this.button('退出登录', true, () => {
          void this.confirm('退出登录？', '本机保存的登录会话会被删除，调试证书和签名配置保留。', '退出', () => {
            AccountService.getInstance().logout();
            void this.refresh();
          });
        })
      }
      if (this.hasPassword) {
        this.button('删除保存的密码', true, () => {
          void this.confirm('删除保存的账号密码？', '之后自动登录需要重新输入。', '删除', () => {
            CredentialStore.clear();
            void this.refresh();
          });
        })
      }
    }
    .width('100%')
    .padding(Spacing.lg)
    .borderRadius(Radius.lg)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  certCard() {
    Row({ space: Spacing.lg }) {
      SymbolGlyph($r('sys.symbol.key'))
        .fontSize(IconSize.lg)
        .fontColor([AppColor.accent])
      Column({ space: Spacing.xs }) {
        Text('调试证书')
          .fontSize(FontSize.subtitle)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppColor.textPrimary)
        Text(this.cert === undefined ? '还没有，首次安装时自动申请' :
          `${this.cert.certName} · 创建于 ${SigningService.formatDate(this.cert.createdAt)}` +
            `${this.cert.usable ? '' : ' · 本地文件不完整'}`)
          .fontSize(FontSize.body2)
          .fontColor(this.cert !== undefined && !this.cert.usable ? AppColor.danger : AppColor.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.cert !== undefined && this.session() !== undefined) {
        this.button('重新申请', true, () => {
          void this.confirm('重新申请调试证书？',
            '会删除云端的旧证书，所有应用的签名配置随之失效，下次安装时自动重新申请。', '重新申请', () => {
              void this.renewCert();
            });
        })
      }
    }
    .width('100%')
    .padding(Spacing.lg)
    .borderRadius(Radius.lg)
    .backgroundColor(AppColor.bgSurface)
  }

  @Builder
  profileRow(profile: ProfileSummary) {
    Row({ space: Spacing.md }) {
      Column({ space: Spacing.xxs }) {
        Text(profile.bundleName)
          .fontSize(FontSize.body1)
          .fontColor(AppColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`有效期至 ${SigningService.formatDate(profile.expiresAt)} · ${profile.deviceCount} 台设备 · ` +
          `${profile.aclCount} 项受限权限`)
          .fontSize(FontSize.caption)
          .fontColor(AppColor.textSecondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (!profile.certMatches) {
        Tag({ text: '证书已更换' })
      } else if (profile.expiresAt > 0 && profile.expiresAt < Date.now()) {
        Tag({ text: '已过期' })
      }
      this.button('删除', true, () => {
        SigningService.deleteProfile(this.store.filesPath, this.session()?.userId ?? '', profile.bundleName);
        void this.refresh();
      })
    }
    .width('100%')
    .height(PaneWidth.appRow)
    .padding({ left: Spacing.lg, right: Spacing.lg })
  }

  @Builder
  button(title: string, danger: boolean, action: () => void) {
    Button(title, { type: ButtonType.Capsule })
      .fontSize(FontSize.body2)
      .height(32)
      .backgroundColor(AppColor.tagBg)
      .fontColor(danger ? AppColor.danger : AppColor.textPrimary)
      .enabled(this.busy.length === 0)
      .onClick(() => {
        action();
      })
  }

  // ---- 行为 ----

  private session(): DevEcoSession | undefined {
    return AccountService.getInstance().current;
  }

  private async refresh(): Promise<void> {
    this.hasPassword = CredentialStore.load() !== undefined;
    const session: DevEcoSession | undefined = this.session();
    this.cert = session !== undefined ? SigningService.certInfo(this.store.filesPath, session.userId) : undefined;
    this.profiles = session !== undefined ? SigningService.listProfiles(this.store.filesPath, session.userId) : [];
    this.busy = '检查账号';
    try {
      this.status = await AccountService.getInstance().check();
    } finally {
      this.busy = '';
    }
  }

  private cloudLoaded(): boolean {
    return this.cloudCerts.length > 0 || this.cloudDevices.length > 0;
  }

  private async loadCloud(): Promise<void> {
    const session: DevEcoSession | undefined = this.session();
    if (session === undefined) {
      this.cloudError = '登录华为开发者账号后才能查看';
      return;
    }
    this.cloudLoading = true;
    this.cloudError = '';
    try {
      const fresh: DevEcoSession = await AccountService.getInstance().ensureSilent();
      this.cloudCerts = await SigningService.listCloudCerts(fresh);
      this.cloudDevices = await SigningService.listCloudDevices(fresh);
    } catch (err) {
      this.cloudError = (err as Error).message ?? String(err);
    } finally {
      this.cloudLoading = false;
    }
  }

  private async deleteCloudCert(certId: string): Promise<void> {
    this.busy = '删除证书';
    try {
      const session: DevEcoSession = await AccountService.getInstance().ensureSilent();
      await SigningService.deleteCloudCert(this.store.filesPath, session, certId);
      this.store.toast = '已删除云端证书';
    } catch (err) {
      this.store.toast = `删除失败：${(err as Error).message ?? String(err)}`;
    } finally {
      this.busy = '';
    }
    await this.refresh();
    await this.loadCloud();
  }

  private async loginNow(): Promise<void> {
    try {
      await AccountService.getInstance().ensure(this.login);
    } catch (err) {
      this.store.toast = `登录未完成：${(err as Error).message ?? String(err)}`;
    }
    await this.refresh();
  }

  private async renewCert(): Promise<void> {
    this.busy = '重新申请证书';
    try {
      const session: DevEcoSession = await AccountService.getInstance().ensure(this.login);
      await SigningService.renewCert(this.store.filesPath, session, () => {});
      this.store.toast = '已重新申请调试证书';
    } catch (err) {
      this.store.toast = `重新申请失败：${(err as Error).message ?? String(err)}`;
    } finally {
      this.busy = '';
    }
    await this.refresh();
  }

  private accountTitle(): string {
    const session: DevEcoSession | undefined = this.session();
    return session !== undefined ? session.nickName : '未登录华为开发者账号';
  }

  private accountDetail(): string {
    const status: AccountStatus | undefined = this.status;
    if (status === undefined) {
      return '正在检查…';
    }
    const expiry: string = status.jwtExpiresAt > 0 ? `，登录有效期至 ${SigningService.formatDate(status.jwtExpiresAt)}` : '';
    switch (status.state) {
      case AccountState.VALID:
        return `已登录${expiry}`;
      case AccountState.REFRESHABLE:
        return `令牌已过期，使用时自动续期${expiry}`;
      case AccountState.UNKNOWN:
        return `无法连接华为服务：${status.message}`;
      default:
        return this.hasPassword ? '登录已失效，已保存账号，可自动登录' : '登录后才能申请签名';
    }
  }

  private async confirm(title: string, message: string, okText: string, action: () => void): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: title,
        message: message,
        buttons: [
          { text: '取消', color: AppColor.textSecondary },
          { text: okText, color: AppColor.danger }
        ]
      });
      if (result.index === 1) {
        action();
      }
    } catch (_) {
      // 对话框被关闭：视为取消
    }
  }
}
