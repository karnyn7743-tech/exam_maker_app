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
  }) {
    // حمولة مختصرة لتقليل كثافة QR العلوي وتحسين قراءته من مسافة التصوير.
    final data = build(
      exam: exam,
      trueFalseCount: trueFalseCount,
      mcqCount: mcqCount,
    );
    final choiceCode = data['choice'] == ChoiceSymbolType.numbers.name
        ? 'n'
        : data['choice'] == ChoiceSymbolType.englishLetters.name
            ? 'e'
            : 'a';
    return [
      'OMR1',
      data['tfCount'],
      data['mcqCount'],
      data['tfRows'],
      data['mcqRows'],
      data['mcqStart'],
      choiceCode,
      data['direction'] == 'rtl' ? 'r' : 'l',
    ].join('|');
  }

  static Map<String, dynamic>? tryDecode(String rawValue) {
    try {
      final parts = rawValue.split('|');
      if (parts.length != 8 || parts[0] != 'OMR1') return null;
      final tfCount = int.parse(parts[1]);
      final mcqCount = int.parse(parts[2]);
      final tfRows = int.parse(parts[3]);
      final mcqRows = int.parse(parts[4]);
      final mcqStart = int.parse(parts[5]);
      final choice = switch (parts[6]) {
        'n' => ChoiceSymbolType.numbers.name,
        'e' => ChoiceSymbolType.englishLetters.name,
        'a' => ChoiceSymbolType.arabicLetters.name,
        _ => throw const FormatException('رمز نوع البدائل غير صالح.'),
      };
      final direction = switch (parts[7]) {
        'r' => 'rtl',
        'l' => 'ltr',
        _ => throw const FormatException('رمز الاتجاه غير صالح.'),
      };
      if (tfCount < 0 || tfCount > 40 || mcqCount < 0 || mcqCount > 40 ||
          (tfCount == 0 && mcqCount == 0) ||
          tfRows != ((tfCount + 19) ~/ 20) * 3 ||
          mcqRows != (mcqCount == 0 ? 0 : 1 + ((mcqCount + 19) ~/ 20) * 5) ||
          (mcqCount == 0 && mcqStart != 0) ||
          (mcqCount > 0 && mcqStart != 1 && mcqStart != tfCount + 1)) {
        return null;
      }
      return <String, dynamic>{
        'kind': kind,
        'version': currentVersion,
        'paper': 'A5',
        'tfCount': tfCount,
        'mcqCount': mcqCount,
        'tfRows': tfRows,
        'mcqRows': mcqRows,
        'mcqStart': mcqStart,
        'choice': choice,
        'direction': direction,
      };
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
