import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/link/interaction_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a paired client receives the optional preview with each option', () {
    final encoded = InteractionCodec.encode(
      const QuestionRequest(
        id: 'ask',
        title: 'Choose',
        questions: [
          Question(
            prompt: 'Which?',
            options: [
              QuestionOption('A', preview: 'Before and after'),
              QuestionOption('B'),
            ],
          ),
        ],
      ),
    );
    expect(((encoded['questions'] as List).single as Map)['options'], [
      {'label': 'A', 'preview': 'Before and after'},
      {'label': 'B'},
    ]);
  });
}
