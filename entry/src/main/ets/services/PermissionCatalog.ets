/** 一个权限的中文说明 */
export interface PermissionInfo {
  /** 简短名称，如「相机」 */
  title: string;
  /** 用途说明 */
  desc: string;
  /** 需要用户在弹窗中同意（user_grant） */
  userGrant: boolean;
}

interface Entry {
  title: string;
  desc: string;
  user?: boolean;
}

/** 常见权限（键为去掉 ohos.permission. 前缀的名字） */
const CATALOG: Record<string, Entry> = {
  'INTERNET': { title: '访问网络', desc: '连接互联网' },
  'GET_NETWORK_INFO': { title: '查看网络状态', desc: '获取当前网络类型与连接状态' },
  'SET_NETWORK_INFO': { title: '修改网络设置', desc: '配置网络连接参数' },
  'GET_WIFI_INFO': { title: '查看 WLAN 信息', desc: '获取 WLAN 连接与扫描信息' },
  'SET_WIFI_INFO': { title: '修改 WLAN 设置', desc: '开关或配置 WLAN' },
  'LOCATION': { title: '精确位置', desc: '获取设备的精确位置', user: true },
  'APPROXIMATELY_LOCATION': { title: '大致位置', desc: '获取设备的大致位置', user: true },
  'LOCATION_IN_BACKGROUND': { title: '后台位置', desc: '在后台持续获取位置', user: true },
  'CAMERA': { title: '相机', desc: '拍照和录像', user: true },
  'MICROPHONE': { title: '麦克风', desc: '录音和语音输入', user: true },
  'READ_CALENDAR': { title: '读取日历', desc: '读取日程信息', user: true },
  'WRITE_CALENDAR': { title: '修改日历', desc: '添加或修改日程', user: true },
  'READ_CONTACTS': { title: '读取联系人', desc: '读取通讯录', user: true },
  'WRITE_CONTACTS': { title: '修改联系人', desc: '添加或修改通讯录', user: true },
  'READ_MEDIA': { title: '读取媒体文件', desc: '读取图片、音视频等媒体文件', user: true },
  'WRITE_MEDIA': { title: '写入媒体文件', desc: '保存或修改媒体文件', user: true },
  'MEDIA_LOCATION': { title: '媒体位置信息', desc: '读取照片、视频中的拍摄位置', user: true },
  'READ_IMAGEVIDEO': { title: '读取图片和视频', desc: '访问图库中的图片和视频', user: true },
  'WRITE_IMAGEVIDEO': { title: '修改图片和视频', desc: '向图库保存或修改图片和视频', user: true },
  'READ_AUDIO': { title: '读取音频', desc: '访问设备上的音频文件', user: true },
  'WRITE_AUDIO': { title: '修改音频', desc: '保存或修改音频文件', user: true },
  'READ_DOCUMENT': { title: '读取文档', desc: '访问设备上的文档', user: true },
  'WRITE_DOCUMENT': { title: '修改文档', desc: '保存或修改文档', user: true },
  'READ_WRITE_DOWNLOAD_DIRECTORY': { title: '下载目录', desc: '读写「下载」文件夹', user: true },
  'READ_WRITE_DOCUMENTS_DIRECTORY': { title: '文档目录', desc: '读写「文档」文件夹', user: true },
  'READ_WRITE_DESKTOP_DIRECTORY': { title: '桌面目录', desc: '读写「桌面」文件夹', user: true },
  'READ_WRITE_USER_FILE': { title: '用户文件', desc: '读写用户目录下的文件（电脑）' },
  'ACCESS_USER_FULL_DISK': { title: '全盘访问', desc: '访问用户公共目录下的任意文件（需手动开启）' },
  'FILE_ACCESS_PERSIST': { title: '持久访问文件', desc: '保留对已选文件的访问权限' },
  'FILE_ACCESS_MANAGER': { title: '文件管理', desc: '管理用户文件' },
  'STORE_PERSISTENT_DATA': { title: '持久数据', desc: '保存卸载后仍保留的数据' },
  'KEEP_BACKGROUND_RUNNING': { title: '后台运行', desc: '在后台持续运行任务' },
  'RUNNING_LOCK': { title: '保持唤醒', desc: '防止设备休眠' },
  'VIBRATE': { title: '振动', desc: '控制振动马达' },
  'PUBLISH_AGENT_REMINDER': { title: '后台提醒', desc: '发布定时提醒' },
  'NOTIFICATION_CONTROLLER': { title: '管理通知', desc: '管理系统通知' },
  'ACCESS_BLUETOOTH': { title: '蓝牙', desc: '扫描、连接蓝牙设备', user: true },
  'USE_BLUETOOTH': { title: '使用蓝牙', desc: '查看蓝牙配置' },
  'DISCOVER_BLUETOOTH': { title: '发现蓝牙设备', desc: '扫描附近的蓝牙设备' },
  'DISTRIBUTED_DATASYNC': { title: '多设备协同', desc: '与同账号的其他设备交换数据', user: true },
  'APP_TRACKING_CONSENT': { title: '跨应用关联', desc: '读取广告标识符', user: true },
  'ACCELEROMETER': { title: '加速度传感器', desc: '读取加速度数据' },
  'GYROSCOPE': { title: '陀螺仪', desc: '读取陀螺仪数据' },
  'ACTIVITY_MOTION': { title: '健身运动', desc: '识别步行、跑步等运动状态', user: true },
  'READ_HEALTH_DATA': { title: '健康数据', desc: '读取心率等健康数据', user: true },
  'ACCESS_BIOMETRIC': { title: '生物识别', desc: '使用指纹、人脸进行身份验证' },
  'PRINT': { title: '打印', desc: '使用打印服务' },
  'READ_PASTEBOARD': { title: '读取剪贴板', desc: '读取剪贴板内容', user: true },
  'SYSTEM_FLOAT_WINDOW': { title: '悬浮窗', desc: '在其他应用上层显示窗口' },
  'SET_WALLPAPER': { title: '设置壁纸', desc: '修改桌面或锁屏壁纸' },
  'SET_WINDOW_TRANSPARENT': { title: '透明窗口', desc: '使用透明的窗口背景' },
  'PREPARE_APP_TERMINATE': { title: '退出前处理', desc: '关闭前保存状态（例如最小化到托盘）' },
  'GET_BUNDLE_INFO': { title: '查询应用信息', desc: '获取已安装应用的基本信息' },
  'GET_BUNDLE_INFO_PRIVILEGED': { title: '查询应用详情', desc: '获取已安装应用的完整信息' },
  'ALLOW_USE_BM': { title: '调用 bm 工具', desc: '在开发者模式下安装、管理应用' },
  'CUSTOM_SANDBOX': { title: '动态沙箱', desc: '在应用内使用系统命令行工具' },
  'MANAGE_SANDBOX_BUNDLE': { title: '沙箱应用管理', desc: '管理应用的沙箱分身' },
  'INTERACT_ACROSS_LOCAL_ACCOUNTS': { title: '跨用户访问', desc: '访问设备上其他用户的数据' },
  'CAPTURE_SCREEN': { title: '截屏', desc: '截取屏幕内容' },
  'ACCESS_SCREEN_LOCK_INNER': { title: '锁屏', desc: '控制锁屏' },
  'MANAGE_INPUT_INFRARED_EMITTER': { title: '红外遥控', desc: '使用红外发射器' },
  'NFC_TAG': { title: 'NFC 标签', desc: '读写 NFC 标签' },
  'NFC_CARD_EMULATION': { title: 'NFC 卡模拟', desc: '模拟公交卡、门禁卡等' },
  'USE_USER_IDM': { title: '用户身份管理', desc: '查询锁屏密码等身份凭据状态' },
  'ACCESS_CERT_MANAGER': { title: '证书管理', desc: '使用设备上的证书' },
  'MANAGE_LOCAL_ACCOUNTS': { title: '账号管理', desc: '管理设备上的用户账号' },
  'GET_TELEPHONY_STATE': { title: '电话状态', desc: '获取 SIM 卡与通话状态' },
  'READ_MESSAGES': { title: '读取短信', desc: '读取短信内容', user: true },
  'SEND_MESSAGES': { title: '发送短信', desc: '发送短信' },
  'PLACE_CALL': { title: '拨打电话', desc: '直接拨打电话' },
  'READ_CALL_LOG': { title: '通话记录', desc: '读取通话记录', user: true },
  'START_ABILITIES_FROM_BACKGROUND': { title: '后台启动界面', desc: '从后台打开其他应用的界面' },
  'SHORTCUT': { title: '快捷方式', desc: '创建桌面快捷方式' }
};

const PREFIX: string = 'ohos.permission.';

/** 权限的中文说明；不在表里的按名字生成可读标题 */
export function describePermission(name: string): PermissionInfo {
  const key: string = name.startsWith(PREFIX) ? name.substring(PREFIX.length) : name;
  const entry: Entry | undefined = CATALOG[key];
  if (entry !== undefined) {
    return { title: entry.title, desc: entry.desc, userGrant: entry.user === true };
  }
  // READ_WRITE_FOO_BAR → Read write foo bar
  const words: string = key.toLowerCase().replace(/_/g, ' ');
  return { title: words.charAt(0).toUpperCase() + words.substring(1), desc: '', userGrant: false };
}
