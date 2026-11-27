import { router } from '@kit.ArkUI';
import { hdsMaterial, HdsTabs, HdsTabsController } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { api } from '../common/Api';
import { settings } from '../common/Settings';
import { NavTabItem } from '../components/NavTabItem';
import { ChatParams, isText, pickText, SessionMeta, shortModel, Workspace } from '../model/Types';

function timeAgo(ms: number): string {
  const diff: number = Date.now() - ms;
  if (diff < 60000) {
    return '刚刚';
  }
  if (diff < 3600000) {
    return `${Math.floor(diff / 60000)}分钟前`;
  }
  if (diff < 86400000) {
    return `${Math.floor(diff / 3600000)}小时前`;
  }
  if (diff < 604800000) {
    return `${Math.floor(diff / 86400000)}天前`;
  }
  const d = new Date(ms);
  return `${d.getMonth() + 1}-${d.getDate()}`;
}

function dayStart(ms: number): number {
  const d = new Date(ms);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
}

function baseName(path: string): string {
  if (path.length === 0) {
    return '';
  }
  const parts: string[] = path.replace(/\\/g, '/').split('/');
  for (let i = parts.length - 1; i >= 0; i--) {
    if (parts[i].length > 0) {
      return parts[i];
    }
  }
  return path;
}

/** 工作区头像用彩虹渐变，和 app icon 的糖果色呼应。 */
const AVATAR_A: string[] = ['#F3596B', '#FF9F43', '#2FBF8F', '#4C8DFF', '#8B5CF6', '#22C3CC'];
const AVATAR_B: string[] = ['#FF8A5B', '#FFD25E', '#5FE0A8', '#8B5CF6', '#E36BFF', '#5B8DFF'];

function avatarIndex(name: string): number {
  let sum: number = 0;
  for (let i = 0; i < name.length; i++) {
    sum += name.charCodeAt(i);
  }
  return sum % AVATAR_A.length;
}

function initialLetter(name: string): string {
  if (name.length === 0) {
    return 'C';
  }
  return name.charAt(0).toUpperCase();
}

class SessionGroup {
  title: string = '';
  items: SessionMeta[] = [];

  constructor(title: string) {
    this.title = title;
  }
}

@Entry
@Component
struct Index {
  @State booted: boolean = false;
  @State baseUrl: string = '';
  @State token: string = '';
  @State code: string = '';
  @State pairing: boolean = false;
  @State loading: boolean = false;
  @State refreshing: boolean = false;
  @State creating: boolean = false;
  @State sessions: SessionMeta[] = [];
  @State workspaces: Workspace[] = [];
  @State error: string = '';
  @State tab: number = 0;
  @State filterTab: number = 0;
  @State query: string = '';
  @State searching: boolean = false;
  @State pinned: string[] = [];

  private tabsCtl: HdsTabsController = new HdsTabsController();

  aboutToAppear(): void {
    this.init();
  }

  onPageShow(): void {
    if (this.booted && this.token.length > 0) {
      this.refreshAll();
    }
  }

  private async init(): Promise<void> {
    try {
      const ctx = getContext(this) as common.Context;
      await settings.load(ctx);
    } catch (e) {
      this.error = '读取本地配置失败';
    }
    this.baseUrl = settings.baseUrl;
    this.token = settings.token;
    this.pinned = settings.pinnedIds;
    this.booted = true;
    if (this.token.length > 0) {
      await this.refreshAll();
    }
  }

  private async refreshAll(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const sessions = await api.sessions();
      this.sessions = sessions.sessions;
      const workspaces = await api.workspaces();
      this.workspaces = workspaces.workspaces;
    } catch (e) {
      this.error = (e as Error).message;
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private async pair(): Promise<void> {
    const url: string = this.baseUrl.trim();
    const code: string = this.code.trim();
    if (url.length === 0 || code.length === 0) {
      this.error = '请填写服务器地址和配对码';
      return;
    }
    this.pairing = true;
    this.error = '';
    settings.baseUrl = url;
    try {
      const resp = await api.pair(code, 'HarmonyOS Phone');
      settings.token = resp.token;
      settings.deviceId = resp.device_id;
      await settings.save();
      this.token = resp.token;
      this.code = '';
      await this.refreshAll();
    } catch (e) {
      this.error = (e as Error).message;
    } finally {
      this.pairing = false;
    }
  }

  private async unpair(): Promise<void> {
    await settings.clearToken();
    this.token = '';
    this.sessions = [];
    this.workspaces = [];
    this.tab = 0;
  }

  private confirmUnpair(): void {
    AlertDialog.show({
      title: '断开配对',
      message: '断开后需要重新输入配对码才能连接。',
      primaryButton: {
        value: '断开',
        fontColor: '#E5484D',
        action: () => {
          this.unpair();
        }
      },
      secondaryButton: {
        value: '取消',
        action: () => {
        }
      }
    });
  }

  private async newSession(workspace: string): Promise<void> {
    if (this.creating) {
      return;
    }
    this.creating = true;
    try {
      const resp = await api.createSession(workspace);
      const params: ChatParams = { id: resp.id, title: '新会话', isNew: true, workspace: workspace };
      router.pushUrl({ url: 'pages/Chat', params: params });
    } catch (e) {
      this.error = (e as Error).message;
    } finally {
      this.creating = false;
    }
  }

  private open(s: SessionMeta): void {
    const title: string = pickText(s.title, pickText(s.preview, s.id));
    const ws: string = baseName(pickText(s.cwd, s.project));
    const params: ChatParams = { id: s.id, title: title, isNew: false, workspace: ws };
    router.pushUrl({ url: 'pages/Chat', params: params });
  }

  private isPinned(id: string): boolean {
    return this.pinned.includes(id);
  }

  private togglePin(id: string): void {
    const next: string[] = [];
    let found: boolean = false;
    for (const p of this.pinned) {
      if (p === id) {
        found = true;
      } else {
        next.push(p);
      }
    }
    if (!found) {
      next.push(id);
    }
    this.pinned = next;
    settings.savePinned(next);
  }

  private filtered(): SessionMeta[] {
    const now: number = Date.now();
    const q: string = this.query.trim().toLowerCase();
    const out: SessionMeta[] = [];
    for (const s of this.sessions) {
      if (this.filterTab === 1 && now - s.updated_at > 604800000) {
        continue;
      }
      if (q.length > 0) {
        const hay: string = [pickText(s.title, ''), pickText(s.preview, ''), pickText(s.project, ''),
          pickText(s.cwd, ''), pickText(s.model, '')].join(' ').toLowerCase();
        if (!hay.includes(q)) {
          continue;
        }
      }
      out.push(s);
    }
    return out;
  }

  private buildGroups(): SessionGroup[] {
    const now: number = Date.now();
    const today: number = dayStart(now);
    const yesterday: number = today - 86400000;
    const weekAgo: number = now - 604800000;
    const gPin = new SessionGroup('置顶');
    const gToday = new SessionGroup('今天');
    const gYesterday = new SessionGroup('昨天');
    const gWeek = new SessionGroup('最近7天');
    const gEarlier = new SessionGroup('更早');
    for (const s of this.filtered()) {
      if (this.isPinned(s.id)) {
        gPin.items.push(s);
        continue;
      }
      const t: number = s.updated_at;
      if (t >= today) {
        gToday.items.push(s);
      } else if (t >= yesterday) {
        gYesterday.items.push(s);
      } else if (t >= weekAgo && this.filterTab === 0) {
        gWeek.items.push(s);
      } else {
        gEarlier.items.push(s);
      }
    }
    const groups: SessionGroup[] = [];
    if (gPin.items.length > 0) {
      groups.push(gPin);
    }
    if (gToday.items.length > 0) {
      groups.push(gToday);
    }
    if (gYesterday.items.length > 0) {
      groups.push(gYesterday);
    }
    if (gWeek.items.length > 0) {
      groups.push(gWeek);
    }
    if (gEarlier.items.length > 0) {
      groups.push(gEarlier);
    }
    return groups;
  }

  // ForEach 的 key 相同就不会重建子组件；分组标题固定时组内新会话会被"冻住"，
  // 所以 key 里带上组内会话 id 与更新时间，成员或内容变化时强制刷新。
  private groupKey(g: SessionGroup): string {
    let key: string = `${g.title}#${g.items.length}`;
    for (const it of g.items) {
      key = `${key}|${it.id}@${it.updated_at}`;
    }
    return key;
  }

  private workspaceLabel(): string {
    if (this.workspaces.length === 1) {
      return this.workspaces[0].name;
    }
    return '全部工作区';
  }

  @Builder
  SetupView() {
    Column({ space: 18 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.message_fill'))
          .fontSize(30)
          .fontColor([Color.White])
      }
      .width(64)
      .height(64)
      .justifyContent(FlexAlign.Center)
      .borderRadius(20)
      .linearGradient({
        angle: 135,
        colors: [['#F3596B', 0], ['#F5B93E', 0.34], ['#2FBF8F', 0.66], ['#8B5CF6', 1]]
      })
      .shadow({ radius: 18, color: '#33F3596B', offsetX: 0, offsetY: 8 })

      Text('RemoteCC')
        .fontSize(32)
        .fontWeight(FontWeight.Bold)
        .fontColor('#22223B')
      Text('连接电脑上的 Claude Code')
        .fontSize(14)
        .fontColor('#6B6B8A')

      Column({ space: 12 }) {
        TextInput({ text: this.baseUrl, placeholder: 'https://你的服务器:8443' })
          .onChange((value: string) => {
            this.baseUrl = value;
          })
          .height(46)
          .backgroundColor('#F7F5FE')
          .borderRadius(14)
          .padding({ left: 14, right: 14 })
        TextInput({ text: this.code, placeholder: '6 位配对码' })
          .onChange((value: string) => {
            this.code = value;
          })
          .type(InputType.Number)
          .maxLength(6)
          .height(46)
          .backgroundColor('#F7F5FE')
          .borderRadius(14)
          .padding({ left: 14, right: 14 })
        Button(this.pairing ? '配对中…' : '配对')
          .width('100%')
          .height(46)
          .borderRadius(23)
          .backgroundColor('#F3596B')
          .linearGradient({
            angle: 90,
            colors: [['#F3596B', 0], ['#F5B93E', 0.34], ['#2FBF8F', 0.67], ['#4C8DFF', 1]]
          })
          .shadow({ radius: 14, color: '#33F3596B', offsetX: 0, offsetY: 6 })
          .enabled(!this.pairing)
          .onClick(() => {
            this.pair();
          })
      }
      .width('100%')
      .padding(16)
      .backgroundColor(Color.White)
      .borderRadius(24)
      .shadow({ radius: 24, color: '#14A78BFA', offsetX: 0, offsetY: 10 })

      if (this.error.length > 0) {
        Text(this.error)
          .fontSize(12)
          .fontColor('#E5484D')
          .width('100%')
          .textAlign(TextAlign.Center)
      }

      Text('配对码显示在电脑端运行 ccbridge serve 的终端里')
        .fontSize(12)
        .fontColor('#8E8EAC')
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ left: 24, right: 24 })
    .backgroundColor('#FDFBFF')
    .linearGradient({
      angle: 160,
      colors: [['#FFF2F8', 0], ['#F7F2FF', 0.45], ['#EFF8FF', 1]]
    })
  }

  @Builder
  WorkspaceMenu() {
    Menu() {
      ForEach(this.workspaces, (w: Workspace) => {
        MenuItem({ content: w.name })
          .onClick(() => {
            this.newSession(w.name);
          })
      }, (w: Workspace) => w.name)
    }
  }

  @Builder
  NewButton() {
    if (this.workspaces.length === 1) {
      Row() {
        SymbolGlyph($r('sys.symbol.plus'))
          .fontSize(20)
          .fontColor([Color.White])
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .borderRadius(19)
      .linearGradient({
        angle: 135,
        colors: [['#F3596B', 0], ['#F5B93E', 0.34], ['#2FBF8F', 0.67], ['#4C8DFF', 1]]
      })
      .shadow({ radius: 10, color: '#40F3596B', offsetX: 0, offsetY: 4 })
      .onClick(() => {
        this.newSession(this.workspaces[0].name);
      })
    } else {
      Row() {
        SymbolGlyph($r('sys.symbol.plus'))
          .fontSize(20)
          .fontColor([Color.White])
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .borderRadius(19)
      .linearGradient({
        angle: 135,
        colors: [['#F3596B', 0], ['#F5B93E', 0.34], ['#2FBF8F', 0.67], ['#4C8DFF', 1]]
      })
      .shadow({ radius: 10, color: '#40F3596B', offsetX: 0, offsetY: 4 })
      .opacity(this.workspaces.length > 0 ? 1 : 0.4)
      .bindMenu(this.WorkspaceMenu)
    }
  }

  @Builder
  GroupHeader(title: string) {
    Text(title)
      .fontSize(13)
      .fontColor('#8E8EAC')
      .width('100%')
      .padding({ left: 6, top: 16, bottom: 8 })
  }

  @Builder
  CardMenu(s: SessionMeta) {
    Menu() {
      MenuItem({ content: this.isPinned(s.id) ? '取消置顶' : '置顶' })
        .onClick(() => {
          this.togglePin(s.id);
        })
      MenuItem({ content: '打开对话' })
        .onClick(() => {
          this.open(s);
        })
    }
  }

  @Builder
  SessionCard(s: SessionMeta) {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        Text(initialLetter(baseName(pickText(s.cwd, s.project))))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .width(46)
          .height(46)
          .textAlign(TextAlign.Center)
          .borderRadius(15)
          .linearGradient({
            angle: 135,
            colors: [
              [AVATAR_A[avatarIndex(baseName(pickText(s.cwd, s.project)))], 0],
              [AVATAR_B[avatarIndex(baseName(pickText(s.cwd, s.project)))], 1]
            ]
          })
          .shadow({
            radius: 8,
            color: '#30' + AVATAR_A[avatarIndex(baseName(pickText(s.cwd, s.project)))].substring(1),
            offsetX: 0,
            offsetY: 3
          })
        if (s.live !== undefined && s.live !== null && s.live.status === 'busy') {
          Circle()
            .width(10)
            .height(10)
            .fill('#2FBF8F')
            .border({ width: 2, color: Color.White })
        }
      }

      Column({ space: 6 }) {
        Row({ space: 5 }) {
          Text(pickText(s.title, pickText(s.preview, s.id.substring(0, 8))))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#23233E')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.isPinned(s.id)) {
            SymbolGlyph($r('sys.symbol.star_fill'))
              .fontSize(12)
              .fontColor(['#F5B93E'])
          }
          Text(timeAgo(s.updated_at))
            .fontSize(11)
            .fontColor('#A2A2C0')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (isText(s.preview) && s.preview !== s.title) {
          Text(s.preview)
            .fontSize(13)
            .lineHeight(19)
            .fontColor('#6B6B8A')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }

        Row({ space: 6 }) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.folder'))
              .fontSize(11)
              .fontColor(['#4C8DFF'])
            Text(pickText(baseName(pickText(s.cwd, '')), pickText(s.project, '未命名项目')))
              .fontSize(11)
              .fontColor('#4C8DFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 110 })
          }
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          .backgroundColor('#EEF4FF')
          .borderRadius(9)

          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.display'))
              .fontSize(11)
              .fontColor(['#2FBF8F'])
            Text(shortModel(pickText(s.model, '')))
              .fontSize(11)
              .fontColor('#2FBF8F')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 120 })
          }
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          .backgroundColor('#F4EFFF')
          .borderRadius(9)
        }
        .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15)
        .fontColor(['#C6C6E0'])
        .alignSelf(ItemAlign.Center)
    }
    .width('100%')
    .padding({ left: 15, right: 12, top: 15, bottom: 15 })
    // 半透明白卡片：底部极光透上来，悬浮玻璃胶囊才有颜色可折射
    .backgroundColor('#D9FFFFFF')
    .borderRadius(20)
    .border({ width: 1, color: '#0AD9D4F5' })
    .shadow({ radius: 14, color: '#10000000', offsetX: 0, offsetY: 4 })
    .alignItems(VerticalAlign.Top)
    .bindContextMenu(this.CardMenu(s), ResponseType.LongPress)
  }

  @Builder
  EmptyView() {
    Column({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.message'))
        .fontSize(42)
        .fontColor(['#BBBBD8'])
      Text(this.query.length > 0 ? '没有匹配的对话' : '暂无对话')
        .fontSize(14)
        .fontColor('#8E8EAC')
    }
    .width('100%')
    .padding({ top: 80 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  SearchBar() {
    Row({ space: 10 }) {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(18)
          .fontColor(['#8E8EAC'])
        TextInput({ text: this.query, placeholder: '搜索对话' })
          .onChange((value: string) => {
            this.query = value;
          })
          .backgroundColor(Color.Transparent)
          .padding(0)
          .height(40)
          .fontSize(15)
          .layoutWeight(1)
      }
      .layoutWeight(1)
      .height(40)
      .padding({ left: 12, right: 12 })
      .backgroundColor(Color.White)
      .borderRadius(20)

      Text('取消')
        .fontSize(14)
        .fontColor('#5B5B7A')
        .onClick(() => {
          this.query = '';
          this.searching = false;
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 2, bottom: 6 })
  }

  @Builder
  FilterTabs() {
    Row({ space: 26 }) {
      Column({ space: 6 }) {
        Text('全部')
          .fontSize(15)
          .fontWeight(this.filterTab === 0 ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.filterTab === 0 ? '#22223B' : '#8E8EAC')
        Row()
          .width(this.filterTab === 0 ? 24 : 0)
          .height(3)
          .borderRadius(2)
          .linearGradient({
            angle: 90,
            colors: [['#F3596B', 0], ['#F5B93E', 0.34], ['#2FBF8F', 0.67], ['#4C8DFF', 1]]
          })
      }
      .onClick(() => {
        this.filterTab = 0;
      })

      Column({ space: 6 }) {
        Text('最近7天')
          .fontSize(15)
          .fontWeight(this.filterTab === 1 ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.filterTab === 1 ? '#22223B' : '#8E8EAC')
        Row()
          .width(this.filterTab === 1 ? 24 : 0)
          .height(3)
          .borderRadius(2)
          .linearGradient({
            angle: 90,
            colors: [['#F3596B', 0], ['#F5B93E', 0.34], ['#2FBF8F', 0.67], ['#4C8DFF', 1]]
          })
      }
      .onClick(() => {
        this.filterTab = 1;
      })
    }
    .width('100%')
    .padding({ left: 18, top: 4, bottom: 6 })
  }

  @Builder
  DialogPage() {
    Column() {
      Row({ space: 8 }) {
        Text('对话')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor('#22223B')
        Row({ space: 5 }) {
          Circle().width(5).height(5).fill('#F3596B')
          Circle().width(5).height(5).fill('#F5B93E')
          Circle().width(5).height(5).fill('#2FBF8F')
          Text(this.workspaceLabel())
            .fontSize(12)
            .fontColor('#6B6B8A')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 120 })
            .margin({ left: 2 })
        }
        .padding({ left: 9, right: 10, top: 5, bottom: 5 })
        .backgroundColor('#FFFFFF')
        .borderRadius(12)
        .border({ width: 1, color: '#0D000000' })

        Blank()

        if (this.loading || this.creating) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color('#8E8EAC')
        }
        Row() {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(19)
            .fontColor([this.searching ? '#F3596B' : '#22223B'])
        }
        .width(38)
        .height(38)
        .justifyContent(FlexAlign.Center)
        .borderRadius(19)
        .backgroundColor(this.searching ? '#F4EFFF' : '#FFFFFF')
        .border({ width: 1, color: this.searching ? '#4DF3596B' : '#0AD9D4F5' })
        .onClick(() => {
          this.searching = !this.searching;
          if (!this.searching) {
            this.query = '';
          }
        })

        this.NewButton()
      }
      .width('100%')
      .padding({ left: 18, right: 12, top: 10, bottom: 2 })

      if (this.searching) {
        this.SearchBar()
      }

      this.FilterTabs()

      if (this.error.length > 0) {
        Text(this.error)
          .fontSize(12)
          .fontColor('#D63A55')
          .width('94%')
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor('#FFF0F4')
          .borderRadius(10)
          .margin({ bottom: 4 })
      }

      Refresh({ refreshing: $$this.refreshing }) {
        Column() {
          if (this.buildGroups().length === 0) {
            this.EmptyView()
          } else {
            List({ space: 12 }) {
              ForEach(this.buildGroups(), (g: SessionGroup) => {
                ListItemGroup({ header: this.GroupHeader(g.title), space: 12 }) {
                  ForEach(g.items, (s: SessionMeta) => {
                    ListItem() {
                      this.SessionCard(s)
                    }
                    .onClick(() => {
                      this.open(s);
                    })
                  }, (s: SessionMeta) => s.id)
                }
              }, (g: SessionGroup) => this.groupKey(g))
            }
            .width('100%')
            .layoutWeight(1)
            // 不给 List 底部留 padding（那会把列表可视区整体抬高），改为在滚动内容末尾追加留白，
            // 卡片就能一直滚到屏幕底部、从悬浮菜单栏下方穿过。
            .padding({ left: 14, right: 14, top: 2 })
            .contentEndOffset(104)
            .scrollBar(BarState.Off)
          }
        }
        .width('100%')
        .height('100%')
      }
      .onRefreshing(() => {
        this.refreshAll();
      })
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    // 背景交给 MainTabs / 根节点，页面本身透明，底栏玻璃才能透出底部光晕
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  @Builder
  InfoRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontColor('#6B6B8A')
      Blank()
      Text(value)
        .fontSize(14)
        .fontColor('#22223B')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '62%' })
    }
    .width('100%')
    .padding({ top: 11, bottom: 11 })
  }

  @Builder
  MinePage() {
    Scroll() {
      Column({ space: 12 }) {
        Text('我的')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor('#22223B')
          .width('100%')
          .padding({ left: 2, top: 2, bottom: 2 })

        Row({ space: 14 }) {
          Image($r('app.media.avatar_user'))
            .width(58)
            .height(58)
            .borderRadius(29)
            .objectFit(ImageFit.Cover)
            .border({ width: 2, color: '#66FFFFFF' })

          Column({ space: 6 }) {
            Text('HarmonyOS Phone')
              .fontSize(18)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
            Row({ space: 5 }) {
              Text('●')
                .fontSize(9)
                .fontColor('#C8FFE6')
              Text(this.token.length > 0 ? '已配对' : '未配对')
                .fontSize(12)
                .fontColor('#EBE3FF')
              Text('·')
                .fontSize(12)
                .fontColor('#99C9BDFF')
              Text(this.token.length > 0 ? settings.deviceId.substring(0, 8) : '—')
                .fontSize(12)
                .fontColor('#EBE3FF')
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          SymbolGlyph($r('sys.symbol.paperplane_fill'))
            .fontSize(24)
            .fontColor(['#B3FFFFFF'])
            .alignSelf(ItemAlign.Center)
        }
        .width('100%')
        .padding(18)
        .borderRadius(24)
        .linearGradient({
          angle: 120,
          colors: [['#F3596B', 0], ['#F5A524', 0.26], ['#2FBF8F', 0.52], ['#4C8DFF', 0.78], ['#8B5CF6', 1]]
        })
        .shadow({ radius: 22, color: '#40F3596B', offsetX: 0, offsetY: 10 })

        Column() {
          this.InfoRow('服务器', settings.baseUrl)
          Divider().color('#EFEDF9')
          this.InfoRow('工作区', `${this.workspaces.length} 个`)
          Divider().color('#EFEDF9')
          this.InfoRow('会话', `${this.sessions.length} 个`)
          Divider().color('#EFEDF9')
          this.InfoRow('连接状态', this.error.length > 0 ? '连接异常' : '正常')
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 2, bottom: 2 })
        .backgroundColor(Color.White)
        .borderRadius(20)
        .shadow({ radius: 16, color: '#0F000000', offsetX: 0, offsetY: 4 })

        Column() {
          Row() {
            Text('刷新数据')
              .fontSize(15)
              .fontColor('#22223B')
            Blank()
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(16)
              .fontColor(['#A2A2C0'])
          }
          .width('100%')
          .padding({ top: 15, bottom: 15 })
          .onClick(() => {
            this.refreshing = true;
            this.refreshAll();
          })

          Divider().color('#EFEDF9')

          Row() {
            Text('断开配对')
              .fontSize(15)
              .fontColor('#E5484D')
            Blank()
          }
          .width('100%')
          .padding({ top: 15, bottom: 15 })
          .onClick(() => {
            this.confirmUnpair();
          })
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 2, bottom: 2 })
        .backgroundColor(Color.White)
        .borderRadius(20)
        .shadow({ radius: 16, color: '#0F000000', offsetX: 0, offsetY: 4 })

        Text('RemoteCC 0.1.0')
          .fontSize(11)
          .fontColor('#A2A2C0')
          .margin({ top: 8 })
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .justifyContent(FlexAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 96 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  @Builder
  NavTab(index: number) {
    NavTabItem({
      selected: this.tab === index,
      iconKind: index,
      label: index === 0 ? '对话' : '我的'
    })
  }

  @Builder
  MainTabs() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 底部的蓝色极光：给悬浮玻璃胶囊提供可折射的颜色，光感才明显
      Column()
        .width('100%')
        .height(320)
        .radialGradient({
          center: ['50%', '100%'],
          radius: 320,
          colors: [['#664C8DFF', 0], ['#004C8DFF', 1]]
        })
        .hitTestBehavior(HitTestMode.None)

      // 右上角冷色光斑：让页面下半段也有颜色，卡片与玻璃一路都能折射到
      Column()
        .width('100%')
        .height('62%')
        .radialGradient({
          center: ['88%', '4%'],
          radius: 380,
          colors: [['#2E1FA9C7', 0], ['#001FA9C7', 1]]
        })
        .hitTestBehavior(HitTestMode.None)

      HdsTabs({ barPosition: BarPosition.End, index: this.tab, controller: this.tabsCtl }) {
        TabContent() {
          this.DialogPage()
        }
        .tabBar(this.NavTab(0))

        TabContent() {
          this.MinePage()
        }
        .tabBar(this.NavTab(1))
      }
      .vertical(false)
      .barHeight(66)
      // 内容延伸到悬浮胶囊下面，胶囊用系统沉浸光感材质（磨砂、折射、按压点光源）
      .barOverlap(true)
      .barFloatingStyle({
        barSideMargin: 16,
        barBottomMargin: 10,
        adaptToHandedness: true,
        // 选中项 / 触摸点光源用品牌蓝，浅色玻璃上白光看不见
        lightColor: '#4C8DFF',
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.IMMERSIVE,
          materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
        }
      })
      .animationDuration(240)
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Transparent)
      .onChange((index: number) => {
        this.tab = index;
      })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (!this.booted) {
        Column() {
          LoadingProgress().width(30).height(30).color('#8E8EAC')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#FDFBFF')
      } else if (this.token.length === 0) {
        this.SetupView()
      } else {
        this.MainTabs()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#FDFBFF')
    .linearGradient({
      angle: 165,
      colors: [['#FFF2F8', 0], ['#F8F3FF', 0.4], ['#DDE9FF', 1]]
    })
  }
}
