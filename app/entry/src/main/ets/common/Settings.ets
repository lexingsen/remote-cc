import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const STORE_NAME: string = 'ccbridge';

/** 服务地址、配对 token 等本地持久化配置。 */
export class AppSettings {
  baseUrl: string = '';
  token: string = '';
  deviceId: string = '';
  pinnedIds: string[] = [];

  private prefs: preferences.Preferences | null = null;

  async load(ctx: common.Context): Promise<void> {
    this.prefs = await preferences.getPreferences(ctx, STORE_NAME);
    this.baseUrl = await this.prefs.get('baseUrl', this.baseUrl) as string;
    this.token = await this.prefs.get('token', '') as string;
    this.deviceId = await this.prefs.get('deviceId', '') as string;
    const pinnedRaw: string = await this.prefs.get('pinnedIds', '[]') as string;
    try {
      this.pinnedIds = JSON.parse(pinnedRaw) as string[];
    } catch (e) {
      this.pinnedIds = [];
    }
  }

  async save(): Promise<void> {
    if (this.prefs === null) {
      return;
    }
    await this.prefs.put('baseUrl', this.baseUrl);
    await this.prefs.put('token', this.token);
    await this.prefs.put('deviceId', this.deviceId);
    await this.prefs.flush();
  }

  async savePinned(ids: string[]): Promise<void> {
    this.pinnedIds = ids;
    if (this.prefs === null) {
      return;
    }
    await this.prefs.put('pinnedIds', JSON.stringify(ids));
    await this.prefs.flush();
  }

  async clearToken(): Promise<void> {
    this.token = '';
    this.deviceId = '';
    await this.save();
  }

  normalizedBaseUrl(): string {
    let url: string = this.baseUrl.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }
}

export const settings: AppSettings = new AppSettings();
