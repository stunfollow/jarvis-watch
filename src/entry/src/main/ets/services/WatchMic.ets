// 手表麦克风采集：16k / 单声道 / 16bit PCM，按 2048 字节分片走 P2P 发给手机。
// 本地做简单的静音检测：说过话之后静音 1.2 秒自动结束这一句；最长 20 秒兜底。
import { audio } from '@kit.AudioKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { watchBridge, BridgeMessage } from './WatchBridge';

const TAG: string = 'WatchMic';
const SAMPLE_RATE: number = 16000;
const CHUNK_BYTES: number = 2816;       // 88ms 音频；base64 后约 3.7KB < 4KB 消息上限
const CHUNK_MS: number = 88;
const MAX_INFLIGHT: number = 12;        // 并发发送数：P2P 单条 sendMessage 较慢，靠并发拉高吞吐
const PRE_BUF_MAX: number = 20;         // 说话前最多保留 ~1.8 秒预录音
const TAIL_SILENCE_KEEP_MS: number = 350; // 说完后只再发 ~0.35 秒尾音，其余静音不发
const SPEECH_RMS: number = 600;         // 静音/说话阈值（16bit PCM RMS）
const SILENCE_MS: number = 1200;        // 说完后静音多久算一句结束
const MAX_UTTERANCE_MS: number = 20000; // 单句最长 20 秒

export type MicStopReason = 'silence' | 'max' | 'error';

export class WatchMic {
  private capturer: audio.AudioCapturer | null = null;
  private recording: boolean = false;
  private pending: Uint8Array = new Uint8Array(0);
  private seq: number = 0;
  private uttId: number = 0;
  private queue: BridgeMessage[] = [];
  private inFlight: number = 0;
  private preBuf: Uint8Array[] = [];
  private level: number = 0;
  private speechStarted: boolean = false;
  private endQueuedAt: number = 0;
  private silenceMs: number = 0;
  private elapsedMs: number = 0;
  private b64: util.Base64Helper = new util.Base64Helper();
  private onStoppedCb: ((reason: MicStopReason) => void) | null = null;

  setOnStopped(cb: ((reason: MicStopReason) => void) | null): void {
    this.onStoppedCb = cb;
  }

  isRecording(): boolean {
    return this.recording;
  }

  // 最近一帧的音量（0~1），给在听表情的嘴型用
  getLevel(): number {
    return this.level;
  }

  async start(): Promise<void> {
    if (this.recording) {
      return;
    }
    this.recording = true;
    this.pending = new Uint8Array(0);
    this.seq = 0;
    this.uttId = Date.now();
    this.speechStarted = false;
    this.silenceMs = 0;
    this.elapsedMs = 0;
    this.queue = [];
    this.preBuf = [];
    this.level = 0;
    // 说话前不向手机发 audioStart / 静音分片；检测到说话后再发（带前几帧预录音）

    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const capturerInfo: audio.AudioCapturerInfo = {
      source: audio.SourceType.SOURCE_TYPE_MIC,
      capturerFlags: 0
    };
    try {
      this.capturer = await audio.createAudioCapturer({
        streamInfo: streamInfo,
        capturerInfo: capturerInfo
      });
      this.capturer.on('readData', (buffer: ArrayBuffer) => {
        this.onData(buffer);
      });
      await this.capturer.start();
      hilog.info(0x0000, TAG, 'capturer started');
    } catch (e) {
      const err = e as Error;
      hilog.error(0x0000, TAG, 'capturer start failed: %{public}s', err.message);
      this.recording = false;
      await this.stopCapturer();
      if (this.onStoppedCb) {
        this.onStoppedCb('error');
      }
      throw new Error(err.message);
    }
  }

  // ESC 取消当前这一句：不发 audioEnd，直接停
  cancel(): void {
    if (!this.recording) {
      return;
    }
    this.recording = false;
    this.pending = new Uint8Array(0);
    this.queue = [];
    this.preBuf = [];
    this.level = 0;
    this.stopCapturer();
    hilog.info(0x0000, TAG, 'cancelled');
  }

  private async stopCapturer(): Promise<void> {
    const cap: audio.AudioCapturer | null = this.capturer;
    this.capturer = null;
    if (!cap) {
      return;
    }
    try {
      await cap.stop();
    } catch (e) {
      hilog.warn(0x0000, TAG, 'stop: %{public}s', (e as Error).message);
    }
    try {
      await cap.release();
    } catch (e) {
      hilog.warn(0x0000, TAG, 'release: %{public}s', (e as Error).message);
    }
  }

  private onData(buffer: ArrayBuffer): void {
    if (!this.recording) {
      return;
    }
    const incoming = new Uint8Array(buffer);
    let merged: Uint8Array;
    if (this.pending.length === 0) {
      merged = incoming;
    } else {
      merged = new Uint8Array(this.pending.length + incoming.length);
      merged.set(this.pending, 0);
      merged.set(incoming, this.pending.length);
    }
    let offset = 0;
    while (merged.length - offset >= CHUNK_BYTES) {
      const chunk: Uint8Array = merged.slice(offset, offset + CHUNK_BYTES);
      offset += CHUNK_BYTES;
      this.processChunk(chunk);
      if (!this.recording) {
        return;
      }
    }
    this.pending = merged.slice(offset);
  }

  private processChunk(chunk: Uint8Array): void {
    const rms: number = this.calcRms(chunk);
    this.level = Math.min(1, rms / 5000);
    this.elapsedMs += CHUNK_MS;

    if (!this.speechStarted) {
      // 说话前的静音帧只留在本地环形缓存；检测到开口后再一起发出去
      this.preBuf.push(chunk);
      if (this.preBuf.length > PRE_BUF_MAX) {
        this.preBuf.shift();
      }
      if (rms >= SPEECH_RMS) {
        this.speechStarted = true;
        this.silenceMs = 0;
        this.elapsedMs = 0;
        this.flushPreBuf();
      }
      return;
    }

    if (rms >= SPEECH_RMS) {
      this.silenceMs = 0;
      this.enqueueChunk(chunk);
    } else {
      this.silenceMs += CHUNK_MS;
      if (this.silenceMs <= TAIL_SILENCE_KEEP_MS) {
        this.enqueueChunk(chunk);
      }
    }

    if (this.silenceMs >= SILENCE_MS) {
      this.finish('silence');
    } else if (this.elapsedMs >= MAX_UTTERANCE_MS) {
      this.finish('max');
    }
  }

  private flushPreBuf(): void {
    // 先发 audioStart，再按顺序补发预录音分片（seq 从 0 开始）
    this.enqueue({
      v: 1,
      type: 'audioStart',
      uttId: this.uttId,
      sampleRate: SAMPLE_RATE,
      channels: 1,
      format: 'pcm_s16le',
      ts: Date.now()
    });
    for (let i = 0; i < this.preBuf.length; i++) {
      this.enqueueChunk(this.preBuf[i]);
    }
    this.preBuf = [];
  }

  private enqueueChunk(chunk: Uint8Array): void {
    this.enqueue({
      v: 1,
      type: 'audioChunk',
      uttId: this.uttId,
      seq: this.seq,
      pcm: this.b64.encodeToStringSync(chunk),
      ts: Date.now()
    });
    this.seq++;
  }

  private finish(reason: MicStopReason): void {
    if (!this.recording) {
      return;
    }
    this.recording = false;
    this.level = 0;
    if (this.pending.length >= 2) {
      // 尾部不足一片的数据也发出去
      const last: Uint8Array = this.pending.slice(0);
      this.enqueueChunk(last);
    }
    this.pending = new Uint8Array(0);
    this.endQueuedAt = Date.now();
    this.enqueue({ v: 1, type: 'audioEnd', uttId: this.uttId, count: this.seq, reason: reason, ts: Date.now() });
    this.stopCapturer();
    hilog.info(0x0000, TAG, 'utterance end reason=%{public}s elapsed=%{public}d', reason, this.elapsedMs);
    if (this.onStoppedCb) {
      const cb = this.onStoppedCb;
      if (cb) {
        cb(reason);
      }
    }
  }

  private calcRms(chunk: Uint8Array): number {
    let sum: number = 0;
    let count: number = 0;
    for (let i = 0; i + 1 < chunk.length; i += 2) {
      let v: number = chunk[i] | (chunk[i + 1] << 8);
      if (v >= 32768) {
        v -= 65536;
      }
      sum += v * v;
      count++;
    }
    return count > 0 ? Math.sqrt(sum / count) : 0;
  }

  private enqueue(msg: BridgeMessage): void {
    this.queue.push(msg);
    this.pump();
  }

  private pump(): void {
    while (this.queue.length > 0 && this.inFlight < MAX_INFLIGHT) {
      const msg: BridgeMessage | undefined = this.queue.shift();
      if (!msg) {
        return;
      }
      this.inFlight++;
      watchBridge.send(msg).then(() => {
        this.inFlight--;
        if (msg.type === 'audioEnd') {
          hilog.info(0x0000, TAG, 'audioEnd sent queueWait+send=%{public}dms chunks=%{public}d',
            Date.now() - this.endQueuedAt, msg.count ?? 0);
        }
        this.pump();
      }).catch(() => {
        this.inFlight--;
        this.pump();
      });
    }
  }
}

export const watchMic: WatchMic = new WatchMic();
