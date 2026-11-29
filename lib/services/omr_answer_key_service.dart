import '../models/exam_models.dart';

class OmrAnswerKeyItem {
  final int sourceIndex;
  final QuestionModel question;
  final bool isTrueFalse;
  final String expectedAnswer;
  final List<String> options;

  const OmrAnswerKeyItem({
    required this.sourceIndex,
    required this.question,
    required this.isTrueFalse,
    required this.expectedAnswer,
    required this.options,
  });
}

class OmrAnswerKeySet {
  final List<OmrAnswerKeyItem> trueFalseItems;
  final List<OmrAnswerKeyItem> mcqItems;

  const OmrAnswerKeySet({
    required this.trueFalseItems,
    required this.mcqItems,
  });

  List<OmrAnswerKeyItem> get items =>
      List.unmodifiable([...trueFalseItems, ...mcqItems]);

  int get trueFalseCount => trueFalseItems.length;
  int get mcqCount => mcqItems.length;
  int get totalCount => trueFalseCount + mcqCount;
}

/// مصدر عدد فقرات ورقة التظليل هو مفاتيح الإجابة الفعلية، لا الأعداد
/// الافتراضية المحفوظة في إعدادات إنشاء الاختبار.
class OmrAnswerKeyService {
  static OmrAnswerKeySet resolve(ExamModel exam) {
    if (exam.examType != ExamType.automated) {
      throw ArgumentError('مفتاح إجابة OMR متاح للاختبارات المؤتمتة فقط.');
    }

    final tfOptions = exam.isArabic ? const ['ص', 'خ'] : const ['T', 'F'];
    final List<String> mcqOptions;
    switch (exam.automatedConfig.choiceSymbolType) {
      case ChoiceSymbolType.numbers:
        mcqOptions = exam.isArabic
            ? const ['١', '٢', '٣', '٤']
            : const ['1', '2', '3', '4'];
        break;
      case ChoiceSymbolType.englishLetters:
        mcqOptions = const ['A', 'B', 'C', 'D'];
        break;
      case ChoiceSymbolType.arabicLetters:
        mcqOptions = exam.isArabic
            ? const ['أ', 'ب', 'جـ', 'د']
            : const ['A', 'B', 'C', 'D'];
        break;
    }

    String normalize(String value) => value
        .trim()
        .replaceAll('ـ', '')
        .replaceAll(RegExp(r'[\u064B-\u0652\u200B-\u200F\uFEFF\s]'), '')
        .toUpperCase();

    final normalizedTf = tfOptions.map(normalize).toSet();
    final normalizedMcq = mcqOptions.map(normalize).toSet();
    final trueFalse = <OmrAnswerKeyItem>[];
    final mcq = <OmrAnswerKeyItem>[];

    for (var index = 0; index < exam.questions.length; index++) {
      final question = exam.questions[index];
      if (question.id.startsWith('page_break_')) continue;

      final key = normalize(question.answerKey);
      // الفقرة التي لم يُحدد مفتاحها لا تُحسب ضمن ورقة التظليل.
      if (key.isEmpty) continue;

      if (normalizedTf.contains(key)) {
        trueFalse.add(OmrAnswerKeyItem(
          sourceIndex: index,
          question: question,
          isTrueFalse: true,
          expectedAnswer: key,
          options: List.unmodifiable(tfOptions),
        ));
      } else if (normalizedMcq.contains(key)) {
        mcq.add(OmrAnswerKeyItem(
          sourceIndex: index,
          question: question,
          isTrueFalse: false,
          expectedAnswer: key,
          options: List.unmodifiable(mcqOptions),
        ));
      } else {
        throw StateError(
          'مفتاح الإجابة في الفقرة رقم ${index + 1} غير متوافق مع رموز الاختبار. راجع مفتاح الإجابة ونوع البدائل.',
        );
      }
    }

    if (trueFalse.isEmpty && mcq.isEmpty) {
      throw StateError('لم يُعثر على إجابات معتمدة في مفتاح الاختبار. أدخل مفاتيح الإجابة أولاً.');
    }

    return OmrAnswerKeySet(
      trueFalseItems: List.unmodifiable(trueFalse),
      mcqItems: List.unmodifiable(mcq),
    );
  }
}
