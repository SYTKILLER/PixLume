/**
 * 日志条目接口
 */
export interface LogEntry {
  timestamp: Date;
  level: 'DEBUG' | 'INFO' | 'WARN' | 'ERROR';
  category: string;
  message: string;
  data?: any;
}

/**
 * 日志回调函数类型
 */
export type LogCallback = (log: LogEntry) => void;


const SENSITIVE_KEY_PATTERN = /(token|password|passwd|secret|authorization|cookie|mail_address|proxy_pass)/i;

function redactSensitiveString(text: string): string {
  return text
    .replace(/(Bearer\s+)[A-Za-z0-9._~+/-]+=*/gi, '$1***')
    .replace(/(["']?(?:access_?token|refresh_?token|password|passWord|client_secret|hash_secret|authorization|cookie)["']?\s*[:=]\s*["']?)([^"',\s}]+)/gi, '$1***');
}

function sanitizeLogData(value: any, depth: number = 0, seen: Set<any> = new Set()): any {
  if (value === null || value === undefined) return value;
  if (typeof value === 'string') {
    return redactSensitiveString(value);
  }
  if (typeof value !== 'object') return value;
  if (depth >= 4) return '[MaxDepth]';
  if (seen.has(value)) return '[Circular]';
  seen.add(value);
  if (Array.isArray(value)) {
    return value.map(item => sanitizeLogData(item, depth + 1, seen));
  }
  const out: Record<string, any> = {};
  for (const key of Object.keys(value)) {
    if (SENSITIVE_KEY_PATTERN.test(key)) {
      out[key] = '***';
    } else {
      out[key] = sanitizeLogData(value[key], depth + 1, seen);
    }
  }
  return out;
}

/**
 * 日志工具
 */
export class Logger {
  private static instance: Logger;
  private callbacks: LogCallback[] = [];
  private currentLevel: number = 2; // 默认 WARN；Debug 环境由 EntryAbility/WidgetService 显式开启 DEBUG

  private constructor() {}

  static getInstance(): Logger {
    if (!Logger.instance) {
      Logger.instance = new Logger();
    }
    return Logger.instance;
  }

  clearCallback() {
    this.callbacks = []
  }

  // 添加/移除回调
  addCallback(callback: LogCallback): void {
    this.callbacks.push(callback);
  }

  removeCallback(callback: LogCallback): void {
    const index = this.callbacks.indexOf(callback);
    if (index > -1) {
      this.callbacks.splice(index, 1);
    }
  }

  setLevel(level: 'DEBUG' | 'INFO' | 'WARN' | 'ERROR'): void {
    const levels = { DEBUG: 0, INFO: 1, WARN: 2, ERROR: 3 };
    this.currentLevel = levels[level];
  }

  getLevel() {
    return this.currentLevel
  }

  // 核心日志方法
  private log(level: 'DEBUG' | 'INFO' | 'WARN' | 'ERROR', category: string, message: string, data?: any): void {
    const levels = { DEBUG: 0, INFO: 1, WARN: 2, ERROR: 3 };

    if (levels[level] < this.currentLevel) {
      return;
    }

    const logEntry: LogEntry = {
      timestamp: new Date(),
      level,
      category,  // 用于区分不同模块
      message,
      data
    };

    // 发送给所有回调
    this.callbacks.forEach(callback => {
      try {
        callback(logEntry);
      } catch (error) {
        console.error('日志回调错误:', error);
      }
    });

    // 控制台输出
    this.logToConsole(logEntry);
  }

  private logToConsole(log: LogEntry): void {
    const timeStr = log.timestamp.toLocaleTimeString();
    // 构建基础消息部分（脱敏可能误拼接的凭证）
    let message = `[${timeStr}] ${log.level} [${log.category}] ${redactSensitiveString(log.message)}`;

    // 当 data 存在且不为 null 时，尝试脱敏后序列化
    if (log.data !== undefined && log.data !== null) {
      try {
        const sanitized = sanitizeLogData(log.data);
        const serializedData = typeof sanitized === 'string' ? sanitized : JSON.stringify(sanitized);
        if (serializedData !== undefined) {
          message += ` ${serializedData}`;
        }
      } catch (error) {
        message += ` [无法序列化的数据: ${error?.message ?? String(error)}]`;
      }
    }

    // 将最终格式化好的消息输出到控制台
    switch (log.level) {
      case 'DEBUG':
        console.debug(message);
        break;
      case 'INFO':
        console.info(message);
        break;
      case 'WARN':
        console.warn(message);
        break;
      case 'ERROR':
        console.error(message);
        break;
    }
  }

  // 公共日志方法
  debug(category: string, message: string, data?: any): void {
    this.log('DEBUG', category, message, data);
  }

  info(category: string, message: string, data?: any): void {
    this.log('INFO', category, message, data);
  }

  warn(category: string, message: string, data?: any): void {
    this.log('WARN', category, message, data);
  }

  error(category: string, message: string, data?: any): void {
    this.log('ERROR', category, message, data);
  }

}


/**
 * 便捷的 Logger 工厂函数
 * @param category 模块名/分类名
 */
export function createLogger(category: string) {
  const logger = Logger.getInstance();

  return {
    debug: (msg: string, data?: any) => logger.debug(category, msg, data),
    info:  (msg: string, data?: any) => logger.info(category, msg, data),
    warn:  (msg: string, data?: any) => logger.warn(category, msg, data),
    error: (msg: string, data?: any) => logger.error(category, msg, data),
  };
}


