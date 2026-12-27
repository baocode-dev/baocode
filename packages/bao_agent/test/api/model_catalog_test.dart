import 'package:bao_agent/src/api/model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ModelCatalog.resolve', () {
    test('maps fable alias to ANTHROPIC_DEFAULT_FABLE_MODEL when set', () {
      final catalog = ModelCatalog({
        'ANTHROPIC_DEFAULT_FABLE_MODEL': ' custom/fable-proxy ',
      });
      expect(catalog.resolve('fable'), 'custom/fable-proxy');
      expect(catalog.resolve('FABLE[1m]'), 'custom/fable-proxy');
    });

    test(
      'falls back to default fable model when env var is unset or blank',
      () {
        expect(ModelCatalog().resolve('fable'), 'claude-fable-5-2');
        expect(
          ModelCatalog({'ANTHROPIC_DEFAULT_FABLE_MODEL': '   '})
              .resolve('fable'),
          'claude-fable-5-2',
        );
      },
    );
  });
}
