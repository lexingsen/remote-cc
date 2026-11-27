export interface LiveInfo {
  pid?: number;
  status?: string;
  kind?: string;
  name?: string;
}

export interface SessionMeta {
  id: string;
  project: string;
  cwd?: string;
  title?: string;
  preview?: string;
  model?: string;
  updated_at: number;
  created_at: number;
  size: number;
  path: string;
  live?: LiveInfo;
}

export interface SessionsResp {
  sessions: SessionMeta[];
}

export interface Workspace {
  name: string;
  path: string;
  permission: string;
}

export interface WorkspacesResp {
  workspaces: Workspace[];
}

export interface NewSessionResp {
  id: string;
  workspace: string;
  path: string;
}

export interface PairResp {
  device_id: string;
  token: string;
  name: string;
}

export interface ApiErrorBody {
  error: string;
}

export interface ImageInput {
  media_type: string;
  data: string;
}

export interface MsgBlock {
  kind: string;
  text?: string;
  thinking?: string;
  id?: string;
  name?: string;
  input?: Object;
  tool_use_id?: string;
  content?: string;
  is_error?: boolean;
  media_type?: string;
  data?: string;
  index?: number;
}

export interface Message {
  uuid: string;
  role: string;
  ts?: string;
  model?: string;
  blocks: MsgBlock[];
  usage?: Object;
  sidechain: boolean;
}

export interface MessagesResp {
  session_id: string;
  messages: Message[];
}

export interface SessionDetail {
  session: SessionMeta;
  active_turn_id?: string;
}

export interface TurnEvent {
  type: string;
  seq?: number;
  turn_id?: string;
  text?: string;
  message?: string;
  status?: string;
  cost_usd?: number;
  result?: string;
  error?: string;
  blocks?: MsgBlock[];
  name?: string;
  id?: string;
  input?: Object;
  tool_use_id?: string;
  is_error?: boolean;
  preview?: string;
  session_id?: string;
  model?: string;
}

/** 服务端 Option 字段会序列化成 null，ArkTS 里需要同时防 undefined 和 null。 */
export function isText(v: string | undefined | null): boolean {
  return v !== undefined && v !== null && v.length > 0;
}

export function pickText(v: string | undefined | null, fallback: string): string {
  return isText(v) ? v as string : fallback;
}

export function shortModel(model: string | undefined | null): string {
  if (!isText(model)) {
    return 'Claude';
  }
  const parts: string[] = (model as string).split('/');
  return parts[parts.length - 1];
}

export interface ChatParams {
  id: string;
  title: string;
  isNew: boolean;
  workspace: string;
}
