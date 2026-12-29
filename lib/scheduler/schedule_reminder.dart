/// Prompt reminder injected into all local kernels and plugins so every agent
/// uses BaoCode's built-in `baocode-schedule` CLI instead of native/plugin
/// scheduling or shell-sleep polling tools.
abstract final class ScheduleReminder {
  /// Concise `<system-reminder>` injected once per local kernel/plugin session
  /// while BaoCode's built-in scheduler is running.
  ///
  /// Never includes any credentials or tokens (the CLI authenticates via
  /// environment variables injected into child processes).
  static const note =
      '<system-reminder>BaoCode Built-in Scheduler: to schedule future, '
      'delayed, or recurring tasks, run the `baocode-schedule` CLI in your '
      'shell (already on PATH and pre-authenticated via environment variables; '
      'tasks persist across restarts and deliver prompts back to this session '
      'or a new chat):\n'
      '- `baocode-schedule create (--cron "<5-field>" | --in <dur> | --at <iso>) '
      '--prompt "<text>" [--name "<name>"] [--max-runs <n>] [--new-chat] '
      '[--cwd <dir>]`\n'
      '- `baocode-schedule list [--all] [--session <id>] [--json]`\n'
      '- `baocode-schedule get <id> | pause <id> | resume <id> | delete <id>`\n'
      '- `baocode-schedule --help`\n'
      'IMPORTANT: NEVER use any built-in agent or plugin scheduling, timer, '
      'cron, or loop tools (such as `CronCreate`, `CronDelete`, '
      '`ScheduleWakeup`, `schedule`, `/loop`, shell `sleep` polling, or OS '
      '`crontab`/`schtasks`) — ALWAYS use `baocode-schedule` instead.'
      '</system-reminder>';
}
