import '../models/exam_models.dart';
import 'omr_answer_key_service.dart';
import 'omr_bubble_detector.dart';
import 'omr_perspective_rectifier.dart';

/// هندسة شبكة ورقة OMR وفق أبعاد ومكونات OmrSheetService.
class OmrTemplateGeometry {
  static const double _pageWidth = OmrPerspectiveRectifier.pageWidthPt;
  static const double _pageHeight = OmrPerspectiveRectifier.pageHeightPt;
  static const double _contentLeft = 1.2 * 28.3465;
  static const double _contentRight = _pageWidth - _contentLeft;
  static const double _contentWidth = _contentRight - _contentLeft;
  static const double _sectionGap = 10;
  static const double _tfWidth = (_contentWidth - _sectionGap) * 0.4;
  static const double _mcqWidth = (_contentWidth - _sectionGap) * 0.6;
  static const double _tfCenterX = _contentRight - _tfWidth / 2;
  static const double _mcqCenterX = _contentLeft + _mcqWidth / 2;
  static const double _firstBubbleCenterY = 121.4;
  static const double _rowPitch = 17.1;
  static const double _bubbleRadius = 6.75;

  static List<List<OmrBubbleSpec>> buildQuestionGroups(ExamModel exam) {
    final answerKey = OmrAnswerKeyService.resolve(exam);
    final tfCount = answerKey.trueFalseCount;
    final mcqCount = answerKey.mcqCount;
    final groups = <List<OmrBubbleSpec>>[];
    final hasBothSections = tfCount > 0 && mcqCount > 0;
    final tfSectionWidth = hasBothSections ? _tfWidth : _contentWidth;
    final mcqSectionWidth = hasBothSections ? _mcqWidth : _contentWidth;
    final pageCenterX = (_contentLeft + _contentRight) / 2;
    final tfSectionCenterX = hasBothSections ? _tfCenterX : pageCenterX;
    final mcqSectionCenterX = hasBothSections ? _mcqCenterX : pageCenterX;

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
      final centerY = _firstBubbleCenterY + localRow * _rowPitch;
      final offsets = exam.isArabic ? const [-3.25, -20.75] : const [3.25, 20.75];
      groups.add(List.generate(2, (optionIndex) => OmrBubbleSpec(
        option: answerKey.trueFalseItems[i].options[optionIndex],
        x: (centerX + offsets[optionIndex]) / _pageWidth,
        y: centerY / _pageHeight,
        radius: _bubbleRadius / _pageWidth,
      )));
    }

    for (var i = 0; i < mcqCount; i++) {
      final half = (mcqCount / 2).ceil();
      final localRow = mcqCount > 10 ? (i < half ? i : i - half) : i;
      final isSecondColumn = mcqCount > 10 && i >= half;
      final columnOffset = mcqCount > 10 ? mcqSectionWidth / 4 : 0.0;
      final firstSide = exam.isArabic ? 1.0 : -1.0;
      final centerX = mcqSectionCenterX +
          (mcqCount > 10
              ? (isSecondColumn ? -firstSide : firstSide) * columnOffset
              : 0.0);
      final centerY = _firstBubbleCenterY + localRow * _rowPitch;
      final offsets = exam.isArabic
          ? const [14.85, -3.05, -20.95, -38.85]
          : const [-14.85, 3.05, 20.95, 38.85];
      groups.add(List.generate(4, (optionIndex) => OmrBubbleSpec(
        option: answerKey.mcqItems[i].options[optionIndex],
        x: (centerX + offsets[optionIndex]) / _pageWidth,
        y: centerY / _pageHeight,
        radius: _bubbleRadius / _pageWidth,
      )));
    }
    return List.unmodifiable(groups);
  }
}
