import 'dart:io';
import 'package:barcode/barcode.dart';
import 'package:better_download_saver/better_download_saver.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../models/exam_models.dart';
import 'student_excel_service.dart';
import 'omr_answer_key_service.dart';
import 'omr_layout_metadata.dart';

class OmrSheetService {
  // ثوابت تحويل الأبعاد إلى نقاط الطباعة (Points)
  static const double cm = 28.3465;
  static const double mm = 2.83465;

  /// توليد ورقة التظليل A5 الرأسية بتخطيط صفوف أفقي ديناميكي.
  static Future<String> generateOmrPdf(ExamModel exam) async {
    final pdf = pw.Document();
    ByteData fontData;
    try {
      fontData = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
    } catch (_) {
      fontData = await rootBundle.load('assets/fonts/amiri-regular.ttf');
    }
    final ttf = pw.Font.ttf(fontData);
    final bool isAr = exam.isArabic;
    final pw.TextDirection pageDirection =
        isAr ? pw.TextDirection.rtl : pw.TextDirection.ltr;

    List<StudentData> studentList = [];
    int currentSubjectCode = 1;
    final excelPath = exam.header.excelFilePath?.trim();
    if (exam.header.studentDataMode != 'none' &&
        excelPath != null &&
        excelPath.isNotEmpty) {
      try {
        final excelRes = await StudentExcelService.parseExcelFile(
          excelPath,
          expectedSubject: exam.header.subject,
          targetGrade: exam.header.grade,
          examTitle: exam.header.examTitle,
        );
        if (excelRes.students.isEmpty) {
          throw Exception('لم يتم العثور على طلاب مطابقين للمادة والصف المحددين.');
        }
        studentList = excelRes.students;
        currentSubjectCode = excelRes.subjectCode;
      } catch (e) {
        throw Exception('تعذر تحميل بيانات الطلاب إلى ورقة التظليل: $e');
      }
    }

    final studentsToIterate = studentList.isNotEmpty
        ? studentList
        : [StudentData(seatNo: '', name: '', secretCode: '')];

    final answerKey = OmrAnswerKeyService.resolve(exam);
    final int tfCount = answerKey.trueFalseCount;
    final int mcqCount = answerKey.mcqCount;
    if (exam.automatedConfig.trueFalseCount < 0 ||
        exam.automatedConfig.trueFalseCount > 40 ||
        exam.automatedConfig.mcqCount < 0 ||
        exam.automatedConfig.mcqCount > 40) {
      throw StateError('الحد المسموح هو 40 فقرة لكل نوع.');
    }
    if (tfCount != exam.automatedConfig.trueFalseCount ||
        mcqCount != exam.automatedConfig.mcqCount) {
      throw StateError(
        'عدد مفاتيح الإجابة المكتملة لا يطابق العدد المحدد. '
        'الصح والخطأ: $tfCount من ${exam.automatedConfig.trueFalseCount}، '
        'والاختيار: $mcqCount من ${exam.automatedConfig.mcqCount}. '
        'أكمل مفاتيح الإجابة أولاً.',
      );
    }

    final List<String> mcqSymbols;
    switch (exam.automatedConfig.choiceSymbolType) {
      case ChoiceSymbolType.numbers:
        mcqSymbols = isAr ? ['١', '٢', '٣', '٤'] : ['1', '2', '3', '4'];
        break;
      case ChoiceSymbolType.englishLetters:
        mcqSymbols = ['A', 'B', 'C', 'D'];
        break;
      case ChoiceSymbolType.arabicLetters:
        mcqSymbols = isAr ? ['أ', 'ب', 'جـ', 'د'] : ['A', 'B', 'C', 'D'];
        break;
    }
    final List<String> tfSymbols = isAr ? ['ص', 'خ'] : ['T', 'F'];

    for (final student in studentsToIterate) {
      final bool hasStudent = student.seatNo.isNotEmpty;
      final bool showQr = hasStudent && student.secretCode.trim().isNotEmpty;
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a5,
          textDirection: pageDirection,
          margin: const pw.EdgeInsets.only(
            top: 3.0 * mm,
            bottom: 4.0 * mm,
            left: 1.2 * cm,
            right: 1.2 * cm,
          ),
          build: (pw.Context context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                _buildRegistrationMarks(),
                pw.SizedBox(height: 2),
                _buildOmrHeader(exam, student, isAr, ttf, answerKey),
                pw.SizedBox(height: 5),
                pw.Expanded(
                  child: _buildOmrQuestionLayout(
                    tfCount: tfCount,
                    mcqCount: mcqCount,
                    tfSymbols: tfSymbols,
                    mcqSymbols: mcqSymbols,
                    mcqStartNumber: exam.automatedConfig.mcqStartNumber,
                    isAr: isAr,
                    ttf: ttf,
                  ),
                ),
                pw.SizedBox(height: 4),
                _buildOmrFooter(
                  exam, student, showQr, currentSubjectCode, isAr, ttf,
                ),
                pw.SizedBox(height: 2),
                _buildRegistrationMarks(),
              ],
            );
          },
        ),
      );
    }

    final pdfBytes = await pdf.save();
    final gradeName = exam.header.grade.trim().isNotEmpty
        ? exam.header.grade.trim()
        : 'عام';
    final subjectName = exam.header.subject.trim().isNotEmpty
        ? exam.header.subject.trim()
        : 'مادة';
    final omrBaseName = isAr
        ? '$gradeName _ $subjectName _ ورقة_تظليل_A5'
        : '$gradeName _ $subjectName _ OMR_A5';
    final safeName = omrBaseName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final fileName = '$safeName.pdf';

    try {
      final saver = BetterDownloadSaver();
      final String? savedPath = await saver.saveToDownloads(
        fileName: fileName,
        bytes: pdfBytes,
      );
      if (savedPath != null && savedPath.isNotEmpty) return savedPath;
    } catch (_) {}

    try {
      Directory fallbackDir;
      if (Platform.isAndroid) {
        fallbackDir = (await getExternalStorageDirectory()) ??
            await getApplicationDocumentsDirectory();
      } else {
        fallbackDir = await getApplicationDocumentsDirectory();
      }
      if (!fallbackDir.existsSync()) {
        fallbackDir.createSync(recursive: true);
      }
      final fallbackPath = '${fallbackDir.path}/$fileName';
      await File(fallbackPath).writeAsBytes(pdfBytes, flush: true);
      return fallbackPath;
    } catch (e) {
      throw Exception('تعذر حفظ ملف ورقة التظليل: $e');
    }
  }

  /// أربعة مربعات سوداء عند حافتي منطقة المحتوى؛ تستخدمها معايرة الصورة
  /// لتحديد اتجاه الورقة وحدودها قبل البحث عن دوائر الإجابات.
  static pw.Widget _buildRegistrationMarks() {
    pw.Widget mark() => pw.Container(
      width: 8,
      height: 8,
      color: PdfColors.black,
    );
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [mark(), mark()],
    );
  }

  /// ترويسة A5: بيانات المدرسة والمادة والصف، QR التخطيط، ثم بيانات الطالب.
  static pw.Widget _buildOmrHeader(
    ExamModel exam,
    StudentData student,
    bool isAr,
    pw.Font ttf,
    OmrAnswerKeySet answerKey,
  ) {
    final schoolLabel = exam.header.school;
    final infoLabel = isAr
        ? 'المادة: ${exam.header.subject} | الصف: ${exam.header.grade}'
        : 'Subject: ${exam.header.subject} | Grade: ${exam.header.grade}';
    final layoutQr = OmrLayoutMetadata.encode(
      exam: exam,
      trueFalseCount: answerKey.trueFalseCount,
      mcqCount: answerKey.mcqCount,
    );

    return pw.Container(
      // Three 12pt text lines plus divider need more than the former 54pt.
      // Keep the layout QR centered while preventing the student row clipping.
      height: 70,
      padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Expanded(
            child: pw.Directionality(
              textDirection:
                  isAr ? pw.TextDirection.rtl : pw.TextDirection.ltr,
              child: pw.Column(
                mainAxisAlignment: pw.MainAxisAlignment.center,
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: [
                  pw.Text(
                    schoolLabel,
                    maxLines: 1,
                    style: pw.TextStyle(
                      font: ttf, fontSize: 12, fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Text(
                    infoLabel,
                    maxLines: 1,
                    style: pw.TextStyle(
                      font: ttf, fontSize: 12, fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Divider(height: 4, thickness: 0.7),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Expanded(
                        child: pw.Text(
                          isAr
                              ? 'اسم الطالب: ${student.name}'
                              : 'Student: ${student.name}',
                          maxLines: 1,
                          style: pw.TextStyle(
                            font: ttf, fontSize: 12,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                      ),
                      pw.SizedBox(width: 5),
                      pw.Text(
                        isAr
                            ? 'رقم الجلوس: [ ${student.seatNo} ]'
                            : 'Seat No.: [ ${student.seatNo} ]',
                        maxLines: 1,
                        style: pw.TextStyle(
                          font: ttf, fontSize: 12,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          pw.SizedBox(width: 7),
          pw.SizedBox(
            width: 44,
            height: 44,
            child: pw.BarcodeWidget(
              barcode: Barcode.qrCode(),
              data: layoutQr,
              drawText: false,
            ),
          ),
        ],
      ),
    );
  }

  /// بناء صفوف التظليل الأفقية؛ كل مجموعة تضم حتى 20 فقرة.
  static pw.Widget _buildOmrQuestionLayout({
    required int tfCount,
    required int mcqCount,
    required List<String> tfSymbols,
    required List<String> mcqSymbols,
    required int mcqStartNumber,
    required bool isAr,
    required pw.Font ttf,
  }) {
    final rows = <pw.Widget>[];

    if (tfCount > 0) {
      final firstCount = tfCount > 20 ? 20 : tfCount;
      rows.add(_buildNumberRow(firstCount, 1, isAr, ttf));
      rows.add(_buildOptionRow(firstCount, tfSymbols[0], isAr, ttf));
      rows.add(_buildOptionRow(firstCount, tfSymbols[1], isAr, ttf));
      if (tfCount > 20) {
        final secondCount = tfCount - 20;
        rows.add(_buildNumberRow(secondCount, 21, isAr, ttf, slotCount: 20));
        rows.add(_buildOptionRow(secondCount, tfSymbols[0], isAr, ttf, slotCount: 20));
        rows.add(_buildOptionRow(secondCount, tfSymbols[1], isAr, ttf, slotCount: 20));
      }
    }

    if (mcqCount > 0) {
      if (tfCount > 0) {
        rows.add(pw.Container(
          height: 6,
          alignment: pw.Alignment.center,
          child: pw.Divider(thickness: 1, color: PdfColors.black),
        ));
      }
      rows.add(pw.Container(
        height: 18,
        alignment: pw.Alignment.center,
        child: pw.Text(
          isAr ? 'الاختيار من متعدد' : 'MULTIPLE CHOICE',
          style: pw.TextStyle(
            font: ttf, fontSize: 10, fontWeight: pw.FontWeight.bold,
          ),
        ),
      ));

      final firstCount = mcqCount > 20 ? 20 : mcqCount;
      rows.add(_buildNumberRow(firstCount, mcqStartNumber, isAr, ttf));
      for (final symbol in mcqSymbols) {
        rows.add(_buildOptionRow(firstCount, symbol, isAr, ttf));
      }
      if (mcqCount > 20) {
        final secondCount = mcqCount - 20;
        rows.add(_buildNumberRow(secondCount, mcqStartNumber + 20, isAr, ttf, slotCount: 20));
        for (final symbol in mcqSymbols) {
          rows.add(_buildOptionRow(secondCount, symbol, isAr, ttf, slotCount: 20));
        }
      }
    }

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: rows,
    );
  }

  static pw.Widget _buildNumberRow(
    int count,
    int startNumber,
    bool isAr,
    pw.Font ttf, {
    int? slotCount,
  }) {
    final slots = slotCount ?? count;
    return pw.Container(
      height: 16,
      child: pw.Directionality(
        textDirection: isAr ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        child: pw.Row(
          children: List<pw.Widget>.generate(
            slots,
            (index) => pw.Expanded(
              child: pw.Center(
                child: index < count ? pw.Text(
                  isAr
                      ? _toArabicDigits(startNumber + index)
                      : '${startNumber + index}',
                  style: pw.TextStyle(
                    font: ttf, fontSize: 8.5,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ) : pw.SizedBox(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static pw.Widget _buildOptionRow(
    int count,
    String symbol,
    bool isAr,
    pw.Font ttf, {
    int? slotCount,
  }) {
    final slots = slotCount ?? count;
    return pw.Container(
      height: 22,
      child: pw.Directionality(
        textDirection: isAr ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        child: pw.Row(
          children: List<pw.Widget>.generate(
            slots,
            (index) => pw.Expanded(
              child: pw.Center(
                child: index < count
                    ? _buildCircle(label: symbol, ttf: ttf)
                    : pw.SizedBox(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // تحويل الأرقام إلى العربية المشرقية عند اختيار لغة عربية
  static String _toArabicDigits(int number) {
    const arabicDigits = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
    return number
        .toString()
        .split('')
        .map((d) => arabicDigits[int.parse(d)])
        .join();
  }

  // رسم دائرة التظليل
  static pw.Widget _buildCircle({
    required String label,
    pw.Font? ttf,
    bool isFilled = false,
    bool isSmall = false,
  }) {
    final double size = isSmall ? 10.0 : 13.5;

    return pw.Container(
      width: size,
      height: size,
      decoration: pw.BoxDecoration(
        shape: pw.BoxShape.circle,
        color: isFilled ? PdfColors.black : PdfColors.white,
        border: pw.Border.all(color: PdfColors.black, width: 0.8),
      ),
      child: pw.Center(
        child: !isFilled && label.isNotEmpty
            ? pw.Text(
                label,
                style: pw.TextStyle(
                  font: ttf,
                  fontSize: 7.5,
                  fontWeight: pw.FontWeight.bold,
                ),
              )
            : null,
      ),
    );
  }

  // تذييل ورقة التظليل (مغلف بـ Directionality RTL دائماً للحفاظ على إحداثيات QR وكود المادة للماسح)
  static pw.Widget _buildOmrFooter(
    ExamModel exam,
    StudentData student,
    bool showQr,
    int subjectCode,
    bool isAr,
    pw.Font ttf,
  ) {
    final footerNotice = isAr
        ? 'لجنة الكنترول والتصحيح الآلي | ملاحظ القاعة: ......................'
        : 'Automated Scoring Committee | Hall Proctor: ......................';

    return pw.Directionality(
      textDirection: pw.TextDirection.rtl,
      child: pw.Container(
        height: 62,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Column(
              mainAxisAlignment: pw.MainAxisAlignment.end,
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  footerNotice,
                  style: pw.TextStyle(font: ttf, fontSize: 8.5),
                ),
              ],
            ),
            pw.Row(
              mainAxisSize: pw.MainAxisSize.min,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text(
                  '$subjectCode',
                  style: pw.TextStyle(
                    font: ttf,
                    fontSize: 22,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.SizedBox(width: 8),
                if (showQr && student.secretCode.isNotEmpty)
                  pw.Container(
                    width: 40,
                    height: 40,
                    child: pw.BarcodeWidget(
                      barcode: Barcode.qrCode(),
                      data: student.secretCode,
                      drawText: false,
                    ),
                  )
                else
                  pw.SizedBox(width: 40, height: 40),
                pw.SizedBox(width: 10),
                pw.Container(
                  width: 50,
                  height: 40,
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.black, width: 1.2),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
