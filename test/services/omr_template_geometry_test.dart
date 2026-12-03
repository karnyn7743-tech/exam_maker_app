import 'package:flutter_test/flutter_test.dart';
import 'package:exam_maker_app/models/exam_models.dart';
import 'package:exam_maker_app/services/omr_template_geometry.dart';

ExamModel buildExam({required int tf, required int mcq, bool arabic = true}) {
  final questions = <QuestionModel>[];
  for (var i = 0; i < tf; i++) {
    questions.add(QuestionModel(
      id: 'tf${i + 1}', title: 'TF${i + 1}', spans: [],
      answerKey: 'ص', mark: 1,
    ));
  }
  for (var i = 0; i < mcq; i++) {
    questions.add(QuestionModel(
      id: 'mcq${i + 1}', title: 'MCQ${i + 1}', spans: [],
      answerKey: 'أ', mark: 1,
    ));
  }
  return ExamModel(
    id: 'geometry-test',
    fileName: 'geometry-test.exam',
    examType: ExamType.automated,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
    header: HeaderModel(),
    isArabic: arabic,
    automatedConfig: AutomatedExamConfig(
      trueFalseCount: tf,
      mcqCount: mcq,
      choiceSymbolType: ChoiceSymbolType.arabicLetters,
    ),
    questions: questions,
  );
}

void main() {
  test('places up to 20 true/false questions across one horizontal row', () {
    final groups = OmrTemplateGeometry.buildQuestionGroups(
      buildExam(tf: 20, mcq: 0),
    );
    expect(groups, hasLength(20));
    expect(groups.first, hasLength(2));
    expect(groups[0][0].y, closeTo(groups[19][0].y, 0.000001));
    expect(groups[0][0].x, isNot(closeTo(groups[19][0].x, 0.000001)));
    expect(groups.first[0].y, isNot(groups.first[1].y));
  });

  test('starts a second true/false group after question 20', () {
    final groups = OmrTemplateGeometry.buildQuestionGroups(
      buildExam(tf: 21, mcq: 0),
    );
    expect(groups, hasLength(21));
    expect(groups[0][0].y, isNot(groups[20][0].y));
    expect(groups[20][0].x, closeTo(groups[0][0].x, 0.000001));
  });

  test('places MCQ options in four rows and starts second group after 20', () {
    final exam = buildExam(tf: 0, mcq: 21);
    exam.automatedConfig.choiceSymbolType = ChoiceSymbolType.numbers;
    for (final question in exam.questions) {
      question.answerKey = '١';
    }
    final groups = OmrTemplateGeometry.buildQuestionGroups(exam);
    expect(groups, hasLength(21));
    expect(groups.first, hasLength(4));
    expect(groups.first.map((b) => b.option).toList(), ['١', '٢', '٣', '٤']);
    expect(groups[0][0].y, isNot(groups[0][1].y));
    expect(groups[20][0].x, closeTo(groups[0][0].x, 0.000001));
    expect(groups[0][0].y, isNot(groups[20][0].y));
  });

  test('aligns second true/false group under matching first-group columns', () {
    final groups = OmrTemplateGeometry.buildQuestionGroups(
      buildExam(tf: 30, mcq: 0),
    );
    expect(groups[20][0].x, closeTo(groups[0][0].x, 0.000001));
    expect(groups[29][0].x, closeTo(groups[9][0].x, 0.000001));
    expect(groups[20][0].y, isNot(closeTo(groups[0][0].y, 0.000001)));
  });

  test('aligns second MCQ group under matching first-group columns', () {
    final groups = OmrTemplateGeometry.buildQuestionGroups(
      buildExam(tf: 0, mcq: 30),
    );
    expect(groups[20][0].x, closeTo(groups[0][0].x, 0.000001));
    expect(groups[29][0].x, closeTo(groups[9][0].x, 0.000001));
    expect(groups[20][0].y, isNot(closeTo(groups[0][0].y, 0.000001)));
  });

  test('keeps second-group columns aligned for boundary counts', () {
    for (final count in [21, 30, 40]) {
      final tfGroups = OmrTemplateGeometry.buildQuestionGroups(
        buildExam(tf: count, mcq: 0),
      );
      final mcqGroups = OmrTemplateGeometry.buildQuestionGroups(
        buildExam(tf: 0, mcq: count),
      );
      for (final groups in [tfGroups, mcqGroups]) {
        expect(groups[20][0].x, closeTo(groups[0][0].x, 0.000001));
        expect(groups[count - 1][0].x,
            closeTo(groups[count - 21][0].x, 0.000001));
        expect(groups[20][0].y, isNot(closeTo(groups[0][0].y, 0.000001)));
      }
    }
  });

  test('supports the requested question-count boundaries for both types', () {
    for (final count in [1, 19, 20, 21, 30, 40]) {
      final tfGroups = OmrTemplateGeometry.buildQuestionGroups(
        buildExam(tf: count, mcq: 0),
      );
      final mcqGroups = OmrTemplateGeometry.buildQuestionGroups(
        buildExam(tf: 0, mcq: count),
      );
      expect(tfGroups, hasLength(count));
      expect(mcqGroups, hasLength(count));
      expect(tfGroups.every((group) => group.length == 2), isTrue);
      expect(mcqGroups.every((group) => group.length == 4), isTrue);
    }
  });

  test('keeps every bubble inside the A5 page at the 40 + 40 maximum', () {
    final groups = OmrTemplateGeometry.buildQuestionGroups(
      buildExam(tf: 40, mcq: 40),
    );
    expect(groups, hasLength(80));
    for (final group in groups) {
      for (final bubble in group) {
        expect(bubble.x, greaterThan(0));
        expect(bubble.x, lessThan(1));
        expect(bubble.y, greaterThan(0));
        expect(bubble.y, lessThan(1));
        expect(bubble.radius, greaterThan(0));
      }
    }
  });
}
