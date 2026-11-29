import 'package:flutter_test/flutter_test.dart';
import 'package:exam_maker_app/models/exam_models.dart';
import 'package:exam_maker_app/services/omr_layout_metadata.dart';

ExamModel _exam({
  int trueFalseCount = 15,
  int mcqCount = 12,
  bool continues = true,
}) {
  final now = DateTime(2026, 1, 1);
  return ExamModel(
    id: 'omr-layout-test',
    fileName: 'omr-layout-test',
    examType: ExamType.automated,
    automatedConfig: AutomatedExamConfig(
      trueFalseCount: trueFalseCount,
      mcqCount: mcqCount,
      mcqContinuesNumbering: continues,
    ),
    createdAt: now,
    updatedAt: now,
    header: HeaderModel(),
    questions: const [],
  );
}

void main() {
  group('OmrLayoutMetadata', () {
    test('calculates row counts and continuing MCQ numbering dynamically', () {
      final metadata = OmrLayoutMetadata.build(
        exam: _exam(),
        trueFalseCount: 15,
        mcqCount: 12,
      );

      expect(metadata['paper'], 'A5');
      expect(metadata['tfCount'], 15);
      expect(metadata['mcqCount'], 12);
      expect(metadata['tfRows'], 3);
      expect(metadata['mcqRows'], 6);
      expect(metadata['mcqStart'], 16);
    });

    test('starts MCQ numbering from one when restart mode is selected', () {
      final metadata = OmrLayoutMetadata.build(
        exam: _exam(continues: false),
        trueFalseCount: 15,
        mcqCount: 12,
      );

      expect(metadata['mcqStart'], 1);
    });

    test('uses all 17 rows at the maximum of 40 items per type', () {
      final metadata = OmrLayoutMetadata.build(
        exam: _exam(trueFalseCount: 40, mcqCount: 40),
        trueFalseCount: 40,
        mcqCount: 40,
      );

      expect(metadata['tfRows'], 6);
      expect(metadata['mcqRows'], 11);
      expect(metadata['mcqStart'], 41);
    });
  });
}
