enum ClaudeOnboardingOutcome { written, alreadyDone, failed }

Future<ClaudeOnboardingOutcome> ensureClaudeOnboarding({
  Map<String, String>? environment,
}) async => ClaudeOnboardingOutcome.failed;

Future<bool> prepareClaudeOnboarding({
  Map<String, String>? environment,
}) async => false;
