import type {
  AnthropicSseEvent,
  PluginErrorOptions,
} from './api.d.ts';

export type * from './api.d.ts';

/**
 * Structured error propagated across the Bun <-> Dart plugin boundary.
 */
export class PluginError extends Error {
  readonly code: string;
  readonly statusCode?: number;
  readonly retryable: boolean;
  readonly details?: Record<string, unknown>;

  constructor(code: string, message: string, options?: PluginErrorOptions) {
    super(message);
    this.name = 'PluginError';
    this.code = code;
    this.statusCode = options?.statusCode;
    this.retryable = options?.retryable === true;
    this.details = options?.details;
  }
}

/**
 * Returns true if [error] represents cancellation / AbortError.
 */
export function isAbortError(error: unknown): boolean {
  if (!error || typeof error !== 'object') return false;
  const record = error as { name?: unknown; code?: unknown };
  return (
    record.name === 'AbortError' ||
    record.code === 'ABORT_ERR' ||
    record.code === 'CANCELLED'
  );
}

/**
 * Constructs a typed Anthropic SSE event object.
 */
export function sseEvent(
  event: string,
  data: Record<string, unknown>,
): AnthropicSseEvent {
  return { event, data };
}

/**
 * Convenience generator yielding a standards-compliant Anthropic Messages SSE
 * sequence (`message_start` -> `content_block_start` -> `content_block_delta`*
 * -> `content_block_stop` -> `message_delta` -> `message_stop`) from text
 * chunks.
 */
export async function* createTextSseEvents(options: {
  id?: string;
  model: string;
  chunks: Iterable<string> | AsyncIterable<string>;
  inputTokens?: number;
  outputTokens?: number;
  stopReason?: string;
}): AsyncGenerator<AnthropicSseEvent, void, void> {
  const messageId =
    options.id ?? `msg_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 8)}`;
  const inputTokens = options.inputTokens ?? 0;

  yield sseEvent('message_start', {
    type: 'message_start',
    message: {
      id: messageId,
      type: 'message',
      role: 'assistant',
      model: options.model,
      content: [],
      stop_reason: null,
      stop_sequence: null,
      usage: {
        input_tokens: inputTokens,
        output_tokens: 0,
      },
    },
  });

  yield sseEvent('content_block_start', {
    type: 'content_block_start',
    index: 0,
    content_block: {
      type: 'text',
      text: '',
    },
  });

  let emittedChars = 0;
  for await (const chunk of options.chunks) {
    emittedChars += chunk.length;
    yield sseEvent('content_block_delta', {
      type: 'content_block_delta',
      index: 0,
      delta: {
        type: 'text_delta',
        text: chunk,
      },
    });
  }

  yield sseEvent('content_block_stop', {
    type: 'content_block_stop',
    index: 0,
  });

  const outputTokens =
    options.outputTokens ?? Math.max(1, Math.ceil(emittedChars / 4));

  yield sseEvent('message_delta', {
    type: 'message_delta',
    delta: {
      stop_reason: options.stopReason ?? 'end_turn',
      stop_sequence: null,
    },
    usage: {
      output_tokens: outputTokens,
    },
  });

  yield sseEvent('message_stop', {
    type: 'message_stop',
  });
}
