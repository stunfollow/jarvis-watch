// 手表侧桥接：Wear Engine P2P（消息 ≤ 4096 字节）。
// AGC「Jarvis Phone」Wear Engine 已通过（2026-12-16）。
// 手表主动连手机：先查已连接的手机，注册消息接收器，再发 hello / 心跳。
import { wearEngine } from '@kit.WearEngine';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG: string = 'WatchBridge';

// 对端：手机 jarvis-phone 的包名与签名 profile 里的 app-identifier
// （Health core 的 P2P 路由按签名 profile 的 app-identifier 匹配，不是 AGC 控制台那串 APP ID）
const PHONE_BUNDLE: string = 'com.ronnie.jarvisphone';
const PHONE_APP_ID: string = 'REPLACE_WITH_YOUR_PHONE_APP_IDENTIFIER';
// 本端：手表 jarvis-watch
const WATCH_BUNDLE: string = 'com.ronnie.jarviswatch';
const WATCH_APP_ID: string = 'REPLACE_WITH_YOUR_WATCH_APP_IDENTIFIER';

const MAX_MESSAGE_BYTES: number = 4096;

export interface WatchAgentInfo {
  key: string;
  label: string;
  current: boolean;
}

export interface BridgeMessage {
  v?: number;
  type: string;
  device?: string;
  bundle?: string;
  seq?: number;
  ts?: number;
  state?: string;
  agent?: string;
  topic?: string;
  message?: string;
  code?: string;
  text?: string;
  pcm?: string;
  sampleRate?: number;
  channels?: number;
  format?: string;
  reason?: string;
  count?: number;
  uttId?: number;
  key?: string;
  current?: string;
  agents?: WatchAgentInfo[];
}

export type BridgeState = 'connecting' | 'connected' | 'disconnected';

export type BridgeStateListener = (state: BridgeState, detail: string) => void;
export type BridgeMessageListener = (msg: BridgeMessage) => void;

export class WatchBridge {
  private ctx: common.UIAbilityContext | null = null;
  private deviceClient: wearEngine.DeviceClient | null = null;
  private p2pClient: wearEngine.P2pClient | null = null;
  private device: wearEngine.Device | null = null;
  private appParam: wearEngine.P2pAppParam | null = null;
  private encoder: util.TextEncoder = new util.TextEncoder();
  private decoder: util.TextDecoder = new util.TextDecoder();

  private started: boolean = false;
  private registered: boolean = false;
  private seq: number = 0;
  private pingTimer: number = -1;
  private reconnectTimer: number = -1;
  private failedSends: number = 0;

  private stateListener: BridgeStateListener | null = null;
  private messageListener: BridgeMessageListener | null = null;

  // 注册/注销必须用同一个回调引用
  private msgCallback: Callback<wearEngine.P2pMessage> = (message: wearEngine.P2pMessage) => {
    this.handleMessage(message);
  };

  setListeners(onState: BridgeStateListener | null, onMessage: BridgeMessageListener | null): void {
    this.stateListener = onState;
    this.messageListener = onMessage;
  }

  start(context: common.UIAbilityContext): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.ctx = context;
    try {
      this.deviceClient = wearEngine.getDeviceClient(context);
      this.p2pClient = wearEngine.getP2pClient(context);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, 'getClient failed code=%{public}d msg=%{public}s', err.code ?? -1, err.message ?? '');
      this.emitState('disconnected', 'Wear Engine 初始化失败');
      return;
    }
    this.appParam = {
      remoteApp: {
        bundleName: PHONE_BUNDLE,
        fingerprint: PHONE_APP_ID
      }
    };
    hilog.info(0x0000, TAG, 'start bundle=%{public}s', WATCH_BUNDLE);
    this.connect();
  }

  stop(): void {
    this.started = false;
    this.clearTimers();
    this.unregisterReceiver();
    this.registered = false;
    this.device = null;
  }

  isConnected(): boolean {
    return this.registered && this.device !== null;
  }

  // 向手机发送一条 JSON 消息；返回是否发送成功（P2pResultCode 207）
  async send(msg: BridgeMessage): Promise<boolean> {
    if (!this.p2pClient || !this.device || !this.appParam) {
      hilog.warn(0x0000, TAG, 'send skipped: not connected');
      return false;
    }
    const text: string = JSON.stringify(msg);
    const content: Uint8Array = this.encoder.encodeInto(text);
    if (content.byteLength >= MAX_MESSAGE_BYTES) {
      hilog.error(0x0000, TAG, 'send rejected: too large bytes=%{public}d', content.byteLength);
      return false;
    }
    try {
      const result: wearEngine.P2pResult = await this.p2pClient.sendMessage(
        this.device.randomId, this.appParam, { content: content });
      if (result.code === wearEngine.P2pResultCode.COMMUNICATION_SUCCESS) {
        this.failedSends = 0;
        return true;
      }
      this.failedSends++;
      hilog.warn(0x0000, TAG, 'send result code=%{public}d failed=%{public}d type=%{public}s',
        result.code ?? -1, this.failedSends, msg.type);
      if (this.failedSends >= 2) {
        // 对端可能没开 / 没注册接收器：重新走一遍连接流程
        this.scheduleReconnect('send failed');
      }
      return false;
    } catch (e) {
      const err = e as BusinessError;
      this.failedSends++;
      hilog.error(0x0000, TAG, 'send error code=%{public}d msg=%{public}s type=%{public}s',
        err.code ?? -1, err.message ?? '', msg.type);
      if (this.failedSends >= 2) {
        this.scheduleReconnect('send error');
      }
      return false;
    }
  }

  private async connect(): Promise<void> {
    if (!this.deviceClient || !this.p2pClient || !this.appParam) {
      return;
    }
    this.clearTimers();
    await this.unregisterReceiver();
    this.emitState('connecting', '正在连接手机');

    try {
      const devices: wearEngine.Device[] = await this.deviceClient.getConnectedDevices();
      hilog.info(0x0000, TAG, 'devices count=%{public}d', devices.length);
      if (devices.length === 0) {
        this.emitState('disconnected', '未发现已连接的手机');
        this.scheduleReconnect('no device');
        return;
      }
      for (let i = 0; i < devices.length; i++) {
        const d = devices[i];
        hilog.info(0x0000, TAG, 'device[%{public}d] randomId=%{public}s name=%{public}s model=%{public}s category=%{public}d',
          i, d.randomId, d.name ?? '', d.model ?? '', d.category ?? -1);
      }
      this.device = devices[0];

      // 探路：对端是否已安装 jarvis-phone
      try {
        const installed: boolean = await this.p2pClient.isRemoteAppInstalled(this.device.randomId, PHONE_BUNDLE);
        hilog.info(0x0000, TAG, 'isRemoteAppInstalled=%{public}s', String(installed));
        if (!installed) {
          this.emitState('disconnected', '手机端未安装 JARVIS');
          this.scheduleReconnect('not installed');
          return;
        }
      } catch (e) {
        const err = e as BusinessError;
        // 这里失败不一定代表没装（可能是权限/服务尚未刷新），继续尝试注册
        hilog.warn(0x0000, TAG, 'isRemoteAppInstalled failed code=%{public}d msg=%{public}s',
          err.code ?? -1, err.message ?? '');
      }

      await this.p2pClient.registerMessageReceiver(this.device.randomId, this.appParam, this.msgCallback);
      this.registered = true;
      hilog.info(0x0000, TAG, 'registerMessageReceiver ok randomId=%{public}s', this.device.randomId);
      this.emitState('connected', '已连接手机');
      this.failedSends = 0;

      // 握手：hello；如果本端是被手机拉起的，也主动报一次到
      await this.send({
        v: 1,
        type: 'hello',
        device: 'watch',
        bundle: WATCH_BUNDLE,
        ts: Date.now()
      });
      this.startPing();
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, 'connect failed code=%{public}d msg=%{public}s',
        err.code ?? -1, err.message ?? '');
      this.emitState('disconnected', `连接失败(${err.code ?? -1})`);
      this.scheduleReconnect('connect failed');
    }
  }

  private handleMessage(message: wearEngine.P2pMessage): void {
    let text: string = '';
    try {
      text = this.decoder.decodeToString(message.content);
    } catch (e) {
      hilog.error(0x0000, TAG, 'decode failed');
      return;
    }
    hilog.info(0x0000, TAG, 'recv %{public}s', text);
    let msg: BridgeMessage | null = null;
    try {
      msg = JSON.parse(text) as BridgeMessage;
    } catch (e) {
      hilog.warn(0x0000, TAG, 'recv invalid json');
      return;
    }
    if (!msg) {
      return;
    }
    if (msg.type === 'welcome') {
      this.emitState('connected', '手机已就绪');
    }
    if (this.messageListener) {
      this.messageListener(msg);
    }
  }

  private startPing(): void {
    this.stopPing();
    this.seq++;
    this.send({ v: 1, type: 'ping', seq: this.seq, ts: Date.now() });
    this.pingTimer = setInterval(() => {
      this.seq++;
      this.send({ v: 1, type: 'ping', seq: this.seq, ts: Date.now() });
    }, 5000);
  }

  private stopPing(): void {
    if (this.pingTimer >= 0) {
      clearInterval(this.pingTimer);
      this.pingTimer = -1;
    }
  }

  private clearTimers(): void {
    this.stopPing();
    if (this.reconnectTimer >= 0) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private scheduleReconnect(reason: string): void {
    if (!this.started) {
      return;
    }
    if (this.reconnectTimer >= 0) {
      return;
    }
    hilog.info(0x0000, TAG, 'reconnect scheduled reason=%{public}s', reason);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      this.connect();
    }, 3000);
  }

  private async unregisterReceiver(): Promise<void> {
    if (!this.registered || !this.p2pClient || !this.device || !this.appParam) {
      return;
    }
    const id: string = this.device.randomId;
    this.registered = false;
    try {
      await this.p2pClient.unregisterMessageReceiver(id, this.appParam, this.msgCallback);
      hilog.info(0x0000, TAG, 'unregisterMessageReceiver ok');
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0000, TAG, 'unregister failed code=%{public}d msg=%{public}s', err.code ?? -1, err.message ?? '');
    }
  }

  private emitState(state: BridgeState, detail: string): void {
    if (this.stateListener) {
      this.stateListener(state, detail);
    }
  }
}

export const watchBridge: WatchBridge = new WatchBridge();
