import { router } from '@kit.ArkUI';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { api } from '../common/Api';
import { VoiceInput } from '../common/Speech';
import { ChatMessage, ImageRef } from '../model/ChatMessage';
import { Attachment, pickImage } from '../model/Attachment';
import { ToolItem } from '../model/ToolItem';
import { ChatParams, ImageInput, isText, MsgBlock, pickText, shortModel, TurnEvent } from '../model/Types';
import { MessageView } from '../components/MessageView';

/** 历史里的图片说明文本（"[Image: original 1216x2688, ...]"）不单独展示。 */
function isImageCaption(text: string): boolean {
  const s: string = text.trim();
  return s.startsWith('[Image: original ') && s.endsWith(']');
}

@Entry
@Component
struct Chat {
  @State messages: ChatMessage[] = [];
  @State attachments: Attachment[] = [];
  @State input: string = '';
  @State streaming: boolean = false;
  @State listening: boolean = false;
  @State title: string = '会话';
  @State subtitle: string = '';
  @State error: string = '';
  @State loading: boolean = false;
  @State atTop: boolean = false;
  @State atBottom: boolean = true;
  @State private micLit: boolean = false;

  private sessionId: string = '';
  private isNew: boolean = false;
  private workspace: string = '';
  private model: string = '';
  private turnId: string = '';
  private req: http.HttpRequest | null = null;
  private voice: VoiceInput = new VoiceInput();
  private scroller: Scroller = new Scroller();
  private scrollTimer: number = -1;
  private blinkTimer: number = -1;

  aboutToAppear(): void {
    const params: ChatParams | undefined = router.getParams() as ChatParams | undefined;
    if (params !== undefined && params !== null) {
      this.sessionId = params.id;
      this.title = params.title;
      this.isNew = params.isNew;
      this.workspace = pickText(params.workspace, '');
      this.subtitle = this.workspace;
    }
    if (!this.isNew) {
      this.loadHistory();
      this.refreshTitle();
    }
  }

  aboutToDisappear(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    this.stopBlink();
    this.voice.shutdown();
  }

  /** 聆听时麦克风呼吸闪烁，不再弹提示条。 */
  private startBlink(): void {
    if (this.blinkTimer >= 0) {
      return;
    }
    this.micLit = true;
    this.blinkTimer = setInterval(() => {
      this.micLit = !this.micLit;
    }, 620);
  }

  private stopBlink(): void {
    if (this.blinkTimer >= 0) {
      clearInterval(this.blinkTimer);
      this.blinkTimer = -1;
    }
    this.micLit = false;
  }

  private async ensureMicPermission(): Promise<boolean> {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const manager = abilityAccessCtrl.createAtManager();
    const result = await manager.requestPermissionsFromUser(ctx, ['ohos.permission.MICROPHONE']);
    return result.authResults.length > 0 && result.authResults[0] === 0;
  }

  private async toggleVoice(): Promise<void> {
    if (this.listening) {
      this.voice.stop();
      this.listening = false;
      this.stopBlink();
      return;
    }
    try {
      if (!(await this.ensureMicPermission())) {
        this.error = '需要麦克风权限才能语音输入';
        return;
      }
      // 点下即进入闪烁状态，识别引擎启动失败时再回退
      this.listening = true;
      this.startBlink();
      await this.voice.start((text: string) => {
        this.input = this.input + text;
      }, (listening: boolean) => {
        this.listening = listening;
        if (listening) {
          this.startBlink();
        } else {
          this.stopBlink();
        }
      }, (message: string) => {
        this.error = message;
        this.listening = false;
        this.stopBlink();
      });
    } catch (e) {
      this.error = (e as Error).message;
      this.listening = false;
      this.stopBlink();
    }
  }

  private async loadHistory(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const resp = await api.messages(this.sessionId);
      const list: ChatMessage[] = [];
      const toolById: Map<string, ToolItem> = new Map();
      let toolSeq: number = 0;
      let prevRole: string = '';
      let prevMs: number = 0;
      for (const m of resp.messages) {
        if (m.sidechain) {
          continue;
        }
        if (m.role !== 'user' && m.role !== 'assistant') {
          continue;
        }
        const cm = new ChatMessage();
        cm.id = m.uuid;
        cm.role = m.role;
        cm.ts = m.ts !== undefined && m.ts !== null ? m.ts : '';
        let text: string = '';
        for (const b of m.blocks) {
          if (b.kind === 'text' && b.text !== undefined) {
            if (!isImageCaption(b.text)) {
              text += b.text;
            }
          } else if (b.kind === 'thinking' && b.thinking !== undefined) {
            cm.thinking += b.thinking;
          } else if (b.kind === 'tool_use' && b.name !== undefined) {
            const tool = new ToolItem();
            toolSeq++;
            tool.id = b.id !== undefined && b.id !== null ? b.id : `hist_${toolSeq}`;
            tool.name = b.name;
            tool.detail = b.input !== undefined && b.input !== null ? JSON.stringify(b.input) : '';
            cm.tools.push(tool);
            toolById.set(tool.id, tool);
          } else if (b.kind === 'tool_result') {
            const key: string = b.tool_use_id !== undefined && b.tool_use_id !== null ? b.tool_use_id : '';
            const tool: ToolItem | undefined = toolById.get(key);
            if (tool !== undefined) {
              tool.result = b.content !== undefined && b.content !== null ? b.content : '';
              tool.isError = b.is_error === true;
            }
          } else if (b.kind === 'image') {
            const ref = new ImageRef();
            ref.msgId = cm.id;
            ref.index = b.index !== undefined && b.index !== null ? b.index : cm.images.length;
            ref.mediaType = b.media_type !== undefined && b.media_type !== null ? b.media_type : 'image/png';
            cm.images.push(ref);
          }
        }
        cm.text = text;
        if (cm.text.length > 0 || cm.thinking.length > 0 || cm.tools.length > 0 ||
          cm.images.length > 0) {
          const tsMs: number = cm.ts.length > 0 ? new Date(cm.ts).getTime() : 0;
          if (cm.role === 'assistant' && prevRole === 'assistant' && prevMs > 0 && tsMs > 0 &&
            tsMs - prevMs < 60000) {
            cm.hideAvatar = true;
            cm.hideTime = true;
          }
          list.push(cm);
          prevRole = cm.role;
          if (tsMs > 0) {
            prevMs = tsMs;
          }
        }
      }
      this.messages = list;
      this.scrollToBottom();
    } catch (e) {
      this.error = (e as Error).message;
    } finally {
      this.loading = false;
    }
  }

  private setModel(m: string): void {
    this.model = m;
    this.subtitle = this.workspace.length > 0 ? `${this.workspace} · ${shortModel(m)}` : shortModel(m);
  }

  private async refreshTitle(): Promise<void> {
    try {
      const detail = await api.sessionDetail(this.sessionId);
      if (isText(detail.session.title)) {
        this.title = detail.session.title as string;
      }
      if (isText(detail.session.model)) {
        this.setModel(detail.session.model as string);
      }
    } catch (e) {
      // 标题刷新失败不影响对话
    }
  }

  private async pick(): Promise<void> {
    try {
      const picked = await pickImage();
      if (picked !== null) {
        this.attachments.push(picked);
      }
    } catch (e) {
      this.error = (e as Error).message;
    }
  }

  private canSend(): boolean {
    return this.streaming || this.input.trim().length > 0 || this.attachments.length > 0;
  }

  private send(): void {
    const text: string = this.input.trim();
    if ((text.length === 0 && this.attachments.length === 0) || this.streaming) {
      return;
    }
    const images: ImageInput[] = [];
    let firstThumb: image.PixelMap | null = null;
    for (const a of this.attachments) {
      if (firstThumb === null) {
        firstThumb = a.thumb;
      }
      images.push(a.toInput());
    }
    this.attachments = [];
    this.input = '';
    this.error = '';
    this.turnId = '';

    const userMsg = new ChatMessage();
    userMsg.id = `u_${Date.now()}`;
    userMsg.role = 'user';
    userMsg.text = text;
    userMsg.thumb = firstThumb;
    userMsg.ts = new Date().toISOString();

    const am = new ChatMessage();
    am.id = `a_${Date.now()}`;
    am.role = 'assistant';
    am.ts = new Date().toISOString();
    am.streaming = true;

    this.messages.push(userMsg);
    this.messages.push(am);
    this.streaming = true;
    this.scrollToBottom();
    this.getUIContext().getFocusController().clearFocus();

    this.req = api.streamTurn(this.sessionId, text, images, this.model, {
      onEvent: (ev: TurnEvent) => {
        this.handleEvent(ev, am);
      },
      onError: (msg: string) => {
        this.error = msg;
        am.streaming = false;
        am.error = true;
        if (am.text.length === 0) {
          am.text = msg;
        }
        this.streaming = false;
        this.req = null;
      },
      onEnd: () => {
        am.streaming = false;
        this.streaming = false;
        this.req = null;
        this.refreshTitle();
      }
    });
  }

  private handleEvent(ev: TurnEvent, am: ChatMessage): void {
    if (ev.type === 'turn_started') {
      if (ev.turn_id !== undefined) {
        this.turnId = ev.turn_id;
      }
      if (isText(ev.model)) {
        this.setModel(ev.model as string);
      }
    } else if (ev.type === 'init') {
      if (isText(ev.model)) {
        this.setModel(ev.model as string);
      }
    } else if (ev.type === 'delta') {
      if (ev.text !== undefined && ev.text !== null) {
        am.text += ev.text;
        this.scrollToBottom();
      }
    } else if (ev.type === 'thinking_delta') {
      if (ev.text !== undefined && ev.text !== null) {
        am.thinking += ev.text;
      }
    } else if (ev.type === 'tool_start') {
      if (ev.name !== undefined && ev.name !== null) {
        const tool = new ToolItem();
        tool.id = ev.id !== undefined && ev.id !== null ? ev.id : `live_${am.tools.length}`;
        tool.name = ev.name;
        tool.detail = ev.input !== undefined && ev.input !== null ? JSON.stringify(ev.input) : '';
        am.tools.push(tool);
        this.scrollToBottom();
      }
    } else if (ev.type === 'tool_end') {
      if (ev.id !== undefined && ev.id !== null) {
        for (const tool of am.tools) {
          if (tool.id === ev.id) {
            tool.result = ev.preview !== undefined && ev.preview !== null ? ev.preview : '';
            tool.isError = ev.is_error === true;
            break;
          }
        }
      }
    } else if (ev.type === 'assistant_done') {
      this.mergeToolBlocks(am, ev.blocks);
    } else if (ev.type === 'turn_done') {
      am.streaming = false;
      if (ev.status === 'cancelled') {
        this.error = '已停止';
      } else if (ev.status === 'error') {
        am.error = true;
        const message: string = isText(ev.error) ? ev.error as string : '回合失败';
        this.error = message;
        if (am.text.length === 0) {
          am.text = message;
        }
      } else if (isText(ev.result) && am.text.length === 0) {
        am.text = ev.result as string;
      }
      if (ev.cost_usd !== undefined && ev.cost_usd !== null) {
        am.cost = ev.cost_usd;
      }
      this.streaming = false;
      this.scrollToBottom();
    } else if (ev.type === 'error') {
      if (isText(ev.message)) {
        this.error = ev.message as string;
      }
    }
  }

  private mergeToolBlocks(am: ChatMessage, blocks: MsgBlock[] | undefined): void {
    if (blocks === undefined) {
      return;
    }
    for (const b of blocks) {
      if (b.kind !== 'tool_use' || b.name === undefined) {
        continue;
      }
      const id: string = b.id !== undefined && b.id !== null ? b.id : '';
      let exists: boolean = false;
      for (const tool of am.tools) {
        if (id.length > 0 && tool.id === id) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        const tool = new ToolItem();
        tool.id = id.length > 0 ? id : `done_${am.tools.length}`;
        tool.name = b.name;
        tool.detail = b.input !== undefined && b.input !== null ? JSON.stringify(b.input) : '';
        am.tools.push(tool);
      }
    }
  }

  private stop(): void {
    if (this.turnId.length > 0) {
      api.cancelTurn(this.turnId).catch((e: Error) => {
        // 回合可能刚好结束
      });
    }
    if (this.req !== null) {
      this.req.destroy();
      this.req = null;
    }
    this.streaming = false;
    if (this.messages.length > 0) {
      const last = this.messages[this.messages.length - 1];
      last.streaming = false;
    }
    this.scrollToBottom();
  }

  private scrollToBottom(): void {
    if (this.scrollTimer >= 0) {
      return;
    }
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1;
      this.scroller.scrollEdge(Edge.Bottom);
    }, 100);
  }

  @Builder
  MoreMenu() {
    Menu() {
      MenuItem({ content: '刷新标题' })
        .onClick(() => {
          this.refreshTitle();
        })
      MenuItem({ content: '返回会话列表' })
        .onClick(() => {
          router.back();
        })
    }
  }

  @Builder
  Header() {
    Row({ space: 8 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(22)
          .fontColor(['#22223B'])
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .borderRadius(19)
      .backgroundColor('#FFFFFF')
      .border({ width: 1, color: '#0AD9D4F5' })
      .onClick(() => {
        router.back();
      })

      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor('#23233E')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .textAlign(TextAlign.Start)
        Row({ space: 5 }) {
          Text('●')
            .fontSize(8)
            .fontColor(this.streaming ? '#D97706' : '#2FBF8F')
          Text(this.subtitle.length > 0 ? `${this.subtitle} · ${this.streaming ? '生成中' : '已连接'}` :
            (this.streaming ? '生成中' : '已连接'))
            .fontSize(11)
            .fontColor('#8E8EAC')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row() {
        Text('···')
          .fontSize(20)
          .fontColor('#22223B')
          .fontWeight(FontWeight.Bold)
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .borderRadius(19)
      .backgroundColor('#FFFFFF')
      .border({ width: 1, color: '#0AD9D4F5' })
      .bindMenu(this.MoreMenu)
    }
    .width('100%')
    .padding({ left: 10, right: 12, top: 8, bottom: 6 })
  }

  @Builder
  AttachmentsPreview() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(this.attachments, (a: Attachment) => {
        Stack({ alignContent: Alignment.TopEnd }) {
          if (a.thumb !== null) {
            Image(a.thumb)
              .width(62)
              .height(62)
              .borderRadius(10)
              .objectFit(ImageFit.Cover)
          }
          Text('×')
            .fontSize(12)
            .fontColor(Color.White)
            .textAlign(TextAlign.Center)
            .width(18)
            .height(18)
            .borderRadius(9)
            .backgroundColor('#99000000')
            .onClick(() => {
              this.attachments = this.attachments.filter((x: Attachment) => x.id !== a.id);
            })
        }
        .margin({ right: 8, bottom: 6 })
      }, (a: Attachment) => a.id)
    }
    .width('100%')
  }

  @Builder
  JumpButton(toTop: boolean) {
    Row() {
      SymbolGlyph(toTop ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
        .fontSize(18)
        .fontColor(['#5B5B7A'])
    }
    .width(36)
    .height(36)
    .justifyContent(FlexAlign.Center)
    .borderRadius(18)
    .backgroundColor('#FFFFFF')
    .border({ width: 1, color: '#0D000000' })
    .shadow({ radius: 10, color: '#1A000000', offsetX: 0, offsetY: 3 })
    .onClick(() => {
      this.scroller.scrollEdge(toTop ? Edge.Top : Edge.Bottom);
    })
  }

  @Builder
  InputBar() {
    Column({ space: 8 }) {
      if (this.attachments.length > 0) {
        this.AttachmentsPreview()
      }

      Row({ space: 9 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(20)
            .fontColor(['#F3596B'])
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#FFF0F4')
        .border({ width: 1, color: '#1AF3596B' })
        .borderRadius(20)
        .onClick(() => {
          this.pick();
        })

        Row({ space: 4 }) {
          TextArea({ text: this.input, placeholder: this.listening ? '正在聆听…' : '发送消息…' })
            .onChange((value: string) => {
              this.input = value;
            })
            .fontSize(15)
            .fontColor('#22223B')
            .placeholderColor(this.listening ? '#2FBF8F' : '#A2A2C0')
            .layoutWeight(1)
            .constraintSize({ maxHeight: 96 })
            .backgroundColor(Color.Transparent)
            .borderRadius(0)
            .padding({ left: 0, right: 0, top: 8, bottom: 8 })

          Row() {
            SymbolGlyph(this.listening ? $r('sys.symbol.mic_fill') : $r('sys.symbol.mic'))
              .fontSize(20)
              .fontColor([this.listening ? Color.White : '#6B6B8A'])
          }
          .width(34)
          .height(34)
          .justifyContent(FlexAlign.Center)
          .borderRadius(17)
          .backgroundColor(this.listening ? (this.micLit ? '#2FBF8F' : '#8ADFC7') : '#00000000')
          .shadow(this.listening && this.micLit ? { radius: 12, color: '#662FBF8F', offsetX: 0, offsetY: 0 } :
            { radius: 0, color: '#00000000' })
          .scale({ x: this.listening && this.micLit ? 1.08 : 1, y: this.listening && this.micLit ? 1.08 : 1 })
          .animation({ duration: 340, curve: Curve.EaseInOut })
          .onClick(() => {
            this.toggleVoice();
          })
        }
        .layoutWeight(1)
        .constraintSize({ minHeight: 44, maxHeight: 110 })
        .padding({ left: 16, right: 6 })
        .backgroundColor('#FFFFFF')
        .border({ width: 1, color: this.listening ? '#332FBF8F' : '#0DF3596B' })
        .borderRadius(22)

        Row() {
          if (this.streaming) {
            SymbolGlyph($r('sys.symbol.stop_circle_fill'))
              .fontSize(20)
              .fontColor([Color.White])
          } else {
            SymbolGlyph($r('sys.symbol.arrow_up'))
              .fontSize(20)
              .fontColor([this.canSend() ? Color.White : '#8E8EAC'])
          }
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .borderRadius(20)
        .backgroundColor(this.canSend() ? '#F3596B' : '#E9E6F6')
        .linearGradient({
          angle: 135,
          colors: [['#F3596B', 0], ['#F5B93E', 0.34], ['#2FBF8F', 0.67], ['#4C8DFF', 1]]
        })
        .opacity(this.canSend() ? 1 : 0.35)
        .shadow(this.canSend() ? { radius: 10, color: '#40F3596B', offsetX: 0, offsetY: 3 } :
          { radius: 0, color: '#00000000' })
        .onClick(() => {
          if (this.streaming) {
            this.stop();
          } else {
            this.send();
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 12 })
    .backgroundColor('#FFFFFF')
    .borderRadius({ topLeft: 24, topRight: 24 })
    .shadow({ radius: 16, color: '#0D000000', offsetX: 0, offsetY: -2 })
  }

  build() {
    Column() {
      this.Header()

      if (this.loading) {
        Row() {
          LoadingProgress().width(22).height(22).color('#8E8EAC')
        }
        .justifyContent(FlexAlign.Center)
        .padding(20)
        .width('100%')
      }

      Stack({ alignContent: Alignment.BottomEnd }) {
        List({ scroller: this.scroller, space: 14 }) {
          ForEach(this.messages, (m: ChatMessage) => {
            ListItem() {
              MessageView({ msg: m, sessionId: this.sessionId })
            }
          }, (m: ChatMessage) => m.id)
        }
        .width('100%')
        .height('100%')
        .padding({ left: 18, right: 18, top: 12, bottom: 12 })
        .scrollBar(BarState.Off)
        .onScrollIndex((start: number, end: number) => {
          this.atTop = start <= 0;
          this.atBottom = end >= this.messages.length - 2;
        })

        Column({ space: 8 }) {
          if (!this.atTop) {
            this.JumpButton(true)
          }
          if (!this.atBottom) {
            this.JumpButton(false)
          }
        }
        .margin({ right: 14, bottom: 14 })
      }
      .layoutWeight(1)
      .width('100%')

      if (this.error.length > 0 && !this.streaming) {
        Row({ space: 8 }) {
          Text(this.error)
            .fontSize(12)
            .fontColor('#D63A55')
            .layoutWeight(1)
            .maxLines(2)
          Text('×')
            .fontSize(16)
            .fontColor('#D63A55')
            .onClick(() => {
              this.error = '';
            })
        }
        .width('92%')
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor('#FFF0F4')
        .borderRadius(10)
        .margin({ bottom: 4 })
      }

      this.InputBar()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#FCFBFF')
    .linearGradient({
      angle: 180,
      colors: [['#FFF7FB', 0], ['#FAF7FF', 0.5], ['#F4F8FF', 1]]
    })
  }
}
