/// RTK's entry as the plugins catalog has it (baocode-plugins'
/// `catalog.json`): the tests' example of a tool. The app's own code names
/// no tool (tool_plugins_test.dart checks that).
const rtkEntry = <String, Object?>{
  'id': 'rtk',
  'type': 'tool',
  'label': 'RTK',
  'description': {
    'en': 'Condenses what commands print before the agent reads it.',
    'zh': '在智能体读到之前压缩命令输出。',
  },
  'icon': {'svg': './icon.svg'},
  'tool': {
    'binary': 'rtk',
    'release': {
      'base': 'https://github.com/rtk-ai/rtk/releases/latest/download',
      'checksums': 'checksums.txt',
      'assets': {
        'darwin-arm64': 'rtk-aarch64-apple-darwin.tar.gz',
        'darwin-x64': 'rtk-x86_64-apple-darwin.tar.gz',
        'linux-arm64': 'rtk-aarch64-unknown-linux-gnu.tar.gz',
        'linux-arm64-musl': 'rtk-aarch64-unknown-linux-musl.tar.gz',
        'linux-x64': 'rtk-x86_64-unknown-linux-musl.tar.gz',
        'win-x64': 'rtk-x86_64-pc-windows-msvc.zip',
      },
    },
    'hooks': {
      'PreToolUse': [
        {
          'matcher': 'Bash',
          'hooks': [
            {'type': 'command', 'command': 'rtk hook claude'},
          ],
        },
      ],
    },
    'agents': {
      'codex': {
        'PreToolUse': [
          {
            'matcher': 'Bash',
            'hooks': [
              {'type': 'command', 'command': 'rtk hook codex'},
            ],
          },
        ],
      },
    },
    'instructions':
        '# Command output\n\nCommand output here is condensed to save '
        'tokens. Re-run a command as `rtk bypass <cmd>` only when its result '
        'is unusable.',
  },
};
