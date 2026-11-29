import 'dart:convert';

import '../models/exam_models.dart';

/// بيانات تعريف تخطيط ورقة التظليل؛ مستقلة عن QR الطالب الموجود أسفل الورقة.
class OmrLayoutMetadata {
  static const String kind = 'omr_layout';
  static const int currentVersion = 1;

  static int mcqStartNumber({
    required int trueFalseCount,
    required int mcqCount,
    required bool continuesNumbering,
  }) {
    if (mcqCount <= 0) return 0;
    return continuesNumbering ? trueFalseCount + 1 : 1;
  }

  static Map<String, dynamic> build({
    required ExamModel exam,
    required int trueFalseCount,
    required int mcqCount,
  }) {
    final tfGroups = (trueFalseCount + 19) ~/ 20;
    final mcqGroups = (mcqCount + 19) ~/ 20;
    return <String, dynamic>{
      'kind': kind,
      'version': currentVersion,
      'paper': 'A5',
      'tfCount': trueFalseCount,
      'mcqCount': mcqCount,
      'tfRows': tfGroups * 3,
      'mcqRows': mcqCount == 0 ? 0 : 1 + mcqGroups * 5,
      'mcqStart': mcqStartNumber(
        trueFalseCount: trueFalseCount,
        mcqCount: mcqCount,
        continuesNumbering: exam.automatedConfig.mcqContinuesNumbering,
      ),
      'choice': exam.automatedConfig.choiceSymbolType.name,
      'direction': exam.isArabic ? 'rtl' : 'ltr',
    };
  }

  static String encode({
    required ExamModel exam,
    required int trueFalseCount,
    required int mcqCount,
  }) =>
      jsonEncode(build(
        exam: exam,
        trueFalseCount: trueFalseCount,
        mcqCount: mcqCount,
      ));

  static Map<String, dynamic>? tryDecode(String rawValue) {
    try {
      final decoded = jsonDecode(rawValue);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      if (map['kind'] != kind) return null;
      return map;
    } catch (_) {
      return null;
    }
  }

  static void validateForExam({
    required Map<String, dynamic> metadata,
    required ExamModel exam,
    required int trueFalseCount,
    required int mcqCount,
  }) {
    final expected = build(
      exam: exam,
      trueFalseCount: trueFalseCount,
      mcqCount: mcqCount,
    );
    for (final key in const [
      'version',
      'paper',
      'tfCount',
      'mcqCount',
      'tfRows',
      'mcqRows',
      'mcqStart',
      'choice',
      'direction',
    ]) {
      if (metadata[key]?.toString() != expected[key].toString()) {
        throw FormatException(
          'بيانات تخطيط ورقة التظليل لا تطابق الاختبار الحالي (الحقل: $key).',
        );
      }
    }
  }
}
