import { ChatMessage, ImageRef } from '../model/ChatMessage';
import { ToolItem } from '../model/ToolItem';
import { MdView } from './MdView';
import { ChatImage } from './ChatImage';

interface ToolInput {
  command?: string;
  file_path?: string;
  path?: string;
  pattern?: string;
  query?: string;
  url?: string;
  description?: string;
}

function clip(value: string, max: number): string {
  return value.length > max ? value.substring(0, max) + '…' : value;
}

function toolSummary(tool: ToolItem): string {
  if (tool.detail.length === 0) {
    return '';
  }
  try {
    const input = JSON.parse(tool.detail) as ToolInput;
    let value: string = '';
    if (input.command !== undefined) {
      value = input.command;
    } else if (input.file_path !== undefined) {
      value = input.file_path;
    } else if (input.path !== undefined) {
      value = input.path;
    } else if (input.pattern !== undefined) {
      value = input.pattern;
    } else if (input.query !== undefined) {
      value = input.query;
    } else if (input.url !== undefined) {
      value = input.url;
    } else if (input.description !== undefined) {
      value = input.description;
    }
    if (value.length > 0) {
      return clip(value, 48);
    }
  } catch (e) {
    // 非 JSON 输入，直接显示原文
  }
  return clip(tool.detail, 48);
}

function pad2(v: number): string {
  return (v < 10 ? '0' : '') + v;
}

function fmtTime(ts: string): string {
  if (ts.length === 0) {
    return '';
  }
  const d = new Date(ts);
  if (isNaN(d.getTime())) {
    return '';
  }
  const hm: string = `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
  const now = new Date();
  if (d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() &&
    d.getDate() === now.getDate()) {
    return hm;
  }
  return `${d.getMonth() + 1}-${d.getDate()} ${hm}`;
}

@Component
export struct MessageView {
  @ObjectLink msg: ChatMessage;
  @Prop sessionId: string = '';
  @State private showThinking: boolean = false;
  @State private expanded: number = -1;

  @Builder
  AgentAvatar() {
    Image($r('app.media.avatar_agent'))
      .width(32)
      .height(32)
      .borderRadius(16)
      .border({ width: 0.5, color: '#14000000' })
      .objectFit(ImageFit.Cover)
  }

  @Builder
  UserAvatar() {
    Image($r('app.media.avatar_user'))
      .width(32)
      .height(32)
      .borderRadius(16)
      .border({ width: 0.5, color: '#14000000' })
      .objectFit(ImageFit.Cover)
  }

  @Builder
  ToolList() {
    Column({ space: 6 }) {
      ForEach(this.msg.tools, (tool: ToolItem, idx: number) => {
        Column() {
          Row({ space: 7 }) {
            SymbolGlyph($r('sys.symbol.wrench_and_screwdriver_fill'))
              .fontSize(13)
              .fontColor([tool.isError ? '#E5484D' : '#5B5B7A'])
            Text(tool.name)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor('#3F3F60')
            if (toolSummary(tool).length > 0) {
              Text(toolSummary(tool))
                .fontSize(11)
                .fontColor('#8E8EAC')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            } else {
              Blank()
            }
            Text(this.expanded === idx ? '▴' : '▾')
              .fontSize(10)
              .fontColor('#8E8EAC')
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .onClick(() => {
            this.expanded = this.expanded === idx ? -1 : idx;
          })

          if (this.expanded === idx) {
            Column({ space: 6 }) {
              if (tool.detail.length > 0) {
                Text('参数')
                  .fontSize(10)
                  .fontColor('#8E8EAC')
                  .width('100%')
                Text(tool.detail)
                  .fontFamily('monospace')
                  .fontSize(11)
                  .lineHeight(17)
                  .fontColor('#3F3F60')
                  .width('100%')
                  .padding(8)
                  .backgroundColor('#FFFFFF')
                  .borderRadius(7)
                  .copyOption(CopyOptions.LocalDevice)
              }
              if (tool.result.length > 0) {
                Text(tool.isError ? '错误输出' : '输出')
                  .fontSize(10)
                  .fontColor(tool.isError ? '#E5484D' : '#8E8EAC')
                  .width('100%')
                Text(clip(tool.result, 4000))
                  .fontFamily('monospace')
                  .fontSize(11)
                  .lineHeight(17)
                  .fontColor(tool.isError ? '#D63A55' : '#3F3F60')
                  .width('100%')
                  .padding(8)
                  .backgroundColor('#FFFFFF')
                  .borderRadius(7)
                  .copyOption(CopyOptions.LocalDevice)
              }
            }
            .width('100%')
            .padding({ left: 10, right: 10, bottom: 10 })
          }
        }
        .width('100%')
        .backgroundColor('#F7F5FF')
        .borderRadius(12)
        .border({ width: 1, color: '#0D000000' })
        .clip(true)
      }, (tool: ToolItem, idx: number) => `${idx}_${tool.id}_${tool.name}`)
    }
    .width('100%')
  }

  @Builder
  Thinking() {
    Column() {
      Row({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.lightbulb_fill'))
          .fontSize(12)
          .fontColor(['#D9568E'])
        Text(this.showThinking ? '收起思考过程' : '思考过程')
          .fontSize(11)
          .fontColor('#B95C86')
        Blank()
        Text(this.showThinking ? '▴' : '▾')
          .fontSize(11)
          .fontColor('#B95C86')
      }
      .width('100%')
      .onClick(() => {
        this.showThinking = !this.showThinking;
      })

      if (this.showThinking) {
        Text(this.msg.thinking)
          .fontSize(12)
          .lineHeight(19)
          .fontColor('#7C6A78')
          .width('100%')
          .padding({ top: 6 })
          .copyOption(CopyOptions.LocalDevice)
      }
    }
    .width('100%')
    .backgroundColor('#FFF4F8')
    .borderRadius(12)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
  }

  @Builder
  Images() {
    Column({ space: 6 }) {
      ForEach(this.msg.images, (img: ImageRef) => {
        ChatImage({
          sessionId: this.sessionId,
          msgId: img.msgId.length > 0 ? img.msgId : this.msg.id,
          index: img.index
        })
      }, (img: ImageRef) => `${img.index}`)
    }
    .alignItems(HorizontalAlign.End)
  }

  @Builder
  UserBubble() {
    Column({ space: 5 }) {
      if (this.msg.images.length > 0) {
        this.Images()
      }
      if (this.msg.thumb !== null) {
        Image(this.msg.thumb)
          .width(180)
          .height(180)
          .objectFit(ImageFit.Cover)
          .borderRadius(14)
      }
      if (this.msg.text.length > 0) {
        Text(this.msg.text)
          .fontSize(15)
          .lineHeight(23)
          .fontColor(Color.White)
          .borderRadius({ topLeft: 20, topRight: 20, bottomLeft: 20, bottomRight: 6 })
          .padding({ left: 14, right: 14, top: 10, bottom: 10 })
          .linearGradient({
            angle: 120,
            colors: [['#F3596B', 0], ['#F0703C', 0.55], ['#E5484D', 1]]
          })
          .copyOption(CopyOptions.LocalDevice)
      }
      if (!this.msg.hideTime && fmtTime(this.msg.ts).length > 0) {
        Text(fmtTime(this.msg.ts) + (this.msg.cost > 0 ? ` · $${this.msg.cost.toFixed(4)}` : ''))
          .fontSize(10)
          .fontColor('#A2A2C0')
          .padding({ right: 4 })
      }
    }
    .alignItems(HorizontalAlign.End)
    .constraintSize({ maxWidth: '100%' })
  }

  build() {
    Row({ space: 8 }) {
      if (this.msg.role === 'user') {
        Column() {
          this.UserBubble()
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.End)

        if (this.msg.hideAvatar) {
          Blank().width(32)
        } else {
          this.UserAvatar()
        }
      } else {
        if (this.msg.hideAvatar) {
          Blank().width(32)
        } else {
          this.AgentAvatar()
        }

        Column({ space: 8 }) {
          if (this.msg.thinking.length > 0) {
            this.Thinking()
          }

          if (this.msg.tools.length > 0) {
            this.ToolList()
          }

          if (this.msg.images.length > 0) {
            this.Images()
          }

          if (this.msg.text.length > 0) {
            MdView({ text: this.msg.text })
              .width('100%')
          }

          if (this.msg.streaming && this.msg.text.length === 0) {
            Row({ space: 7 }) {
              LoadingProgress()
                .width(16)
                .height(16)
                .color('#8E8EAC')
              Text('正在思考…')
                .fontSize(13)
                .fontColor('#8E8EAC')
            }
          }

          if (this.msg.error && this.msg.text.length === 0) {
            Text('请求失败')
              .fontSize(13)
              .fontColor('#E5484D')
          }

          if (!this.msg.hideTime && fmtTime(this.msg.ts).length > 0) {
            Text(fmtTime(this.msg.ts) + (this.msg.cost > 0 ? ` · $${this.msg.cost.toFixed(4)}` : ''))
              .fontSize(10)
              .fontColor('#A2A2C0')
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }
}
