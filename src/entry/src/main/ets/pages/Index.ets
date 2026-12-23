import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { watchBridge, BridgeState, BridgeMessage, WatchAgentInfo } from '../services/WatchBridge';
import { watchMic, MicStopReason } from '../services/WatchMic';

const COLOR_IDLE: string = '#8A94A6';
const COLOR_LISTEN: string = '#5ED3C6';
const COLOR_THINK: string = '#E8B45A';
const COLOR_SPEAK: string = '#7FB2FF';
const COLOR_ERROR: string = '#FF6B6B';
// 在说时嘴型开合的节奏（0~1）
const SPEAK_PATTERN: number[] = [0.25, 0.7, 0.4, 0.95, 0.5, 0.8, 0.3, 0.6];

@Entry
@Component
struct Index {
  @State blink: boolean = false;
  @State continuous: boolean = false;
  @State status: string = '待机';
  @State statusColor: string = COLOR_IDLE;
  @State reply: string = '';
  @State escText: string = '';
  @State showLines: boolean = false;
  // 圆形屏幕：五行逐行收窄，尽量用满两侧；第 6 行为溢出省略号
  @State lines: string[] = [];
  @State lineWidths: number[] = [220, 210, 190, 170, 140, 110];
  // M2 先显示占位；连接手机后由 welcome / status 里的 agent、topic 覆盖
  @State agentName: string = 'fan';
  @State topicName: string = '';
  @State showAgentPicker: boolean = false;
  @State agents: WatchAgentInfo[] = [];
  @State currentAgentKey: string = '';
  @State pickerIndex: number = 0;
  @State pickerHint: string = '';
  private listScroller: Scroller = new Scroller();
  private crownAccum: number = 0;
  private crownConfirmTimer: number = -1;
  // 表情动画：嘴型幅度、思考三点、待机呼吸
  @State mouthLevel: number = 0;
  @State dotPhase: number = 0;
  @State breath: boolean = false;
  private blinkTimer: number = -1;
  private blinkOffTimer: number = -1;
  private tickTimer: number = -1;
  private tickIndex: number = 0;
  private escTimer: number = -1;
  private nextTimer: number = -1;
  private lastTapAt: number = 0;
  private escCount: number = 0;

  aboutToAppear(): void {
    this.blinkTimer = setInterval(() => {
      this.blink = true;
      this.blinkOffTimer = setTimeout(() => {
        this.blink = false;
      }, 140);
    }, 5000);

    // 脸的表情动画：约 8fps，不做夸张跳变
    this.tickTimer = setInterval(() => {
      const e: string = this.expr();
      if (e === 'listening') {
        this.mouthLevel = watchMic.getLevel();
      } else if (e === 'speaking') {
        this.tickIndex = (this.tickIndex + 1) % SPEAK_PATTERN.length;
        this.mouthLevel = SPEAK_PATTERN[this.tickIndex];
      } else if (e === 'thinking') {
        this.tickIndex = (this.tickIndex + 1) % 3;
        this.dotPhase = this.tickIndex;
      } else if (e === 'idle') {
        this.tickIndex++;
        if (this.tickIndex % 12 === 0) {
          this.breath = !this.breath;
        }
      }
    }, 120);

    watchMic.setOnStopped((reason: MicStopReason) => {
      this.onMicStopped(reason);
    });

    // Wear Engine P2P 连手机 jarvis-phone
    watchBridge.setListeners(
      (state: BridgeState, detail: string) => {
        hilog.info(0x0000, 'JarvisWatch', 'bridge %{public}s %{public}s', state, detail);
        this.onBridgeState(state);
      },
      (msg: BridgeMessage) => {
        this.onBridgeMessage(msg);
      }
    );
    watchBridge.start(getContext(this) as common.UIAbilityContext);
  }

  aboutToDisappear(): void {
    if (this.blinkTimer >= 0) {
      clearInterval(this.blinkTimer);
    }
    if (this.blinkOffTimer >= 0) {
      clearTimeout(this.blinkOffTimer);
    }
    if (this.tickTimer >= 0) {
      clearInterval(this.tickTimer);
    }
    if (this.crownConfirmTimer >= 0) {
      clearTimeout(this.crownConfirmTimer);
      this.crownConfirmTimer = -1;
    }
    if (this.escTimer >= 0) {
      clearTimeout(this.escTimer);
    }
    if (this.nextTimer >= 0) {
      clearTimeout(this.nextTimer);
      this.nextTimer = -1;
    }
    watchMic.cancel();
  }

  private sendMsg(msg: BridgeMessage): void {
    watchBridge.send(msg).catch((e: Error) => {
      hilog.warn(0x0000, 'JarvisWatch', 'send failed %{public}s', e.message);
    });
  }

  private onBridgeState(state: BridgeState): void {
    if (state === 'disconnected' && this.continuous) {
      this.continuous = false;
      watchMic.cancel();
      this.status = '手机断开';
      this.statusColor = COLOR_ERROR;
      this.showLines = false;
      this.reply = '手机断开，请打开手机 App';
    }
  }

  private onBridgeMessage(msg: BridgeMessage): void {
    if (msg.agent && msg.agent.length > 0) {
      this.agentName = msg.agent;
    }
    if (msg.topic && msg.topic.length > 0) {
      this.topicName = msg.topic;
    }
    if (msg.type === 'agents') {
      this.agents = msg.agents ?? [];
      this.currentAgentKey = msg.current ?? '';
      this.syncPickerIndex();
      return;
    }
    if (msg.type === 'welcome') {
      return;
    }
    if (msg.type === 'status') {
      const st: string = msg.state ?? '';
      if (st === 'thinking') {
        if (!watchMic.isRecording()) {
          this.status = '正在思考';
          this.statusColor = COLOR_THINK;
        }
      } else if (st === 'speaking') {
        this.status = '正在说';
        this.statusColor = COLOR_SPEAK;
      } else if (st === 'listening') {
        if (this.continuous && !watchMic.isRecording()) {
          this.scheduleNextUtterance();
        }
      } else if (st === 'idle') {
        if (this.continuous) {
          // 手机侧 ASR/回答已结束：还在录的这一轮直接作废，重新开一轮
          if (watchMic.isRecording()) {
            watchMic.cancel();
          }
          this.scheduleNextUtterance();
        } else {
          this.status = '待机';
          this.statusColor = COLOR_IDLE;
        }
      } else if (st === 'error') {
        this.status = '出错了';
        this.statusColor = COLOR_ERROR;
      }
    } else if (msg.type === 'asrPartial') {
      if (this.continuous) {
        this.status = '正在听';
        this.statusColor = COLOR_LISTEN;
      }
      const t: string = msg.text ?? '';
      if (t.length > 0) {
        this.setText(t);
      }
    } else if (msg.type === 'asrFinal') {
      if (!watchMic.isRecording()) {
        this.status = '正在思考';
        this.statusColor = COLOR_THINK;
      }
      this.setText(msg.text ?? '');
    } else if (msg.type === 'reply' || msg.type === 'replyDone') {
      if (this.continuous) {
        this.status = '正在说';
        this.statusColor = COLOR_SPEAK;
      }
      this.setText(msg.text ?? '');
    } else if (msg.type === 'error') {
      this.status = '出错了';
      this.statusColor = COLOR_ERROR;
      this.setText(msg.message ?? '出错了');
    }
  }

  private onMicStopped(reason: MicStopReason): void {
    if (reason === 'error') {
      this.status = '麦克风失败';
      this.statusColor = COLOR_ERROR;
    }
    // silence / max：不出手改状态，等手机回 asrFinal / thinking 再切「正在思考」
  }

  // ── 表情：只改变眼睛和嘴的形状 ──
  private expr(): string {
    if (this.status === '正在听') {
      return 'listening';
    }
    if (this.status === '正在思考') {
      return 'thinking';
    }
    if (this.status === '正在说') {
      return 'speaking';
    }
    if (this.status === '出错了' || this.status === '手机断开' ||
      this.status === '麦克风失败' || this.status === '麦克风未授权') {
      return 'error';
    }
    return 'idle';
  }

  private eyeHeight(): number {
    if (this.blink) {
      return 3;
    }
    const e: string = this.expr();
    if (e === 'listening') {
      return 38;
    }
    if (e === 'thinking') {
      return 29;
    }
    if (e === 'speaking') {
      return 34;
    }
    if (e === 'error') {
      return 23;
    }
    return this.breath ? 30 : 28;
  }

  private eyeOffsetX(): number {
    return this.expr() === 'thinking' ? 4 : 0;
  }

  private eyeOffsetY(): number {
    const e: string = this.expr();
    if (e === 'thinking') {
      return -3;
    }
    if (e === 'error') {
      return 3;
    }
    return 0;
  }

  private mouthWidth(): number {
    const e: string = this.expr();
    if (e === 'listening') {
      return 8 + this.mouthLevel * 26;
    }
    if (e === 'speaking') {
      return 12 + this.mouthLevel * 22;
    }
    if (e === 'error') {
      return 18;
    }
    return this.breath ? 20 : 18;
  }

  private mouthHeight(): number {
    const e: string = this.expr();
    if (e === 'listening') {
      return 3 + this.mouthLevel * 11;
    }
    if (e === 'speaking') {
      return 3 + this.mouthLevel * 15;
    }
    if (e === 'error') {
      return 2;
    }
    return 3;
  }

  private scheduleNextUtterance(): void {
    if (!this.continuous) {
      return;
    }
    if (this.nextTimer >= 0) {
      return;
    }
    this.nextTimer = setTimeout(() => {
      this.nextTimer = -1;
      if (this.continuous && !watchMic.isRecording()) {
        this.startUtterance();
      }
    }, 250);
  }

  private startUtterance(): void {
    if (!this.continuous || watchMic.isRecording()) {
      return;
    }
    this.status = '正在听';
    this.statusColor = COLOR_LISTEN;
    watchMic.start().catch((e: Error) => {
      hilog.error(0x0000, 'JarvisWatch', 'mic start failed %{public}s', e.message);
      this.status = '麦克风失败';
      this.statusColor = COLOR_ERROR;
    });
  }

  private async ensureMicPermission(): Promise<boolean> {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      const mgr = abilityAccessCtrl.createAtManager();
      const perms: Permissions[] = ['ohos.permission.MICROPHONE'];
      const res = await mgr.requestPermissionsFromUser(ctx, perms);
      return res.authResults.length > 0 && res.authResults[0] === 0;
    } catch (e) {
      hilog.error(0x0000, 'JarvisWatch', 'permission failed %{public}s', (e as Error).message);
      return false;
    }
  }

  // 点脸：只开关连续模式
  private async toggleContinuous(): Promise<void> {
    if (!this.continuous) {
      if (!watchBridge.isConnected()) {
        this.showLines = false;
        this.status = '手机断开';
        this.statusColor = COLOR_ERROR;
        this.reply = '手机断开，请打开手机 App';
        return;
      }
      const ok: boolean = await this.ensureMicPermission();
      if (!ok) {
        this.showLines = false;
        this.status = '麦克风未授权';
        this.statusColor = COLOR_ERROR;
        this.reply = '去设置开麦克风';
        return;
      }
      this.continuous = true;
      this.showLines = true;
      this.lines = [];
      this.sendMsg({ v: 1, type: 'sessionStart', ts: Date.now() });
      this.startUtterance();
    } else {
      this.continuous = false;
      watchMic.cancel();
      this.sendMsg({ v: 1, type: 'sessionEnd', ts: Date.now() });
      this.status = '待机';
      this.statusColor = COLOR_IDLE;
      this.showLines = false;
      this.lines = [];
      this.reply = '';
    }
  }

  // 点文字区：只做 ESC（单击/双击），不改变连续模式
  private tapTextArea(): void {
    const now: number = Date.now();
    if (now - this.lastTapAt < 320) {
      this.escCount = 2;
      this.escText = 'ESC ESC';
      this.lastTapAt = 0;
    } else {
      this.escCount = 1;
      this.escText = 'ESC';
      this.lastTapAt = now;
    }
    if (this.escTimer >= 0) {
      clearTimeout(this.escTimer);
    }
    this.escTimer = setTimeout(() => {
      this.escText = '';
    }, 1500);

    if (!this.continuous) {
      return;
    }
    const wasRecording: boolean = watchMic.isRecording();
    if (wasRecording) {
      watchMic.cancel();
    }
    this.sendMsg({ v: 1, type: 'esc', count: this.escCount, ts: Date.now() });
    if (wasRecording) {
      this.scheduleNextUtterance();
    }
  }

  // 把文字按圆屏逐行收窄切成最多 5 行；溢出第 6 行显示 … …
  private setText(text: string): void {
    const clean: string = (text || '').replace(/\s+/g, ' ').trim();
    if (clean.length === 0) {
      return;
    }
    const caps: number[] = [18, 17, 15, 14, 11];
    const out: string[] = [];
    let idx: number = 0;
    for (let li = 0; li < caps.length && idx < clean.length; li++) {
      let take: number = 0;
      let width: number = 0;
      const cap: number = caps[li];
      while (idx + take < clean.length) {
        const ch: string = clean.charAt(idx + take);
        const w: number = ch.charCodeAt(0) > 127 ? 1 : 0.55;
        if (take > 0 && width + w > cap) {
          break;
        }
        width += w;
        take++;
      }
      if (take === 0) {
        take = 1;
      }
      out.push(clean.slice(idx, idx + take));
      idx += take;
    }
    if (idx < clean.length) {
      if (out.length < 5) {
        out.push(clean.slice(idx));
        idx = clean.length;
      } else {
        out[5] = '… …';
      }
    }
    this.lines = out;
  }

  private syncPickerIndex(): void {
    let idx: number = 0;
    for (let i = 0; i < this.agents.length; i++) {
      if (this.agents[i].current || this.agents[i].key === this.currentAgentKey) {
        idx = i;
        break;
      }
    }
    this.pickerIndex = idx;
    this.crownAccum = 0;
    setTimeout(() => {
      if (this.showAgentPicker && this.agents.length > 0) {
        try {
          this.listScroller.scrollToIndex(this.pickerIndex, false, ScrollAlign.CENTER);
        } catch (e) {
          // ignore
        }
      }
    }, 60);
  }

  // 表冠滚动：转动累积到阈值换一项，List 跟随居中
  private onCrown(event: CrownEvent): void {
    if (!this.showAgentPicker || this.agents.length === 0) {
      return;
    }
    if (event.action !== CrownAction.UPDATE) {
      return;
    }
    this.crownAccum += event.degree;
    const stepDeg: number = 16;
    while (Math.abs(this.crownAccum) >= stepDeg) {
      const dir: number = this.crownAccum > 0 ? -1 : 1;
      this.crownAccum -= dir * stepDeg;
      const next: number = Math.min(this.agents.length - 1, Math.max(0, this.pickerIndex + dir));
      if (next !== this.pickerIndex) {
        this.pickerIndex = next;
        try {
          this.listScroller.scrollToIndex(next, true, ScrollAlign.CENTER);
        } catch (e) {
          // ignore
        }
      }
    }
    this.scheduleCrownConfirm();
  }

  // 表冠停下约 0.9 秒自动选中当前高亮项，不需要再用手指点
  private scheduleCrownConfirm(): void {
    if (this.crownConfirmTimer >= 0) {
      clearTimeout(this.crownConfirmTimer);
    }
    this.crownConfirmTimer = setTimeout(() => {
      this.crownConfirmTimer = -1;
      if (this.showAgentPicker && this.agents.length > 0) {
        this.tapAgentItem(this.agents[this.pickerIndex]);
      }
    }, 900);
  }

  // 点顶部 Agent：打开 Agent 选择页，向手机要 pinned 列表
  private tapAgent(): void {
    this.pickerHint = '';
    this.crownAccum = 0;
    if (this.crownConfirmTimer >= 0) {
      clearTimeout(this.crownConfirmTimer);
      this.crownConfirmTimer = -1;
    }
    if (!watchBridge.isConnected()) {
      this.pickerHint = '手机断开';
    } else {
      this.sendMsg({ v: 1, type: 'listAgents', ts: Date.now() });
    }
    this.showAgentPicker = true;
    this.syncPickerIndex();
  }

  private tapAgentItem(a: WatchAgentInfo): void {
    if (this.crownConfirmTimer >= 0) {
      clearTimeout(this.crownConfirmTimer);
      this.crownConfirmTimer = -1;
    }
    if (this.status === '正在思考' || this.status === '正在说') {
      this.pickerHint = '回答中，先停一下';
      return;
    }
    this.showAgentPicker = false;
    if (a.key === this.currentAgentKey) {
      return;
    }
    this.currentAgentKey = a.key;
    this.agentName = a.label;
    this.sendMsg({ v: 1, type: 'switchAgent', key: a.key, ts: Date.now() });
  }

  // M2 占位：M4 接话题面板
  private tapTopic(): void {
    this.showLines = false;
    this.status = '话题';
    this.statusColor = COLOR_IDLE;
    this.reply = this.topicName;
  }

  build() {
    Stack() {
      Column() {
      // 顶部：Agent + 话题
      Row() {
        Text(this.agentName)
          .fontSize(13)
          .fontColor('#F2F5F8')
          .fontWeight(FontWeight.Medium)
        Text(' ▾')
          .fontSize(10)
          .fontColor('#8A94A6')
      }
      .width(160)
      .height(24)
      .justifyContent(FlexAlign.Center)
      .onClick(() => this.tapAgent())

      Text('● ' + this.topicName)
        .fontSize(9)
        .fontColor('#8A94A6')
        .width(160)
        .height(22)
        .textAlign(TextAlign.Center)
        .onClick(() => this.tapTopic())

      // 脸：纯黑背景，只有眼睛和嘴；点脸开关连续模式；表情跟随状态
      Column() {
        Row({ space: 20 }) {
          Rect({ width: 26, height: this.eyeHeight(), radius: 13 })
            .fill('#F2F5F8')
          Rect({ width: 26, height: this.eyeHeight(), radius: 13 })
            .fill('#F2F5F8')
        }
        .height(40)
        .alignItems(VerticalAlign.Center)
        .translate({ x: this.eyeOffsetX(), y: this.eyeOffsetY() })

        Row() {
          if (this.expr() === 'thinking') {
            Row({ space: 6 }) {
              Rect({ width: 5, height: 5, radius: 3 })
                .fill(this.dotPhase === 0 ? '#F2F5F8' : '#4B5360')
              Rect({ width: 5, height: 5, radius: 3 })
                .fill(this.dotPhase === 1 ? '#F2F5F8' : '#4B5360')
              Rect({ width: 5, height: 5, radius: 3 })
                .fill(this.dotPhase === 2 ? '#F2F5F8' : '#4B5360')
            }
          } else {
            Row()
              .width(this.mouthWidth())
              .height(this.mouthHeight())
              .backgroundColor('#F2F5F8')
              .borderRadius(this.mouthHeight() / 2)
          }
        }
        .height(16)
        .width(72)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .margin({ top: 4 })
      }
      .width(72)
      .height(60)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .margin({ top: 2 })
      .onClick(() => {
        this.toggleContinuous();
      })

      // 文字区：状态文字用语义色，正文白色；点这里只做 ESC
      Column() {
        Text(this.status)
          .fontSize(10)
          .fontColor(this.statusColor)

        if (this.showLines) {
          Column() {
            ForEach(this.lines, (line: string, index: number) => {
              Text(line)
                .fontSize(12)
                .fontColor(index === 5 ? '#8A94A6' : '#F2F5F8')
                .width(this.lineWidths[index])
                .textAlign(TextAlign.Center)
                .lineHeight(14)
                .maxLines(1)
            }, (line: string, index: number) => `${index}:${line}`)
          }
          .margin({ top: 4 })
        } else {
          Text(this.reply)
            .fontSize(12)
            .fontColor('#F2F5F8')
            .maxLines(3)
            .textAlign(TextAlign.Center)
            .width(160)
            .margin({ top: 4 })
        }

        if (this.escText.length > 0) {
          Text(this.escText)
            .fontSize(9)
            .fontColor('#8A94A6')
            .margin({ top: 4 })
        }
      }
      .width(220)
      .height(116)
      .justifyContent(FlexAlign.Start)
      .margin({ top: 14 })
      .padding({ top: 4, bottom: 4 })
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => this.tapTextArea())
    }
    .width('100%')
    .height('100%')
    .padding({ left: 6, right: 6, top: 4, bottom: 4 })
    .backgroundColor('#000000')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)

      if (this.showAgentPicker) {
        Column() {
          Text('选择 Agent')
            .fontSize(11)
            .fontColor('#8A94A6')
            .margin({ bottom: 2 })
          Text('表冠滚动 · 停一下自动选')
            .fontSize(8)
            .fontColor('#5A6270')
            .margin({ bottom: 4 })
          if (this.pickerHint.length > 0) {
            Text(this.pickerHint)
              .fontSize(9)
              .fontColor(COLOR_ERROR)
              .margin({ bottom: 2 })
          }
          if (this.agents.length === 0) {
            Text('读取中…')
              .fontSize(12)
              .fontColor('#8A94A6')
              .height(60)
          } else {
            List({ space: 2, scroller: this.listScroller }) {
              ForEach(this.agents, (a: WatchAgentInfo, index: number) => {
                ListItem() {
                  Row({ space: 6 }) {
                    Text(a.current ? '●' : '○')
                      .fontSize(10)
                      .fontColor(a.current ? COLOR_LISTEN : '#5A6270')
                    Text(a.label)
                      .fontSize(12)
                      .fontColor(index === this.pickerIndex ? '#F2F5F8' : '#B8C0CC')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width(150)
                  .height(30)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(index === this.pickerIndex ? '#1B2733' : '#000000')
                  .borderRadius(14)
                  .onClick(() => {
                    this.pickerIndex = index;
                    this.tapAgentItem(a);
                  })
                }
              }, (a: WatchAgentInfo) => a.key)
            }
            .width(170)
            .height(170)
            .focusable(true)
            .defaultFocus(true)
            .alignListItem(ListItemAlign.Center)
            .onDigitalCrown((event: CrownEvent) => {
              this.onCrown(event);
            })
          }
          Text('返回')
            .fontSize(10)
            .fontColor('#8A94A6')
            .margin({ top: 4 })
            .onClick(() => {
              if (this.crownConfirmTimer >= 0) {
                clearTimeout(this.crownConfirmTimer);
                this.crownConfirmTimer = -1;
              }
              this.showAgentPicker = false;
            })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}
