import '../models/exam_models.dart';
import 'omr_answer_key_service.dart';
import 'omr_bubble_detector.dart';
import 'omr_perspective_rectifier.dart';

/// هندسة صفوف ورقة A5؛ يجب أن تبقى أبعادها مطابقة لـ OmrSheetService.
class OmrTemplateGeometry {
  static const double _pageWidth = OmrPerspectiveRectifier.a5PageWidthPt;
  static const double _pageHeight = OmrPerspectiveRectifier.a5PageHeightPt;
  static const double _contentLeft = 1.2 * 28.3465;
  static const double _contentWidth = _pageWidth - (2 * _contentLeft);
  static const double _topMargin = 3 * 2.83465;
  static const double _registrationHeight = 8;
  static const double _registrationGap = 2;
  // Must match OmrSheetService._buildOmrHeader (70pt).
  static const double _headerHeight = 70;
  static const double _headerGap = 5;
  static const double _numberRowHeight = 16;
  static const double _optionRowHeight = 22;
  static const double _sectionTitleHeight = 18;
  static const double _sectionGap = 6;
  static const double _bubbleRadius = 6.75;

  static double get _questionAreaTop =>
      _topMargin + _registrationHeight + _registrationGap +
      _headerHeight + _headerGap;

  static List<List<OmrBubbleSpec>> buildQuestionGroups(ExamModel exam) {
    final answerKey = OmrAnswerKeyService.resolve(exam);
    final tfCount = answerKey.trueFalseCount;
    final mcqCount = answerKey.mcqCount;
    final groups = <List<OmrBubbleSpec>>[];

    final tfGroupCount = (tfCount + 19) ~/ 20;
    final tfSectionHeight =
        tfGroupCount * (_numberRowHeight + 2 * _optionRowHeight);
    final mcqSectionTop = _questionAreaTop +
        tfSectionHeight +
        (tfCount > 0 && mcqCount > 0 ? _sectionGap : 0);

    for (var i = 0; i < tfCount; i++) {
      final groupIndex = i ~/ 20;
      final localIndex = i % 20;
      final groupSize = (tfCount - groupIndex * 20).clamp(0, 20).toInt();
      final x = _questionCenterX(localIndex, tfCount > 20 ? 20 : groupSize, exam.isArabic);
      final firstOptionY = _questionAreaTop +
          groupIndex * (_numberRowHeight + 2 * _optionRowHeight) +
          _numberRowHeight +
          _optionRowHeight / 2;
      groups.add(List.generate(
        2,
        (optionIndex) => OmrBubbleSpec(
          option: answerKey.trueFalseItems[i].options[optionIndex],
          x: x / _pageWidth,
          y: (firstOptionY + optionIndex * _optionRowHeight) / _pageHeight,
          radius: _bubbleRadius / _pageWidth,
        ),
      ));
    }

    for (var i = 0; i < mcqCount; i++) {
      final groupIndex = i ~/ 20;
      final localIndex = i % 20;
      final groupSize = (mcqCount - groupIndex * 20).clamp(0, 20).toInt();
      final x = _questionCenterX(localIndex, mcqCount > 20 ? 20 : groupSize, exam.isArabic);
      final firstOptionY = mcqSectionTop +
          _sectionTitleHeight +
          _numberRowHeight +
          groupIndex * (_numberRowHeight + 4 * _optionRowHeight) +
          _optionRowHeight / 2;
      groups.add(List.generate(
        4,
        (optionIndex) => OmrBubbleSpec(
          option: answerKey.mcqItems[i].options[optionIndex],
          x: x / _pageWidth,
          y: (firstOptionY + optionIndex * _optionRowHeight) / _pageHeight,
          radius: _bubbleRadius / _pageWidth,
        ),
      ));
    }
    return List.unmodifiable(groups);
  }

  static double _questionCenterX(
    int localIndex,
    int groupSize,
    bool isArabic,
  ) {
    final cellWidth = _contentWidth / groupSize;
    final offset = (localIndex + 0.5) * cellWidth;
    return isArabic
        ? _pageWidth - _contentLeft - offset
        : _contentLeft + offset;
  }

  /// تخطيط A4 القديم للإبقاء على إمكانية قراءة أوراق التظليل المطبوعة سابقاً.
  static List<List<OmrBubbleSpec>> buildLegacyQuestionGroups(ExamModel exam) {
    const double pageWidth = OmrPerspectiveRectifier.a4PageWidthPt;
    const double pageHeight = OmrPerspectiveRectifier.a4PageHeightPt;
    const double contentLeft = 1.2 * 28.3465;
    const double contentRight = pageWidth - contentLeft;
    const double contentWidth = contentRight - contentLeft;
    const double sectionGap = 10;
    const double tfWidth = (contentWidth - sectionGap) * 0.4;
    const double mcqWidth = (contentWidth - sectionGap) * 0.6;
    const double tfCenterX = contentRight - tfWidth / 2;
    const double mcqCenterX = contentLeft + mcqWidth / 2;
    const double firstBubbleCenterY = 121.4;
    const double rowPitch = 17.1;
    const double bubbleRadius = 6.75;

    final answerKey = OmrAnswerKeyService.resolve(exam);
    final tfCount = answerKey.trueFalseCount;
    final mcqCount = answerKey.mcqCount;
    final groups = <List<OmrBubbleSpec>>[];
    final hasBothSections = tfCount > 0 && mcqCount > 0;
    final tfSectionWidth = hasBothSections ? tfWidth : contentWidth;
    final mcqSectionWidth = hasBothSections ? mcqWidth : contentWidth;
    final pageCenterX = (contentLeft + contentRight) / 2;
    final tfSectionCenterX = hasBothSections ? tfCenterX : pageCenterX;
    final mcqSectionCenterX = hasBothSections ? mcqCenterX : pageCenterX;

    for (var i = 0; i < tfCount; i++) {
      final localRow = tfCount > 10
          ? (i < (tfCount / 2).ceil() ? i : i - (tfCount / 2).ceil())
          : i;
      final isSecondColumn = tfCount > 10 && i >= (tfCount / 2).ceil();
      final columnOffset = tfCount > 10 ? tfSectionWidth / 4 : 0.0;
      final firstSide = exam.isArabic ? 1.0 : -1.0;
      final centerX = tfSectionCenterX +
          (tfCount > 10
              ? (isSecondColumn ? -firstSide : firstSide) * columnOffset
              : 0.0);
      final centerY = firstBubbleCenterY + localRow * rowPitch;
      final offsets = exam.isArabic
          ? const [-3.25, -20.75]
          : const [3.25, 20.75];
      groups.add(List.generate(
        2,
        (optionIndex) => OmrBubbleSpec(
          option: answerKey.trueFalseItems[i].options[optionIndex],
          x: (centerX + offsets[optionIndex]) / pageWidth,
          y: centerY / pageHeight,
          radius: bubbleRadius / pageWidth,
        ),
      ));
    }

    for (var i = 0; i < mcqCount; i++) {
      final half = (mcqCount / 2).ceil();
      final localRow = mcqCount > 10
          ? (i < half ? i : i - half)
          : i;
      final isSecondColumn = mcqCount > 10 && i >= half;
      final columnOffset = mcqCount > 10 ? mcqSectionWidth / 4 : 0.0;
      final firstSide = exam.isArabic ? 1.0 : -1.0;
      final centerX = mcqSectionCenterX +
          (mcqCount > 10
              ? (isSecondColumn ? -firstSide : firstSide) * columnOffset
              : 0.0);
      final centerY = firstBubbleCenterY + localRow * rowPitch;
      final offsets = exam.isArabic
          ? const [14.85, -3.05, -20.95, -38.85]
          : const [-14.85, 3.05, 20.95, 38.85];
      groups.add(List.generate(
        4,
        (optionIndex) => OmrBubbleSpec(
          option: answerKey.mcqItems[i].options[optionIndex],
          x: (centerX + offsets[optionIndex]) / pageWidth,
          y: centerY / pageHeight,
          radius: bubbleRadius / pageWidth,
        ),
      ));
    }
    return List.unmodifiable(groups);
  }
}
