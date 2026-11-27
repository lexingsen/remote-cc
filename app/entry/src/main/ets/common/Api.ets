import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { settings } from './Settings';
import {
  ApiErrorBody,
  ImageInput,
  MessagesResp,
  NewSessionResp,
  PairResp,
  SessionDetail,
  SessionsResp,
  TurnEvent,
  WorkspacesResp
} from '../model/Types';

/** 预置在 Hap 里的自建 CA，Network Kit 的 caPath 接受目录。 */
const CA_PATH: string = '/data/storage/el1/bundle/entry/resources/resfile/appCaCert';

export interface TurnHandlers {
  onEvent: (ev: TurnEvent) => void;
  onError: (msg: string) => void;
  onEnd: () => void;
}

interface PairBody {
  code: string;
  device_name: string;
}

interface WorkspaceBody {
  workspace: string;
}

interface TurnBody {
  text: string;
  model?: string;
  images?: ImageInput[];
}

function errorText(text: string, code: number): string {
  try {
    const body = JSON.parse(text) as ApiErrorBody;
    if (body.error !== undefined && body.error.length > 0) {
      return body.error;
    }
  } catch (e) {
    // 非 JSON 错误体，退回状态码
  }
  return `请求失败 (HTTP ${code})`;
}

function baseHeaders(withAuth: boolean): Record<string, string> {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json'
  };
  if (withAuth && settings.token.length > 0) {
    headers['Authorization'] = `Bearer ${settings.token}`;
  }
  return headers;
}

async function call<T>(method: http.RequestMethod, path: string, body: string | null,
  withAuth: boolean, readTimeoutMs: number = 30000): Promise<T> {
  const req = http.createHttp();
  try {
    const options: http.HttpRequestOptions = {
      method: method,
      header: baseHeaders(withAuth),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000,
      readTimeout: readTimeoutMs,
      caPath: CA_PATH
    };
    if (body !== null) {
      options.extraData = body;
    }
    const resp = await req.request(settings.normalizedBaseUrl() + path, options);
    const text: string = resp.result as string;
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      throw new Error(errorText(text, resp.responseCode));
    }
    return JSON.parse(text) as T;
  } finally {
    req.destroy();
  }
}

export class Api {
  async pair(code: string, deviceName: string): Promise<PairResp> {
    const body: PairBody = { code: code, device_name: deviceName };
    return await call<PairResp>(http.RequestMethod.POST, '/v1/pair', JSON.stringify(body), false);
  }

  async workspaces(): Promise<WorkspacesResp> {
    return await call<WorkspacesResp>(http.RequestMethod.GET, '/v1/workspaces', null, true);
  }

  async sessions(): Promise<SessionsResp> {
    return await call<SessionsResp>(http.RequestMethod.GET, '/v1/sessions', null, true);
  }

  async sessionDetail(id: string): Promise<SessionDetail> {
    return await call<SessionDetail>(http.RequestMethod.GET, `/v1/sessions/${id}`, null, true);
  }

  async messages(id: string): Promise<MessagesResp> {
    return await call<MessagesResp>(http.RequestMethod.GET,
      `/v1/sessions/${id}/messages?limit=120`, null, true, 120000);
  }

  /** 懒加载历史消息里的原图字节。 */
  async imageBytes(sessionId: string, msgId: string, index: number): Promise<ArrayBuffer> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      if (settings.token.length > 0) {
        headers['Authorization'] = `Bearer ${settings.token}`;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 60000,
        caPath: CA_PATH
      };
      const path: string = `/v1/sessions/${sessionId}/messages/${msgId}/images/${index}`;
      const resp = await req.request(settings.normalizedBaseUrl() + path, options);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`图片加载失败 (HTTP ${resp.responseCode})`);
      }
      return resp.result as ArrayBuffer;
    } finally {
      req.destroy();
    }
  }

  async createSession(workspace: string): Promise<NewSessionResp> {
    const body: WorkspaceBody = { workspace: workspace };
    return await call<NewSessionResp>(http.RequestMethod.POST, '/v1/sessions', JSON.stringify(body), true);
  }

  async cancelTurn(turnId: string): Promise<void> {
    await call<Object>(http.RequestMethod.POST, `/v1/turns/${turnId}/cancel`, null, true);
  }

  /**
   * 发起一个回合并流式接收 NDJSON。返回 http 句柄，调用 destroy() 可中断。
   */
  streamTurn(sessionId: string, text: string, images: ImageInput[], model: string,
    handlers: TurnHandlers): http.HttpRequest {
    const req = http.createHttp();
    const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    let buffer: string = '';
    let ended: boolean = false;

    const dispatch = (line: string): void => {
      try {
        const ev = JSON.parse(line) as TurnEvent;
        handlers.onEvent(ev);
      } catch (e) {
        // 忽略半行/非 JSON 数据
      }
    };

    const endOnce = (): void => {
      if (ended) {
        return;
      }
      ended = true;
      try {
        req.off('dataReceive');
        req.off('dataEnd');
      } catch (e) {
        // 已释放
      }
      req.destroy();
      handlers.onEnd();
    };

    req.on('dataReceive', (data: ArrayBuffer) => {
      buffer += decoder.decodeWithStream(new Uint8Array(data), { stream: true });
      let idx: number = buffer.indexOf('\n');
      while (idx >= 0) {
        const line: string = buffer.substring(0, idx).trim();
        buffer = buffer.substring(idx + 1);
        if (line.length > 0) {
          dispatch(line);
        }
        idx = buffer.indexOf('\n');
      }
    });

    req.on('dataEnd', () => {
      const tail: string = buffer.trim();
      buffer = '';
      if (tail.length > 0) {
        dispatch(tail);
      }
      endOnce();
    });

    const payload: TurnBody = { text: text };
    if (model.length > 0) {
      payload.model = model;
    }
    if (images.length > 0) {
      payload.images = images;
    }
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: baseHeaders(true),
      extraData: JSON.stringify(payload),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000,
      readTimeout: 1800000,
      caPath: CA_PATH
    };

    req.requestInStream(settings.normalizedBaseUrl() + `/v1/sessions/${sessionId}/turns`, options)
      .then((code: number) => {
        if (code >= 400) {
          handlers.onError(`服务器返回 HTTP ${code}`);
          endOnce();
        }
      })
      .catch((err: BusinessError) => {
        handlers.onError(err.message);
        endOnce();
      });

    return req;
  }
}

export const api: Api = new Api();
