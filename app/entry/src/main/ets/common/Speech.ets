import { speechRecognizer } from '@kit.CoreSpeechKit';
import { BusinessError } from '@kit.BasicServicesKit';

/** Core Speech Kit 离线中文识别，直接使用麦克风实时录音。 */
export class VoiceInput {
  private engine: speechRecognizer.SpeechRecognitionEngine | null = null;
  private sessionId: string = '';
  private onText: (text: string) => void = (text: string) => {
  };
  private onState: (listening: boolean) => void = (listening: boolean) => {
  };
  private onError: (message: string) => void = (message: string) => {
  };
  private started: boolean = false;

  private bindListener(): void {
    const listener: speechRecognizer.RecognitionListener = {
      onStart: (sessionId: string, eventMessage: string) => {
        this.onState(true);
      },
      onEvent: (sessionId: string, eventCode: number, eventMessage: string) => {
      },
      onResult: (sessionId: string, result: speechRecognizer.SpeechRecognitionResult) => {
        if (result.isFinal && result.result.length > 0) {
          this.onText(result.result);
        }
      },
      onComplete: (sessionId: string, eventMessage: string) => {
        this.started = false;
        this.onState(false);
      },
      onError: (sessionId: string, errorCode: number, errorMessage: string) => {
        this.started = false;
        this.onState(false);
        this.onError(`语音识别失败 (${errorCode})`);
      }
    };
    this.engine?.setListener(listener);
  }

  private async ensureEngine(): Promise<boolean> {
    if (this.engine !== null) {
      return true;
    }
    const extraParams: Record<string, Object> = {
      'locate': 'CN',
      'recognizerMode': 'short'
    };
    const params: speechRecognizer.CreateEngineParams = {
      language: 'zh-CN',
      online: 1,
      extraParams: extraParams
    };
    try {
      this.engine = await speechRecognizer.createEngine(params);
      this.bindListener();
      return true;
    } catch (e) {
      const err = e as BusinessError;
      this.onError(`无法启动语音识别: ${err.message}`);
      return false;
    }
  }

  async start(onText: (text: string) => void, onState: (listening: boolean) => void,
    onError: (message: string) => void): Promise<void> {
    this.onText = onText;
    this.onState = onState;
    this.onError = onError;
    if (!(await this.ensureEngine())) {
      return;
    }
    if (this.started) {
      return;
    }
    this.sessionId = `v_${Date.now()}`;
    const extraParams: Record<string, Object> = {
      'recognitionMode': 0,
      'vadBegin': 5000,
      'vadEnd': 1200,
      'maxAudioDuration': 30000
    };
    const params: speechRecognizer.StartParams = {
      sessionId: this.sessionId,
      audioInfo: {
        audioType: 'pcm',
        sampleRate: 16000,
        soundChannel: 1,
        sampleBit: 16
      },
      extraParams: extraParams
    };
    try {
      this.started = true;
      this.engine?.startListening(params);
    } catch (e) {
      this.started = false;
      const err = e as BusinessError;
      this.onError(`开始录音失败: ${err.message}`);
    }
  }

  stop(): void {
    if (this.engine !== null && this.started) {
      this.engine.finish(this.sessionId);
    }
  }

  shutdown(): void {
    this.engine?.shutdown();
    this.engine = null;
  }
}
