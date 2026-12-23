let ls = new LocalStorage();

@Entry(ls)
@Component
struct JarvisCard {
  @LocalStorageProp('agent') agent: string = 'host-b.Jarvis';
  @LocalStorageProp('status') status: string = '待机';
  @LocalStorageProp('reply') reply: string = 'JARVIS 就绪';

  build() {
    Column({ space: 6 }) {
      Text(this.agent)
        .fontSize(12)
        .fontColor('#F2F5F8')

      Row({ space: 12 }) {
        Rect({ width: 14, height: 20, radius: 7 })
          .fill('#F2F5F8')
        Rect({ width: 14, height: 20, radius: 7 })
          .fill('#F2F5F8')
      }

      Row()
        .width(18)
        .height(2)
        .backgroundColor('#F2F5F8')
        .borderRadius(1)

      Text(this.status)
        .fontSize(10)
        .fontColor('#5ED3C6')

      Text(this.reply)
        .fontSize(11)
        .fontColor('#F2F5F8')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#000000')
    .onClick(() => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility'
      });
    })
  }
}
