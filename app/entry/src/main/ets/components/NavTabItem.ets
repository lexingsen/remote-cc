/** 对话气泡（24×24 线性图标路径，仅描边）。 */
const CHAT_PATH: string = 'M4.8 6.2 A2.8 2.8 0 0 1 7.6 3.4 H16.4 A2.8 2.8 0 0 1 19.2 6.2 '
  + 'V12.8 A2.8 2.8 0 0 1 16.4 15.6 H10.8 L6.8 19.2 V15.6 H7.6 A2.8 2.8 0 0 1 4.8 12.8 Z';

/** 人像（24×24 线性图标路径，仅描边）。 */
const PERSON_PATH: string = 'M12 4.6 A3.9 3.9 0 1 0 12 12.4 A3.9 3.9 0 1 0 12 4.6 '
  + 'M4.6 20.2 C4.6 16.4 8 14.8 12 14.8 C16 14.8 19.4 16.4 19.4 20.2';

/**
 * 底部悬浮页签的单项。
 * 用 @Component + @Prop 接收选中态：切换页签只更新 prop，
 * 不会重建 tabBar builder 导致 Tabs 把索引弹回 0。
 */
@Component
export struct NavTabItem {
  @Prop selected: boolean = false;
  /** 0 = 对话，1 = 我的 */
  @Prop iconKind: number = 0;
  @Prop label: string = '';

  @Styles
  pressedItem() {
    .scale({ x: 0.92, y: 0.92 })
    .opacity(0.85)
  }

  build() {
    Column() {
      // 只描边不填充：选中时颜色只落在图标轮廓线上。
      // Shape 只绑定属性变化时不会重绘描边，所以选中/未选中分成两个分支。
      if (this.selected) {
        Shape() {
          Path().commands(this.iconKind === 0 ? CHAT_PATH : PERSON_PATH)
        }
        .width(24)
        .height(24)
        .viewPort({ x: 0, y: 0, width: '24px', height: '24px' })
        .fillOpacity(0)
        .stroke('#4C8DFF')
        .strokeWidth(1.9 / vp2px(1))
        .strokeLineCap(LineCapStyle.Round)
        .strokeLineJoin(LineJoinStyle.Round)
      } else {
        Shape() {
          Path().commands(this.iconKind === 0 ? CHAT_PATH : PERSON_PATH)
        }
        .width(24)
        .height(24)
        .viewPort({ x: 0, y: 0, width: '24px', height: '24px' })
        .fillOpacity(0)
        .stroke('#8E8EAC')
        .strokeWidth(1.6 / vp2px(1))
        .strokeLineCap(LineCapStyle.Round)
        .strokeLineJoin(LineJoinStyle.Round)
      }

      Text(this.label)
        .fontSize(11)
        .fontColor(this.selected ? '#4C8DFF' : '#8E8EAC')
        .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
        .margin({ top: 3 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .stateStyles({ pressed: this.pressedItem })
    .animation({ duration: 140, curve: Curve.EaseOut })
  }
}
