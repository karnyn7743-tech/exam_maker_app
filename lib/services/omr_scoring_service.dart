import '../models/exam_models.dart';
import 'omr_answer_key_service.dart';

enum OmrAnswerStatus { correct, incorrect, blank, multiple, invalidKey, invalidSelection }

class OmrItemResult {
  final int questionNumber;
  final String expected;
  final List<String> selected;
  final double mark;
  final double earnedMark;
  final OmrAnswerStatus status;
  const OmrItemResult({
    required this.questionNumber,
    required this.expected,
    required this.selected,
    required this.mark,
    required this.earnedMark,
    required this.status,
  });

  // الخطأ أو التظليل المتعدد لا يمنع اعتماد الدرجة؛ يحتسب صفراً فقط.
  bool get requiresReview => status == OmrAnswerStatus.invalidKey;
}

class OmrScoringResult {
  final List<OmrItemResult> items;
  final double earnedMark, maximumMark;
  final int correctCount, incorrectCount, blankCount, reviewCount;
  const OmrScoringResult({
    required this.items,
    required this.earnedMark,
    required this.maximumMark,
    required this.correctCount,
    required this.incorrectCount,
    required this.blankCount,
    required this.reviewCount,
  });

  bool get canBeAutomaticallyFinalized => reviewCount == 0;
}

/// تصحيح حتمي: مفتاح الإجابة يحدد الفقرات والبدائل، والإجابة الخاطئة لا تمنع الحفظ.
class OmrScoringService {
  static OmrScoringResult score({
    required ExamModel exam,
    required List<List<String>> detectedSelections,
  }) {
    final answerKey = OmrAnswerKeyService.resolve(exam);
    final keyedItems = answerKey.items;
    if (detectedSelections.length != keyedItems.length) {
      throw ArgumentError(
        'عدد نتائج قراءة الدوائر لا يطابق عدد فقرات مفتاح الإجابة (${keyedItems.length}).',
      );
    }

    final items = <OmrItemResult>[];
    var earned = 0.0;
    var correct = 0;
    var incorrect = 0;
    var blank = 0;

    for (var i = 0; i < keyedItems.length; i++) {
      final keyItem = keyedItems[i];
      final question = keyItem.question;
      final allowed = keyItem.options.map(_normalize).toList(growable: false);
      final expected = _normalize(keyItem.expectedAnswer);
      final selected = detectedSelections[i]
          .map(_normalize)
          .where((value) => value.isNotEmpty)
          .toList(growable: false);

      late OmrAnswerStatus status;
      var itemEarned = 0.0;
      if (selected.isEmpty) {
        status = OmrAnswerStatus.blank;
        blank++;
      } else if (selected.length > 1) {
        status = OmrAnswerStatus.multiple;
        incorrect++;
      } else if (!allowed.contains(selected.single)) {
        status = OmrAnswerStatus.invalidSelection;
        incorrect++;
      } else if (selected.single == expected) {
        status = OmrAnswerStatus.correct;
        itemEarned = question.mark;
        earned += itemEarned;
        correct++;
      } else {
        status = OmrAnswerStatus.incorrect;
        incorrect++;
      }

      final int itemIndex = keyItem.isTrueFalse
          ? answerKey.trueFalseItems.indexOf(keyItem)
          : answerKey.mcqItems.indexOf(keyItem);
      final int questionNumber = keyItem.isTrueFalse
          ? itemIndex + 1
          : exam.automatedConfig.mcqStartNumber + itemIndex;

      items.add(OmrItemResult(
        questionNumber: questionNumber,
        expected: expected,
        selected: selected,
        mark: question.mark,
        earnedMark: itemEarned,
        status: status,
      ));
    }

    return OmrScoringResult(
      items: List.unmodifiable(items),
      earnedMark: earned,
      maximumMark: items.fold<double>(0, (sum, item) => sum + item.mark),
      correctCount: correct,
      incorrectCount: incorrect,
      blankCount: blank,
      reviewCount: 0,
    );
  }

  static String _normalize(String value) => value
      .trim()
      .replaceAll('ـ', '')
      .replaceAll(RegExp(r'[\u200B-\u200F\uFEFF\s]'), '')
      .toUpperCase();
}
