import '../models/exam_models.dart';
import 'omr_scoring_service.dart';
import 'student_excel_service.dart';

enum OmrCommitStatus {
  saved,
  reviewRequired,
  studentNotFound,
  duplicateStudent,
  existingMark,
  invalidPeriod,
  saveFailed,
}

class OmrCommitResult {
  final OmrCommitStatus status;
  final String? studentName;
  final String? seatNumber;
  final int? targetColumn;
  final int? targetRowNumber;
  final String? error;

  const OmrCommitResult(
    this.status, {
    this.studentName,
    this.seatNumber,
    this.targetColumn,
    this.targetRowNumber,
    this.error,
  });
}

/// يربط نتيجة التصحيح المعتمدة بكشف الطالب وعمود الفترة المحددة.
class OmrResultCommitService {
  static Future<OmrCommitResult> commit({
    required ExamModel exam,
    required OmrScoringResult scoring,
    required String excelPath,
    required String sheetName,
    required String selectedPeriod,
    required String qrSecretCode,
    bool allowOverwrite = false,
  }) async {
    if (!scoring.canBeAutomaticallyFinalized) {
      return const OmrCommitResult(OmrCommitStatus.reviewRequired);
    }

    try {
      final parsed = await StudentExcelService.parseExcelFile(
        excelPath,
        expectedSubject: sheetName,
        targetGrade: exam.header.grade,
        examTitle: exam.header.examTitle,
      );
      final normalizedQr = StudentExcelService.normalizeSecretCode(qrSecretCode);
      final matches = parsed.students
          .where((student) =>
              StudentExcelService.normalizeSecretCode(student.secretCode) ==
              normalizedQr)
          .toList();

      if (matches.isEmpty) {
        return const OmrCommitResult(OmrCommitStatus.studentNotFound);
      }
      if (matches.length != 1) {
        return const OmrCommitResult(OmrCommitStatus.duplicateStudent);
      }

      final student = matches.single;
      final int column;
      try {
        column = await StudentExcelService.resolveTargetExamColumnIndexForSheet(
          filePath: excelPath,
          sheetName: sheetName,
          selectedPeriod: selectedPeriod,
        );
      } catch (e) {
        return OmrCommitResult(
          OmrCommitStatus.invalidPeriod,
          studentName: student.name,
          seatNumber: student.seatNo,
          error: e.toString(),
        );
      }

      final targetRowNumber = await StudentExcelService.findStudentRowNumber(
        filePath: excelPath,
        sheetName: sheetName,
        secretCode: qrSecretCode,
      );
      if (targetRowNumber == null) {
        return const OmrCommitResult(OmrCommitStatus.studentNotFound);
      }

      final saved = await StudentExcelService.saveOmrMarkToExcel(
        filePath: excelPath,
        secretCode: qrSecretCode,
        sheetName: sheetName,
        mark: scoring.earnedMark,
        targetColumnIndex: column,
        allowOverwrite: allowOverwrite,
      );
      final status = switch (saved) {
        'saved' => OmrCommitStatus.saved,
        'alreadyExists' => OmrCommitStatus.existingMark,
        'studentNotFound' => OmrCommitStatus.studentNotFound,
        'duplicateStudent' => OmrCommitStatus.duplicateStudent,
        _ => OmrCommitStatus.saveFailed,
      };
      return OmrCommitResult(
        status,
        studentName: student.name,
        seatNumber: student.seatNo,
        targetColumn: column,
        targetRowNumber: targetRowNumber,
        error: status == OmrCommitStatus.saveFailed ? saved : null,
      );
    } catch (e) {
      return OmrCommitResult(
        OmrCommitStatus.saveFailed,
        error: e.toString(),
      );
    }
  }
}
