/**
 * Bidirectional control channel for Claude Code's `stream-json` protocol:
 * - Outgoing `control_request` frames matched by `request_id` to incoming
 *   `control_response` frames.
 * - Responses (`respond` / `refuse`) to incoming CLI `control_request` frames
 *   (e.g. `can_use_tool`, `elicitation`, `hook_callback`).
 */

import { PluginError } from '@baocode/api';

export type JsonRecord = Record<string, unknown>;

export class ControlError extends PluginError {
  readonly subtype: string;

  constructor(subtype: string, message: string, code = 'CLAUDE_CONTROL_ERROR') {
    super(code, `${subtype}: ${message}`, { details: { subtype } });
    this.name = 'ControlError';
    this.subtype = subtype;
  }
}

interface PendingControlRequest {
  readonly subtype: string;
  readonly resolve: (payload: JsonRecord) => void;
  readonly reject: (error: Error) => void;
  readonly timer: ReturnType<typeof setTimeout>;
  readonly cleanupAbort?: () => void;
}

export class ControlChannel {
  private readonly writeMessage: (message: JsonRecord) => Promise<void> | void;
  private readonly pending = new Map<string, PendingControlRequest>();
  private nextId = 0;

  constructor(writeMessage: (message: JsonRecord) => Promise<void> | void) {
    this.writeMessage = writeMessage;
  }

  get pendingCount(): number {
    return this.pending.size;
  }

  /**
   * Sends a `control_request` frame to the CLI and awaits its `control_response`.
   */
  request(
    subtype: string,
    fields: JsonRecord = {},
    options?: { timeoutMs?: number; signal?: AbortSignal },
  ): Promise<JsonRecord> {
    const timeoutMs = options?.timeoutMs ?? 60_000;
    const signal = options?.signal;

    if (signal?.aborted) {
      return Promise.reject(
        new ControlError(
          subtype,
          String(signal.reason ?? 'Request cancelled'),
          'CANCELLED',
        ),
      );
    }

    const id = `baocode-${++this.nextId}`;

    return new Promise<JsonRecord>((resolve, reject) => {
      let settled = false;
      const finish = (fn: () => void) => {
        if (settled) return;
        settled = true;
        const entry = this.pending.get(id);
        if (entry) {
          clearTimeout(entry.timer);
          entry.cleanupAbort?.();
          this.pending.delete(id);
        }
        fn();
      };

      const timer = setTimeout(() => {
        finish(() =>
          reject(new ControlError(subtype, 'no response', 'TIMEOUT')),
        );
      }, timeoutMs);

      let cleanupAbort: (() => void) | undefined;
      if (signal) {
        const onAbort = () => {
          finish(() =>
            reject(
              new ControlError(
                subtype,
                String(signal.reason ?? 'Request cancelled'),
                'CANCELLED',
              ),
            ),
          );
        };
        signal.addEventListener('abort', onAbort, { once: true });
        cleanupAbort = () => signal.removeEventListener('abort', onAbort);
      }

      this.pending.set(id, {
        subtype,
        resolve: (payload) => finish(() => resolve(payload)),
        reject: (error) => finish(() => reject(error)),
        timer,
        cleanupAbort,
      });

      try {
        const result = this.writeMessage({
          type: 'control_request',
          request_id: id,
          request: { subtype, ...fields },
        });
        if (result && typeof (result as Promise<void>).then === 'function') {
          void (result as Promise<void>).catch((err) => {
            finish(() =>
              reject(
                new ControlError(
                  subtype,
                  err instanceof Error ? err.message : String(err),
                ),
              ),
            );
          });
        }
      } catch (err) {
        finish(() =>
          reject(
            new ControlError(
              subtype,
              err instanceof Error ? err.message : String(err),
            ),
          ),
        );
      }
    });
  }

  /**
   * Consumes an incoming `control_response` frame if it matches a pending request.
   * Returns `true` if `message.type === 'control_response'`.
   */
  receive(message: JsonRecord): boolean {
    if (message.type !== 'control_response') return false;
    const response = message.response;
    if (!response || typeof response !== 'object' || Array.isArray(response)) {
      return false;
    }
    const resp = response as JsonRecord;
    const requestId =
      typeof resp.request_id === 'string' ? resp.request_id : '';
    const entry = this.pending.get(requestId);
    if (!entry) return true;

    if (resp.subtype === 'success') {
      const payload =
        resp.response &&
        typeof resp.response === 'object' &&
        !Array.isArray(resp.response)
          ? (resp.response as JsonRecord)
          : {};
      entry.resolve(payload);
    } else {
      entry.reject(
        new ControlError(
          entry.subtype,
          typeof resp.error === 'string' && resp.error.length > 0
            ? resp.error
            : 'failed',
        ),
      );
    }
    return true;
  }

  /**
   * Answers an incoming CLI `control_request` with success payload.
   */
  respond(requestId: string, payload: JsonRecord): Promise<void> | void {
    return this.writeMessage({
      type: 'control_response',
      response: {
        subtype: 'success',
        request_id: requestId,
        response: payload,
      },
    });
  }

  /**
   * Refuses an incoming CLI `control_request` with an error string.
   */
  refuse(requestId: string, error: string): Promise<void> | void {
    return this.writeMessage({
      type: 'control_response',
      response: {
        subtype: 'error',
        request_id: requestId,
        error,
      },
    });
  }

  /**
   * Rejects every in-flight outgoing request (e.g. on process exit or dispose).
   */
  failAll(reason: string): void {
    const entries = [...this.pending.values()];
    this.pending.clear();
    for (const entry of entries) {
      clearTimeout(entry.timer);
      entry.cleanupAbort?.();
      entry.reject(new ControlError(entry.subtype, reason));
    }
  }
}
