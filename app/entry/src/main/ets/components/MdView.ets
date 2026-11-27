import { pasteboard } from '@kit.BasicServicesKit';

function isTableSeparator(line: string): boolean {
  const s: string = line.trim();
  if (s.length < 3 || !s.includes('-')) {
    return false;
  }
  for (let i = 0; i < s.length; i++) {
    const c: string = s.charAt(i);
    if (c !== '|' && c !== '-' && c !== ':' && c !== ' ') {
      return false;
    }
  }
  return true;
}

export function tableCells(row: string): string[] {
  let s: string = row.trim();
  if (s.startsWith('|')) {
    s = s.substring(1);
  }
  if (s.endsWith('|')) {
    s = s.substring(0, s.length - 1);
  }
  return s.split('|').map((cell: string) => cell.trim());
}

export class MdSeg {
  text: string = '';
  bold: boolean = false;
  code: boolean = false;

  constructor(text: string, bold: boolean, code: boolean) {
    this.text = text;
    this.bold = bold;
    this.code = code;
  }
}

export class MdBlock {
  kind: string = 'p';
  text: string = '';
  level: number = 0;
  lang: string = '';
  marker: string = '';

  constructor(kind: string, text: string) {
    this.kind = kind;
    this.text = text;
  }
}

/** 轻量 Markdown 解析：标题、列表、引用、代码块、分隔线、粗体与行内代码。 */
export function parseMarkdown(src: string): MdBlock[] {
  const blocks: MdBlock[] = [];
  const lines: string[] = src.split('\n');
  let para: string[] = [];
  let i: number = 0;

  const flushPara = (): void => {
    if (para.length > 0) {
      blocks.push(new MdBlock('p', para.join('\n')));
      para = [];
    }
  };

  while (i < lines.length) {
    const line: string = lines[i].trimEnd();

    if (line.startsWith('|') && i + 1 < lines.length && isTableSeparator(lines[i + 1])) {
      flushPara();
      const rows: string[] = [];
      rows.push(line);
      i += 2;
      while (i < lines.length && lines[i].trim().startsWith('|')) {
        rows.push(lines[i].trim());
        i++;
      }
      blocks.push(new MdBlock('table', rows.join('\n')));
      continue;
    }

    if (line.startsWith('```')) {
      flushPara();
      const lang: string = line.substring(3).trim();
      i++;
      const code: string[] = [];
      while (i < lines.length && !lines[i].trimEnd().startsWith('```')) {
        code.push(lines[i]);
        i++;
      }
      if (i < lines.length) {
        i++;
      }
      const block = new MdBlock('code', code.join('\n'));
      block.lang = lang;
      blocks.push(block);
      continue;
    }

    if (line.length === 0) {
      flushPara();
      i++;
      continue;
    }

    let hashes: number = 0;
    while (hashes < line.length && line.charAt(hashes) === '#') {
      hashes++;
    }
    if (hashes >= 1 && hashes <= 6 && line.charAt(hashes) === ' ') {
      flushPara();
      const block = new MdBlock('h', line.substring(hashes + 1).trim());
      block.level = hashes;
      blocks.push(block);
      i++;
      continue;
    }

    if (line === '---' || line === '***' || line === '___') {
      flushPara();
      blocks.push(new MdBlock('hr', ''));
      i++;
      continue;
    }

    if (line.startsWith('> ')) {
      flushPara();
      blocks.push(new MdBlock('quote', line.substring(2)));
      i++;
      continue;
    }

    if (line.startsWith('- ') || line.startsWith('* ') || line.startsWith('+ ')) {
      flushPara();
      const block = new MdBlock('li', line.substring(2));
      block.marker = '•';
      blocks.push(block);
      i++;
      continue;
    }

    let digits: number = 0;
    while (digits < line.length) {
      const c: number = line.charCodeAt(digits);
      if (c < 48 || c > 57) {
        break;
      }
      digits++;
    }
    if (digits > 0 && line.charAt(digits) === '.' && line.charAt(digits + 1) === ' ') {
      flushPara();
      const block = new MdBlock('li', line.substring(digits + 2));
      block.marker = line.substring(0, digits + 1);
      blocks.push(block);
      i++;
      continue;
    }

    para.push(line);
    i++;
  }
  flushPara();
  return blocks;
}

/** 拆分行内 **粗体** 与 `代码`。 */
export function inlineSegments(text: string): MdSeg[] {
  const segs: MdSeg[] = [];
  let buf: string = '';
  let bold: boolean = false;
  let code: boolean = false;
  let i: number = 0;

  const flush = (): void => {
    if (buf.length > 0) {
      segs.push(new MdSeg(buf, bold, code));
      buf = '';
    }
  };

  while (i < text.length) {
    if (text.startsWith('**', i)) {
      flush();
      bold = !bold;
      i += 2;
      continue;
    }
    if (text.charAt(i) === '`') {
      flush();
      code = !code;
      i++;
      continue;
    }
    buf += text.charAt(i);
    i++;
  }
  flush();
  return segs;
}

@Component
export struct MdView {
  @Prop @Watch('onTextChanged') text: string = '';
  @State private blocks: MdBlock[] = [];
  @State private copied: number = -1;

  aboutToAppear(): void {
    this.blocks = parseMarkdown(this.text);
  }

  onTextChanged(): void {
    this.blocks = parseMarkdown(this.text);
  }

  private copyCode(idx: number, code: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, code);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.copied = idx;
        setTimeout(() => {
          if (this.copied === idx) {
            this.copied = -1;
          }
        }, 1500);
      }).catch(() => {
      });
    } catch (e) {
      // 剪贴板不可用时忽略
    }
  }

  @Builder
  InlineText(content: string) {
    Text() {
      ForEach(inlineSegments(content), (seg: MdSeg, idx: number) => {
        Span(seg.text)
          .fontWeight(seg.bold ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(seg.code ? '#7C4DFF' : '#22223B')
          .fontFamily(seg.code ? 'monospace' : 'HarmonyOS Sans')
          .fontSize(seg.code ? 14 : 16)
          .textBackgroundStyle(seg.code ? { color: '#F1ECFF', radius: 4 } : { color: '#00000000', radius: 0 })
      }, (seg: MdSeg, idx: number) => `${idx}_${seg.text.length}_${seg.bold ? 1 : 0}_${seg.code ? 1 : 0}`)
    }
    .fontSize(16)
    .lineHeight(26)
    .fontColor('#22223B')
    .width('100%')
  }

  @Builder
  CodeBlock(block: MdBlock, idx: number) {
    Column() {
      Row() {
        Text(block.lang.length > 0 ? block.lang : '代码')
          .fontSize(11)
          .fontColor('#8E8EAC')
        Blank()
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.square_on_square_fill'))
            .fontSize(13)
            .fontColor(['#8E8EAC'])
          Text(this.copied === idx ? '已复制' : '复制')
            .fontSize(11)
            .fontColor(this.copied === idx ? '#2FBF8F' : '#8E8EAC')
        }
        .padding({ left: 7, right: 7, top: 3, bottom: 3 })
        .borderRadius(6)
        .onClick(() => {
          this.copyCode(idx, block.text);
        })
      }
      .width('100%')
      .padding({ left: 12, right: 8, top: 8, bottom: 4 })

      Scroll() {
        Text(block.text.length > 0 ? block.text : ' ')
          .fontFamily('monospace')
          .fontSize(13)
          .lineHeight(20)
          .fontColor('#E6EDF3')
          .padding(12)
          .textAlign(TextAlign.Start)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .backgroundColor('#11161C')
    .borderRadius(10)
    .width('100%')
    .clip(true)
  }

  @Builder
  TableBlock(block: MdBlock) {
    Scroll() {
      Column() {
        ForEach(block.text.split('\n'), (row: string, ri: number) => {
          Row() {
            ForEach(tableCells(row), (cell: string, ci: number) => {
              Text(cell)
                .fontSize(13)
                .fontWeight(ri === 0 ? FontWeight.Medium : FontWeight.Normal)
                .fontColor('#22223B')
                .lineHeight(19)
                .width(132)
                .padding({ left: 9, right: 9, top: 8, bottom: 8 })
                .backgroundColor(ri === 0 ? '#F7F5FF' : Color.White)
                .border({ width: { right: 0.5, bottom: 0.5 }, color: '#E9E6F6' })
            }, (cell: string, ci: number) => `${ri}_${ci}_${cell.length}`)
          }
        }, (row: string, ri: number) => `${ri}_${row.length}`)
      }
      .borderRadius(8)
      .clip(true)
      .border({ width: 0.5, color: '#E9E6F6' })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  @Builder
  Heading(block: MdBlock) {
    Text(block.text)
      .fontSize(block.level <= 2 ? 20 : 18)
      .fontWeight(FontWeight.Bold)
      .fontColor('#23233E')
      .width('100%')
      .padding({ top: 8, bottom: 2 })
  }

  @Builder
  ListItemRow(block: MdBlock) {
    Row() {
      Text(block.marker)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#22223B')
        .width(26)
        .textAlign(TextAlign.Start)
      Column() {
        this.InlineText(block.text)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .alignItems(VerticalAlign.Top)
    .width('100%')
  }

  @Builder
  Quote(block: MdBlock) {
    Column() {
      this.InlineText(block.text)
    }
    .width('100%')
    .padding({ left: 12, right: 10, top: 8, bottom: 8 })
    .backgroundColor('#F7F5FF')
    .borderRadius(8)
  }

  build() {
    Column({ space: 8 }) {
      ForEach(this.blocks, (block: MdBlock, idx: number) => {
        if (block.kind === 'code') {
          this.CodeBlock(block, idx)
        } else if (block.kind === 'table') {
          this.TableBlock(block)
        } else if (block.kind === 'h') {
          this.Heading(block)
        } else if (block.kind === 'hr') {
          Divider()
            .color('#E9E6F6')
            .margin({ top: 6, bottom: 6 })
        } else if (block.kind === 'li') {
          this.ListItemRow(block)
        } else if (block.kind === 'quote') {
          this.Quote(block)
        } else {
          this.InlineText(block.text)
        }
      }, (block: MdBlock, idx: number) => `${idx}_${block.kind}_${block.text.length}_${block.level}`)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
