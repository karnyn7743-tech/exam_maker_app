import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:open_filex/open_filex.dart';
import 'package:xml/xml.dart';
import '../utils/permission_helper.dart';
import '../services/excel_file_access_service.dart';
import '../services/student_excel_service.dart';

bool _isMahsala1(String t) => t == 'م١' || t == 'م1' || t == 'م۱';
bool _isMahsala2(String t) => t == 'م٢' || t == 'م2' || t == 'م۲';
bool _isFasl1(String t) => t == 'ف١' || t == 'ف1' || t == 'ف۱';
bool _isFasl2(String t) => t == 'ف٢' || t == 'ف2' || t == 'ف۲';

String _normalizeSecretCode(dynamic value) {
  var text = value?.toString() ?? '';
  const digits = {
    '٠': '0', '١': '1', '٢': '2', '٣': '3', '٤': '4',
    '٥': '5', '٦': '6', '٧': '7', '٨': '8', '٩': '9',
    '۰': '0', '۱': '1', '۲': '2', '۳': '3', '۴': '4',
    '۵': '5', '۶': '6', '۷': '7', '۸': '8', '۹': '9',
  };
  digits.forEach((key, replacement) {
    text = text.replaceAll(key, replacement);
  });
  return text
      .replaceAll(RegExp(r'[\u200B-\u200F\u061C\uFEFF\u00A0\u00AD\s]'), '')
      .trim();
}

// ═══════════════════════════════════════════════════════════
// أدوات التعامل الآمن مع بنية XLSX الداخلية دون إتلاف المعادلات أو التنسيقات
// ═══════════════════════════════════════════════════════════

String _normalizeZipPath(String path) {
  final parts = <String>[];
  for (final part in path.replaceAll('\\', '/').split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(part);
    }
  }
  return parts.join('/');
}

String _resolveWorksheetPath(String target) {
  if (target.startsWith('/')) return _normalizeZipPath(target);
  return _normalizeZipPath('xl/$target');
}

String _readRawXmlString(Archive archive, String path) {
  final normalized = _normalizeZipPath(path);
  for (final file in archive.files) {
    if (file.isFile && _normalizeZipPath(file.name) == normalized) {
      final content = file.content;
      if (content is List<int>) {
        return utf8.decode(content);
      }
    }
  }
  throw Exception('تعذر العثور على مكون Excel الداخلي: $path');
}

XmlDocument _readXml(Archive archive, String path) {
  return XmlDocument.parse(_readRawXmlString(archive, path));
}

String? _attribute(XmlElement element, String name) {
  for (final attribute in element.attributes) {
    if (attribute.name.local == name) return attribute.value;
  }
  return null;
}

List<XmlElement> _elements(XmlNode parent, String localName) {
  return parent.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == localName)
      .toList();
}

XmlElement? _firstElement(XmlNode parent, String localName) {
  for (final child in parent.children) {
    if (child is XmlElement && child.name.local == localName) return child;
  }
  return null;
}

String _getWorksheetPath(Archive archive, String sheetName) {
  final workbook = _readXml(archive, 'xl/workbook.xml');
  final relationships = _readXml(archive, 'xl/_rels/workbook.xml.rels');

  final sheets = _elements(workbook, 'sheet');
  XmlElement? selectedSheet;

  for (final sheet in sheets) {
    if (_attribute(sheet, 'name')?.trim() == sheetName.trim()) {
      selectedSheet = sheet;
      break;
    }
  }

  if (selectedSheet == null) {
    throw Exception('لم يتم العثور على ورقة العمل ($sheetName).');
  }

  String? relationId;
  for (final attr in selectedSheet.attributes) {
    if (attr.name.local == 'id') {
      relationId = attr.value;
      break;
    }
  }

  if (relationId == null) {
    throw Exception('تعذر تحديد مسار ورقة العمل ($sheetName).');
  }

  for (final relation in _elements(relationships, 'Relationship')) {
    if (_attribute(relation, 'Id') == relationId) {
      final target = _attribute(relation, 'Target');
      if (target != null) return _resolveWorksheetPath(target);
    }
  }

  throw Exception('تعذر ربط ورقة العمل ($sheetName) بملفها الداخلي.');
}

List<String> _readSharedStrings(Archive archive) {
  try {
    final document = _readXml(archive, 'xl/sharedStrings.xml');
    final result = <String>[];
    for (final item in _elements(document, 'si')) {
      final buffer = StringBuffer();
      for (final textElement in _elements(item, 't')) {
        buffer.write(textElement.innerText);
      }
      result.add(buffer.toString());
    }
    return result;
  } catch (_) {
    return [];
  }
}

String _columnLetters(int column) {
  int number = column + 1;
  String result = '';
  while (number > 0) {
    final remainder = (number - 1) % 26;
    result = String.fromCharCode(65 + remainder) + result;
    number = (number - 1) ~/ 26;
  }
  return result;
}

String _cellReference(int column, int row) {
  return '${_columnLetters(column)}${row + 1}';
}

dynamic _readCellValue(XmlElement? cell, List<String> sharedStrings) {
  if (cell == null) return null;
  final type = _attribute(cell, 't');

  if (type == 'inlineStr') {
    final inline = _firstElement(cell, 'is');
    if (inline == null) return null;
    final buffer = StringBuffer();
    for (final textElement in _elements(inline, 't')) {
      buffer.write(textElement.innerText);
    }
    return buffer.toString();
  }

  final valueElement = _firstElement(cell, 'v');
  if (valueElement == null) return null;
  final raw = valueElement.innerText.trim();
  if (raw.isEmpty) return null;

  if (type == 's') {
    final index = int.tryParse(raw);
    if (index == null || index < 0 || index >= sharedStrings.length) {
      return null;
    }
    return sharedStrings[index];
  }

  if (type == 'b') return raw == '1';
  if (type == 'str') return raw;
  if (type == 'e') return null;

  return num.tryParse(raw) ?? raw;
}

Map<int, XmlElement> _getRows(XmlDocument document) {
  final sheetData = _elements(document, 'sheetData').firstOrNull;
  if (sheetData == null) return {};
  final rows = <int, XmlElement>{};
  for (final row in sheetData.children.whereType<XmlElement>()) {
    if (row.name.local != 'row') continue;
    final rowNumber = int.tryParse(_attribute(row, 'r') ?? '');
    if (rowNumber != null && rowNumber > 0) {
      rows[rowNumber - 1] = row;
    }
  }
  return rows;
}

XmlElement? _findCell(Map<int, XmlElement> rows, int column, int rowIndex) {
  final row = rows[rowIndex];
  if (row == null) return null;
  final targetRef = _cellReference(column, rowIndex).toUpperCase();
  for (final cell in row.children.whereType<XmlElement>()) {
    if (cell.name.local == 'c' &&
        _attribute(cell, 'r')?.toUpperCase() == targetRef) {
      return cell;
    }
  }
  return null;
}

dynamic _getValueAt(
  Map<int, XmlElement> rows,
  int column,
  int rowIndex,
  List<String> sharedStrings,
) {
  return _readCellValue(_findCell(rows, column, rowIndex), sharedStrings);
}

int _columnIndexFromLetters(String letters) {
  var result = 0;
  for (final code in letters.toUpperCase().codeUnits) {
    if (code < 65 || code > 90) continue;
    result = result * 26 + code - 64;
  }
  return result - 1;
}

String _patchSingleCellInXml(
  String rawSheetXml,
  String ref,
  double gradeVal,
) {
  final upperRef = ref.toUpperCase();
  final formatted = gradeVal == gradeVal.roundToDouble()
      ? gradeVal.toInt().toString()
      : gradeVal.toString();

  final cellPattern = RegExp(
    r'<c\b([^>]*\br="' + upperRef + r'"[^>]*)/>|<c\b([^>]*\br="' + upperRef + r'"[^>]*)>(.*?)</c>',
    dotAll: true,
  );

  String buildCellTag(String attrs) {
    final cleanAttrs = attrs.replaceAll(RegExp(r'\s*\bt="[^"]*"'), '');
    return '<c$cleanAttrs><v>$formatted</v></c>';
  }

  final existing = cellPattern.firstMatch(rawSheetXml);
  if (existing != null) {
    if ((existing.group(3) ?? '').contains('<f')) {
      throw Exception('عمود الدرجة المحدد يحتوي على معادلة؛ أوقف الحفظ لحماية معادلات المصنف.');
    }
    final attrs = existing.group(1) ?? existing.group(2) ?? '';
    return rawSheetXml.replaceRange(existing.start, existing.end, buildCellTag(attrs));
  }

  final rowMatch = RegExp(r'(\d+)$').firstMatch(upperRef);
  if (rowMatch == null) throw Exception('مرجع خلية الدرجة غير صالح: $upperRef');
  final rowNum = rowMatch.group(1)!;
  final columnLetters = upperRef.replaceFirst(RegExp(r'\d+$'), '');
  final targetColumn = _columnIndexFromLetters(columnLetters);
  final rowPattern = RegExp(
    r'(<row\b[^>]*\br="' + rowNum + r'"[^>]*>)(.*?)(</row>)',
    dotAll: true,
  );
  final row = rowPattern.firstMatch(rawSheetXml);
  if (row == null) throw Exception('تعذر العثور على صف الطالب رقم $rowNum داخل ورقة Excel.');

  var rowBody = row.group(2)!;
  final newCell = '<c r="$upperRef"><v>$formatted</v></c>';
  final cells = RegExp(
    r'<c\b[^>]*\br="([A-Z]+)\d+"[^>]*(?:/>|>.*?</c>)',
    dotAll: true,
  ).allMatches(rowBody).toList();
  var inserted = false;
  for (final cell in cells) {
    final letters = cell.group(1);
    if (letters != null && _columnIndexFromLetters(letters) > targetColumn) {
      rowBody = rowBody.replaceRange(cell.start, cell.start, newCell);
      inserted = true;
      break;
    }
  }
  if (!inserted) rowBody += newCell;

  final updated = rawSheetXml.replaceRange(
    row.start,
    row.end,
    row.group(1)! + rowBody + row.group(3)!,
  );
  XmlDocument.parse(updated);
  return updated;
}

// ═══════════════════════════════════════════════════════════
// تحديث القيمة المخزنة <v> لدوال المجموع والمحصلات في الصف المعدل
// مع الإبقاء التام على المعادلة <f> دون تغيير
// ═══════════════════════════════════════════════════════════

String _updateSourceRowCachedFormulas(
  String rawSheetXml,
  int rowIndex,
  List<String> sharedStrings,
) {
  final doc = XmlDocument.parse(rawSheetXml);
  final rows = _getRows(doc);
  final int rowNum = rowIndex + 1;

  final Map<String, String> formulaUpdates = {};

  double? getNum(int col, int rIdx) {
    final v = _getValueAt(rows, col, rIdx, sharedStrings);
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString().trim());
  }

  // 1. تحديث مجاميع الأشهر الثمانية:
  // الفصل الأول: I(8), N(13), S(18), X(23) | الفصل الثاني: AE(30), AJ(35), AO(40), AT(45)
  final monthStartCols = [4, 9, 14, 19, 26, 31, 36, 41];
  final Map<int, double?> monthTotals = {};

  for (final startCol in monthStartCols) {
    final sumCol = startCol + 4;
    double sum = 0;
    bool hasAny = false;
    for (int offset = 0; offset < 4; offset++) {
      final val = getNum(startCol + offset, rowIndex);
      if (val != null) {
        sum += val;
        hasAny = true;
      }
    }
    if (hasAny) {
      monthTotals[sumCol] = sum;
      final formatted = sum == sum.roundToDouble() ? sum.toInt().toString() : sum.toString();
      formulaUpdates[_cellReference(sumCol, rowIndex).toUpperCase()] = formatted;
    } else {
      monthTotals[sumCol] = null;
    }
  }

  // 2. تحديث المحصلة م١ (Y = col 24) و م٢ (AU = col 46)
  void computeMahsala(int mahsalaCol, List<int> mCols) {
    final mCountVal = getNum(mahsalaCol, 2); // الصف 3 (index 2)
    final int mCount = mCountVal?.toInt() ?? 0;
    if (mCount < 1 || mCount > 4) return;

    double sumMonths = 0;
    for (int i = 0; i < mCount; i++) {
      final t = monthTotals[mCols[i]];
      if (t == null) return; // إذا كان أحد الأشهر المطلوبة فارغاً تظل المحصلة فارغة
      sumMonths += t;
    }

    final int mahsala = (sumMonths / (5.0 * mCount)).ceil();
    formulaUpdates[_cellReference(mahsalaCol, rowIndex).toUpperCase()] = mahsala.toString();
  }

  computeMahsala(24, [8, 13, 18, 23]);
  computeMahsala(46, [30, 35, 40, 45]);

  if (formulaUpdates.isEmpty) return rawSheetXml;

  // تحديث وسم <v> فقط داخل خلايا المعادلات المستهدفة في هذا الصف مع بقاء <f> كما هو
  final rowPattern = RegExp(
    r'(<row\b[^>]*\br="' + rowNum.toString() + r'"[^>]*>)(.*?)(</row>)',
    dotAll: true,
  );

  return rawSheetXml.replaceFirstMapped(rowPattern, (rowMatch) {
    final rowOpen = rowMatch.group(1)!;
    String rowBody = rowMatch.group(2)!;
    final rowClose = rowMatch.group(3)!;

    for (final entry in formulaUpdates.entries) {
      final ref = entry.key;
      final valStr = entry.value;

      final fCellPattern = RegExp(
        r'(<c\b[^>]*\br="' + ref + r'"[^>]*>.*?<f[^>]*>.*?</f>)(?:<v>.*?</v>)?(</c>)',
        dotAll: true,
      );

      rowBody = rowBody.replaceFirstMapped(fCellPattern, (cm) {
        final openWithF = cm.group(1)!.replaceAll(RegExp(r'\s*\bt="str"'), '');
        return '$openWithF<v>$valStr</v>${cm.group(2)}';
      });
    }

    return '$rowOpen$rowBody$rowClose';
  });
}

Uint8List _rebuildCleanXlsxArchive(
  Archive originalArchive,
  String updatedSheetPath,
  String updatedSheetXmlString,
) {
  XmlDocument.parse(updatedSheetXmlString);
  final cleanArchive = Archive();
  final normalizedUpdatedPath = _normalizeZipPath(updatedSheetPath);
  var replacedSheet = false;

  for (final file in originalArchive.files) {
    final entryPath = _normalizeZipPath(file.name);
    if (file.isFile && entryPath == normalizedUpdatedPath) {
      final bytes = utf8.encode(updatedSheetXmlString);
      cleanArchive.addFile(ArchiveFile(file.name, bytes.length, bytes));
      replacedSheet = true;
    } else if (file.isFile && entryPath == 'xl/workbook.xml') {
      var workbookXml = utf8.decode(file.content as List<int>);
      final calcPrPattern = RegExp(r'<calcPr\\b[^>]*');
      final calcPr = calcPrPattern.firstMatch(workbookXml);
      if (calcPr != null) {
        var openingTag = calcPr.group(0)!;
        void setAttribute(String name, String value) {
          final attribute = RegExp('\\\\b' + name + r'="[^"]*"');
          if (attribute.hasMatch(openingTag)) {
            openingTag = openingTag.replaceFirst(attribute, '$name="$value"');
          } else {
            openingTag += ' $name="$value"';
          }
        }
        setAttribute('calcMode', 'auto');
        setAttribute('fullCalcOnLoad', '1');
        setAttribute('forceFullCalc', '1');
        workbookXml = workbookXml.replaceRange(calcPr.start, calcPr.end, openingTag);
      }
      XmlDocument.parse(workbookXml);
      final bytes = utf8.encode(workbookXml);
      cleanArchive.addFile(ArchiveFile(file.name, bytes.length, bytes));
    } else {
      // نحتفظ بكل مكونات XLSX/XLSM الأخرى، بما فيها calcChain، كما هي.
      cleanArchive.addFile(file);
    }
  }

  if (!replacedSheet) {
    throw Exception('تعذر استبدال ورقة المادة داخل حزمة Excel.');
  }
  final encoded = ZipEncoder().encode(cleanArchive);
  if (encoded == null) throw Exception('فشل ضغط الملف المحدث.');
  final result = Uint8List.fromList(encoded);

  final checkArchive = ZipDecoder().decodeBytes(result);
  if (checkArchive.findFile('xl/workbook.xml') == null ||
      checkArchive.findFile('xl/_rels/workbook.xml.rels') == null ||
      checkArchive.findFile(normalizedUpdatedPath) == null) {
    throw Exception('فشل التحقق من بنية المصنف بعد تعديل الدرجة.');
  }
  return result;
}

// ═══════════════════════════════════════════════════════════
// الدوال المعزولة (Isolates) الآمنة
// ═══════════════════════════════════════════════════════════

List<String> _extractSheetNamesIsolate(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final workbook = _readXml(archive, 'xl/workbook.xml');
  final sheets = _elements(workbook, 'sheet');
  return sheets
      .map((s) => _attribute(s, 'name')?.trim() ?? '')
      .where((name) => name.isNotEmpty)
      .toList();
}

Map<String, dynamic> _getMonthsAndStudentsIsolate(Map<String, dynamic> args) {
  final Uint8List bytes = args['bytes'];
  final String sheetName = args['sheetName'];
  final bool isTerm2 = args['isTerm2'];
  final archive = ZipDecoder().decodeBytes(bytes);
  final sheetPath = _getWorksheetPath(archive, sheetName);
  final document = _readXml(archive, sheetPath);
  final sharedStrings = _readSharedStrings(archive);
  final rows = _getRows(document);

  final maxRow = rows.keys.isEmpty ? 0 : rows.keys.reduce(math.max);

  int students = 0;
  for (int r = 3; r <= maxRow; r++) {
    final val = _getValueAt(rows, 3, r, sharedStrings);
    if (val != null && val.toString().trim().isNotEmpty) students++;
  }

  List<String> term1List = [];
  List<String> term2List = [];
  final Map<String, int> monthOrdinals = {};
  bool foundF1 = false;
  bool foundF2 = false;

  int col = 4;
  while (col < 100) {
    final val = _getValueAt(rows, col, 1, sharedStrings);
    final text = val?.toString().trim() ?? '';

    if (text.isNotEmpty) {
      final cleanText = text.replaceAll(RegExp(r'\s+'), '');

      if (_isMahsala1(cleanText)) {
        col += 1;
        continue;
      } else if (_isFasl1(cleanText)) {
        foundF1 = true;
        col += 1;
        continue;
      } else if (_isMahsala2(cleanText)) {
        col += 1;
        continue;
      } else if (_isFasl2(cleanText)) {
        foundF2 = true;
        break;
      } else {
        if (!foundF1) {
          term1List.add(text);
          monthOrdinals.putIfAbsent(text, () => monthOrdinals.length + 1);
        } else if (!foundF2) {
          term2List.add(text);
          monthOrdinals.putIfAbsent(text, () => monthOrdinals.length + 1);
        }
        col += 5;
      }
    } else {
      col += 1;
    }
  }

  List<String> activeMonths = [];
  if (!isTerm2) {
    activeMonths.addAll(term1List);
    if (foundF1) activeMonths.add('ف١');
  } else {
    activeMonths.addAll(term2List);
    if (foundF2) activeMonths.add('ف٢');
  }

  return {
    'students': students,
    'activeMonths': activeMonths,
    'monthOrdinals': monthOrdinals,
  };
}

Map<String, dynamic> _validateSecretCodeIsolate(Map<String, dynamic> args) {
  try {
    final bytes = args['bytes'] as Uint8List;
    final sheetName = args['sheetName'] as String;
    final secretCode = _normalizeSecretCode(args['secretCode'].toString());
    if (secretCode.isEmpty) return {'found': false, 'duplicate': false};

    final archive = ZipDecoder().decodeBytes(bytes);
    final sheetPath = _getWorksheetPath(archive, sheetName);
    final document = _readXml(archive, sheetPath);
    final sharedStrings = _readSharedStrings(archive);
    final rows = _getRows(document);
    final maxRow = rows.keys.isEmpty ? 0 : rows.keys.reduce(math.max);

    int matches = 0;
    for (int row = 3; row <= maxRow; row++) {
      final value = _getValueAt(rows, 3, row, sharedStrings);
      if (value != null && _normalizeSecretCode(value.toString()) == secretCode) {
        matches++;
        if (matches > 1) break;
      }
    }
    return {'found': matches == 1, 'duplicate': matches > 1};
  } catch (e) {
    return {'found': false, 'duplicate': false, 'error': e.toString()};
  }
}

Map<String, dynamic> _saveGradeIsolate(Map<String, dynamic> args) {
  final Uint8List bytes = args['bytes'];
  final String sheetName = args['sheetName'];
  final String secretCode = args['secretCode'];
  final String selectedMonth = args['selectedMonth'];
  final double gradeVal = args['gradeVal'];

  try {
    final archive = ZipDecoder().decodeBytes(bytes);

    final sheetPath = _getWorksheetPath(archive, sheetName);
    final rawSheetXml = _readRawXmlString(archive, sheetPath);
    final document = XmlDocument.parse(rawSheetXml);
    final sharedStrings = _readSharedStrings(archive);
    final rows = _getRows(document);

    final maxRow = rows.keys.isEmpty ? 0 : rows.keys.reduce(math.max);

    int targetRow = -1;
    final cleanSecret = _normalizeSecretCode(secretCode);
    for (int r = 3; r <= maxRow; r++) {
      final cellVal = _getValueAt(rows, 3, r, sharedStrings);
      if (cellVal != null && _normalizeSecretCode(cellVal) == cleanSecret) {
        targetRow = r;
        break;
      }
    }
    if (targetRow == -1) {
      return {'success': false, 'message': 'الرقم السري ($cleanSecret) غير موجود!'};
    }

    int targetCol = -1;
    final cleanSelected = selectedMonth.replaceAll(RegExp(r'\s+'), '');
    int c = 4;
    while (c < 100) {
      final val = _getValueAt(rows, c, 1, sharedStrings);
      final text = val?.toString().trim() ?? '';

      if (text.isNotEmpty) {
        final cleanText = text.replaceAll(RegExp(r'\s+'), '');
        bool isMatch = (cleanText == cleanSelected) ||
            (_isFasl1(cleanSelected) && _isFasl1(cleanText)) ||
            (_isFasl2(cleanSelected) && _isFasl2(cleanText));

        if (isMatch) {
          if (_isFasl1(cleanSelected) || _isFasl2(cleanSelected)) {
            targetCol = c;
          } else {
            targetCol = c + 3;
          }
          break;
        }

        if (_isMahsala1(cleanText) ||
            _isFasl1(cleanText) ||
            _isMahsala2(cleanText) ||
            _isFasl2(cleanText)) {
          c += 1;
        } else {
          c += 5;
        }
      } else {
        c += 1;
      }
    }

    if (targetCol == -1) {
      return {'success': false, 'message': 'تعذر تحديد عمود الدرجة!'};
    }

    final existingVal = _getValueAt(rows, targetCol, targetRow, sharedStrings);
    final String existingText = existingVal?.toString().trim() ?? '';

    if (existingText.isNotEmpty) {
      return {
        'success': false,
        'message': 'رصد مسبق',
        'existingText': existingText,
      };
    }

    final cellRef = _cellReference(targetCol, targetRow);
    final studentName = _getValueAt(rows, 1, targetRow, sharedStrings)?.toString() ?? '';
    final seatNo = _getValueAt(rows, 0, targetRow, sharedStrings)?.toString() ?? '';
    final patchedXml = _patchSingleCellInXml(rawSheetXml, cellRef, gradeVal);
    // نغير خلية الدرجة فقط؛ لا نعيد كتابة قيم معادلات أخرى بافتراض عدد أشهر ثابت.
    XmlDocument.parse(patchedXml);
    final verifyDocument = XmlDocument.parse(patchedXml);
    final verifyRows = _getRows(verifyDocument);
    final writtenValue = _getValueAt(verifyRows, targetCol, targetRow, sharedStrings);
    final writtenNumber = double.tryParse(writtenValue?.toString() ?? '');
    if (writtenNumber == null || (writtenNumber - gradeVal).abs() > 0.0001) {
      throw Exception('لم تُكتب الدرجة في الخلية المستهدفة داخل نسخة المعالجة.');
    }
    final encodedData =
        _rebuildCleanXlsxArchive(archive, sheetPath, patchedXml);

    return {
      'success': true,
      'updatedBytes': encodedData,
      'targetRow': targetRow,
      'targetCol': targetCol,
      'cellRef': cellRef,
      'studentName': studentName,
      'seatNo': seatNo,
    };
  } catch (e) {
    return {'success': false, 'message': 'خطأ في الحفظ: $e'};
  }
}

Map<String, dynamic> _verifySavedGradeIsolate(Map<String, dynamic> args) {
  try {
    final Uint8List bytes = args['bytes'];
    final String sheetName = args['sheetName'];
    final String secretCode = args['secretCode'];
    final int targetCol = args['targetCol'];
    final double gradeVal = args['gradeVal'];
    final archive = ZipDecoder().decodeBytes(bytes);
    final sheetPath = _getWorksheetPath(archive, sheetName);
    final document = _readXml(archive, sheetPath);
    final rows = _getRows(document);
    final sharedStrings = _readSharedStrings(archive);
    final maxRow = rows.keys.isEmpty ? 0 : rows.keys.reduce(math.max);
    var matchedRow = -1;
    var matches = 0;
    for (var row = 3; row <= maxRow; row++) {
      final code = _getValueAt(rows, 3, row, sharedStrings);
      if (code != null && _normalizeSecretCode(code) == _normalizeSecretCode(secretCode)) {
        matchedRow = row;
        matches++;
      }
    }
    if (matches != 1) return {'verified': false, 'reason': 'تعذر تحديد صف الطالب بصورة فريدة.'};
    final value = _getValueAt(rows, targetCol, matchedRow, sharedStrings);
    final number = double.tryParse(value?.toString() ?? '');
    return {
      'verified': number != null && (number - gradeVal).abs() <= 0.0001,
      'row': matchedRow + 1,
      'value': value?.toString(),
    };
  } catch (e) {
    return {'verified': false, 'reason': e.toString()};
  }
}

class GradeScannerScreen extends StatefulWidget {
  final bool isOmrMode;
  const GradeScannerScreen({super.key, this.isOmrMode = false});

  @override
  State<GradeScannerScreen> createState() => _GradeScannerScreenState();
}

class _GradeScannerScreenState extends State<GradeScannerScreen> {
  String? _excelFilePath;
  String? _excelFileName;
  bool _excelLoaded = false;
  List<String> _sheetNames = [];
  String? _selectedSheet;

  bool _isTerm2 = false;
  List<String> _monthsList = [];
  Map<String, int> _monthOrdinals = {};
  String? _selectedMonthOrSubject;

  String _secretCode = '';
  String _printedExamCode = '';
  final TextEditingController _gradeController = TextEditingController();
  int _totalStudentsCount = 0;
  int _scannedStudentsCount = 0;

  bool _isScanningActive = false;
  bool _isProcessingCapture = false;
  bool _isTorchOn = false;
  bool _isLoading = false;

  final MobileScannerController _scannerController = MobileScannerController(
    autoStart: false,
    torchEnabled: false,
    returnImage: true,
  );

  final TextRecognizer _latinRecognizer =
      TextRecognizer(script: TextRecognitionScript.latin);

  @override
  void initState() {
    super.initState();
    _requestPermissions();
    _loadLastExcelFile();
  }

  @override
  void dispose() {
    _scannerController.dispose();
    _latinRecognizer.close();
    _gradeController.dispose();
    super.dispose();
  }

  Future<void> _requestPermissions() async {
    if (!mounted) return;
    await requestCameraPermissionIfNeeded(context);
  }

  Future<void> _loadLastExcelFile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final String? lastFile = prefs.getString('last_excel_file');
      if (lastFile != null &&
          lastFile.replaceAll('\\', '/').contains('/Download/درجات الطلاب/')) {
        // الإصدارات السابقة كانت تحفظ نسخة ثانية في مجلد التنزيلات؛
        // لا نستخدمها بعد التحديث حتى يختار المستخدم المصنف الأصلي مباشرة.
        await prefs.remove('last_excel_file');
        await prefs.remove('last_excel_file_name');
        return;
      }
      if (lastFile != null) {
        setState(() => _isLoading = true);

        final bytes = await ExcelFileAccessService.readBytes(lastFile);
        final sheets = await compute(_extractSheetNamesIsolate, bytes);
        final fileName = prefs.getString('last_excel_file_name') ??
            lastFile.split('/').last;

        final savedSheet = prefs.getString('last_sheet_$fileName');
        final validSheet = (savedSheet != null && sheets.contains(savedSheet))
            ? savedSheet
            : (sheets.isNotEmpty ? sheets.first : null);

        setState(() {
          _excelFilePath = lastFile;
          _excelFileName = fileName;
          _excelLoaded = true;
          _sheetNames = sheets;
          _selectedSheet = validSheet;
          _isLoading = false;
        });

        if (validSheet != null) await _loadMonthsAndStudents();
      }
    } catch (e) {
      setState(() => _isLoading = false);
      debugPrint('خطأ في تحميل آخر ملف: $e');
    }
  }

  Future<void> _pickExcelFile() async {
    try {
      await _requestPermissions();
      final selected = await ExcelFileAccessService.pickExcelDocument();
      if (selected == null) return;

      setState(() => _isLoading = true);

      final path = selected.reference;
      final fileName = selected.name;
      final bytes = await ExcelFileAccessService.readBytes(path);
      final sheets = await compute(_extractSheetNamesIsolate, bytes);

      final prefs = await SharedPreferences.getInstance();
      final savedSheet = prefs.getString('last_sheet_$fileName');
      final validSheet = (savedSheet != null && sheets.contains(savedSheet))
          ? savedSheet
          : (sheets.isNotEmpty ? sheets.first : null);

      setState(() {
        _excelLoaded = true;
        _excelFilePath = path;
        _excelFileName = fileName;
        _sheetNames = sheets;
        _selectedSheet = validSheet;
        _isLoading = false;
      });

      await prefs.setString('last_excel_file', path);
      await prefs.setString('last_excel_file_name', fileName);

      if (validSheet != null) await _loadMonthsAndStudents();
      _showSnack('✅ تم تحميل: $fileName');
    } catch (e) {
      setState(() => _isLoading = false);
      _showSnack('❌ تعذر قراءة الملف: $e');
    }
  }

  Future<void> _loadMonthsAndStudents() async {
    if (_excelFilePath == null || _selectedSheet == null) return;

    setState(() => _isLoading = true);

    try {
      final bytes = await ExcelFileAccessService.readBytes(_excelFilePath!);
      final result = await compute(_getMonthsAndStudentsIsolate, {
        'bytes': bytes,
        'sheetName': _selectedSheet!,
        'isTerm2': _isTerm2,
      });

      if (result.containsKey('error')) {
        debugPrint(result['error']);
        setState(() => _isLoading = false);
        return;
      }

      final students = result['students'] as int;
      final activeMonths = result['activeMonths'] as List<String>;
      final monthOrdinals = Map<String, int>.from(result['monthOrdinals'] as Map);

      setState(() {
        _totalStudentsCount = students;
        _monthsList = activeMonths;
        _monthOrdinals = monthOrdinals;
        _selectedMonthOrSubject =
            activeMonths.isNotEmpty ? activeMonths.first : null;
        _isLoading = false;
      });
    } catch (e) {
      setState(() => _isLoading = false);
      debugPrint('خطأ في استخراج الشهور: $e');
    }
  }

  void _switchTerm(bool isSecondTerm) {
    if (!_excelLoaded) return;
    setState(() => _isTerm2 = isSecondTerm);
    _loadMonthsAndStudents();
  }

  String _convertArabicHindiDigits(String input) {
    const map = {
      '٠': '0', '١': '1', '٢': '2', '٣': '3', '٤': '4',
      '٥': '5', '٦': '6', '٧': '7', '٨': '8', '٩': '9',
      '۰': '0', '۱': '1', '۲': '2', '۳': '3', '۴': '4',
      '۵': '5', '۶': '6', '۷': '7', '۸': '8', '۹': '9',
    };
    String out = input;
    map.forEach((k, v) => out = out.replaceAll(k, v));
    return out;
  }

  String _extractNumber(String text) {
    final converted = _convertArabicHindiDigits(text);
    final match = RegExp(r'\d+(?:[.,]\d+)?').firstMatch(converted);
    return match?.group(0)?.replaceAll(',', '.') ?? '';
  }

  img.Image _preprocessImageForOcr(img.Image src) {
    final processed = img.Image.from(src);
    for (int y = 0; y < processed.height; y++) {
      for (int x = 0; x < processed.width; x++) {
        final pixel = processed.getPixel(x, y);
        final num r = pixel.r, g = pixel.g, b = pixel.b;
        final luminance = 0.299 * r + 0.587 * g + 0.114 * b;
        final isRedInk = r > 100 && (r - g) > 50 && (r - b) > 50;
        final isBlueInk = b > 100 && (b - r) > 50 && (b - g) > 50;
        final isBlackInk = luminance < 100;

        if (isRedInk || isBlueInk || isBlackInk) {
          processed.setPixelRgb(x, y, 0, 0, 0);
        }
      }
    }
    return processed;
  }

  Future<Uint8List?> _cropRegionBesideQr({
    required img.Image fullImage,
    required Rect qrRect,
    required bool rightSide,
  }) async {
    try {
      final qrWidth = qrRect.width;
      final qrHeight = qrRect.height;
      if (qrWidth < 4 || qrHeight < 4) return null;

      final gap = qrWidth * 0.12;
      final regionWidth = qrWidth * (rightSide ? 1.35 : 1.65);
      final regionHeight = qrHeight * 1.30;
      final centerY = qrRect.center.dy;
      final left = rightSide
          ? qrRect.right + gap
          : qrRect.left - gap - regionWidth;
      final top = centerY - (regionHeight / 2);
      final bounds = Rect.fromLTRB(
        left.clamp(0.0, fullImage.width.toDouble()).toDouble(),
        top.clamp(0.0, fullImage.height.toDouble()).toDouble(),
        (left + regionWidth).clamp(0.0, fullImage.width.toDouble()).toDouble(),
        (top + regionHeight).clamp(0.0, fullImage.height.toDouble()).toDouble(),
      );
      final x = bounds.left.floor();
      final y = bounds.top.floor();
      final width = bounds.width.floor();
      final height = bounds.height.floor();
      if (width < 8 || height < 8) return null;

      var region = img.copyCrop(
        fullImage,
        x: x,
        y: y,
        width: width,
        height: height,
      );
      region = _preprocessImageForOcr(region);
      return Uint8List.fromList(img.encodePng(region));
    } catch (_) {
      return null;
    }
  }


  Future<String> _ocrFromBytes(Uint8List bytes) async {
    File? tempFile;
    Directory? tempDir;
    try {
      tempDir = await Directory.systemTemp.createTemp('ocr_');
      tempFile = File('${tempDir.path}/img.png');
      await tempFile.writeAsBytes(bytes);
      final input = InputImage.fromFile(tempFile);
      final result = await _latinRecognizer.processImage(input);
      return result.text.trim();
    } catch (e) {
      return '';
    } finally {
      try {
        await tempFile?.delete();
      } catch (_) {}
      try {
        await tempDir?.delete();
      } catch (_) {}
    }
  }

  Future<int?> _expectedPrintedExamCode() async {
    final path = _excelFilePath;
    final sheetName = _selectedSheet;
    final period = _selectedMonthOrSubject;
    if (path == null || sheetName == null || period == null) return null;

    final isFinalTerm = _isFasl1(period) || _isFasl2(period);
    if (isFinalTerm) {
      final subjects = await StudentExcelService.getSubjectSheetNames(path);
      final index = subjects.indexOf(sheetName);
      return index < 0 ? null : index + 1;
    }
    return _monthOrdinals[period];
  }

  Future<void> _saveGradeDirectly() async {
    if (!_excelLoaded || _excelFilePath == null || _selectedSheet == null) {
      _showSnack('⚠️ اختر ملف الأكسيل أولاً');
      return;
    }
    if (_secretCode.isEmpty) {
      _showSnack('⚠️ امسح رمز QR أولاً');
      return;
    }
    if (_selectedMonthOrSubject == null) {
      _showSnack('⚠️ اختر الشهر/الفترة أولاً');
      return;
    }

    final double? gradeVal = double.tryParse(
      _convertArabicHindiDigits(_gradeController.text.trim()),
    );
    if (gradeVal == null) {
      _showSnack('⚠️ الدرجة غير صحيحة');
      return;
    }

    final isFinalTerm = _isFasl1(_selectedMonthOrSubject!) ||
        _isFasl2(_selectedMonthOrSubject!);
    if (isFinalTerm && _printedExamCode.isNotEmpty) {
      try {
        final expectedCode = await _expectedPrintedExamCode();
        final detectedCode =
            int.tryParse(_convertArabicHindiDigits(_printedExamCode));
        if (expectedCode != null && detectedCode != expectedCode) {
          _showSnack(
            'كود المادة المقروء ($detectedCode) لا يطابق ترتيب المادة المختارة؛ المتوقع ($expectedCode).',
          );
          return;
        }
      } catch (e) {
        _showSnack('تعذر التحقق من كود المادة: $e');
        return;
      }
    }

    setState(() => _isLoading = true);
    try {
      final originalBytes = await ExcelFileAccessService.readBytes(_excelFilePath!);
      final result = await compute(_saveGradeIsolate, {
        'bytes': originalBytes,
        'sheetName': _selectedSheet!,
        'secretCode': _secretCode,
        'selectedMonth': _selectedMonthOrSubject!,
        'gradeVal': gradeVal,
      });

      if (result['success'] == true) {
        final updatedBytes = result['updatedBytes'] as Uint8List;
        await ExcelFileAccessService.writeBytes(_excelFilePath!, updatedBytes);

        final readBack = await ExcelFileAccessService.readBytes(_excelFilePath!);
        final verification = await compute(_verifySavedGradeIsolate, {
          'bytes': readBack,
          'sheetName': _selectedSheet!,
          'secretCode': _secretCode,
          'targetCol': result['targetCol'] as int,
          'gradeVal': gradeVal,
        });
        if (verification['verified'] != true) {
          await ExcelFileAccessService.writeBytes(_excelFilePath!, originalBytes);
          throw Exception(
            'لم يتم العثور على الدرجة في موضعها بعد إعادة فتح المصنف؛ تمت استعادة النسخة السابقة. ${verification['reason'] ?? ''}',
          );
        }

        final studentName = (result['studentName'] ?? '').toString();
        final seatNo = (result['seatNo'] ?? '').toString();
        final cellRef = _cellReference(
          result['targetCol'] as int,
          result['targetRow'] as int,
        );
        final fileName = _excelFileName ?? 'ملف Excel المحدد';

        setState(() {
          _scannedStudentsCount++;
          _secretCode = '';
          _printedExamCode = '';
          _gradeController.clear();
        });
        _showSnack(
          'تم حفظ الدرجة ($gradeVal) والتحقق منها للطالب $studentName (جلوس $seatNo)، '
          'في الملف [$fileName]، الورقة [$_selectedSheet]، الفترة [$_selectedMonthOrSubject]، الخلية [$cellRef].',
        );
      } else if (result['message'] == 'رصد مسبق') {
        _showDialogAlert(
          title: '⚠️ رصد مسبق!',
          message:
              'الطالب ($_secretCode) تم رصده مسبقاً في ($_selectedMonthOrSubject) بدرجة (${result['existingText']}).\\n\\nإذا أردت تعديل الدرجة، امسحها يدوياً.',
        );
      } else {
        _showSnack('❌ ${result['message']}');
      }
    } catch (e) {
      _showSnack('❌ خطأ أثناء الحفظ: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showDialogAlert({required String title, required String message}) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(title,
            style: const TextStyle(
                color: Colors.redAccent, fontWeight: FontWeight.bold)),
        content: Text(message),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('حسناً')),
        ],
      ),
    );
  }

  Future<void> _processCapture(BarcodeCapture capture) async {
    if (_isProcessingCapture) return;
    if (capture.barcodes.isEmpty || capture.barcodes.first.rawValue == null) return;
    if (!_excelLoaded || _excelFilePath == null || _selectedSheet == null ||
        _selectedMonthOrSubject == null) {
      _showSnack('اختر ملف أعمال السنة والمادة وفترة الرصد أولاً.');
      return;
    }

    final barcode = capture.barcodes.first;
    final rawQr = barcode.rawValue!.trim();
    if (rawQr.isEmpty) return;

    _isProcessingCapture = true;
    await _scannerController.stop();
    if (mounted) {
      setState(() {
        _secretCode = '';
        _printedExamCode = '';
        _gradeController.clear();
      });
    }

    try {
      if (capture.image == null) {
        _showSnack('لم يتم التقاط صورة الورقة.');
        return;
      }

      // المرحلة الأولى: قراءة كود الشهر أو المادة قبل قراءة الدرجة.
      final fullImage = img.decodeImage(capture.image!);
      if (fullImage == null || barcode.corners.length < 4 ||
          capture.size.width <= 0 || capture.size.height <= 0) {
        _showSnack('تعذر تحديد موضع كود الشهر/المادة بجوار QR.');
        return;
      }
      final oriented = img.bakeOrientation(fullImage);
      final scaleX = oriented.width / capture.size.width;
      final scaleY = oriented.height / capture.size.height;
      final xs = barcode.corners.map((point) => point.dx * scaleX).toList();
      final ys = barcode.corners.map((point) => point.dy * scaleY).toList();
      final qrRect = Rect.fromLTRB(
        xs.reduce(math.min), ys.reduce(math.min),
        xs.reduce(math.max), ys.reduce(math.max),
      );
      // في الاختبارات الشهرية لا نتحقق من الرقم المطبوع؛
      // أما ف١/ف٢ فيجب أن يطابق رقم المادة ترتيب الورقة المختارة.
      final isTerm = (_isFasl1(_selectedMonthOrSubject!) || _isFasl2(_selectedMonthOrSubject!));
      String targetSheet = _selectedSheet!;
      int? detectedCode;

      if (isTerm) {
        final rightBytes = await _cropRegionBesideQr(
          fullImage: oriented, qrRect: qrRect, rightSide: true,
        );
        final printedText = rightBytes == null
            ? ''
            : _extractNumber(await _ocrFromBytes(rightBytes));
        detectedCode = int.tryParse(_convertArabicHindiDigits(printedText));
        if (detectedCode == null || detectedCode < 1) {
          _showSnack('تعذر قراءة كود المادة. لم تتم قراءة الدرجة.');
          return;
        }

        final subjects =
            await StudentExcelService.getSubjectSheetNames(_excelFilePath!);
        final selectedSubjectIndex = subjects.indexOf(_selectedSheet!);
        if (selectedSubjectIndex < 0) {
          _showSnack('المادة المختارة غير موجودة ضمن أوراق المواد في ملف أعمال السنة.');
          return;
        }
        final expectedSubjectCode = selectedSubjectIndex + 1;
        if (detectedCode != expectedSubjectCode) {
          _showSnack(
            'كود المادة المقروء ($detectedCode) لا يطابق المادة المختارة ($_selectedSheet)؛ المتوقع ($expectedSubjectCode).',
          );
          return;
        }
      }
      
      // المرحلة الثانية: لا نقرأ الدرجة إلا بعد التأكد من وجود الرقم السري مرة واحدة.
      final workbookBytes = await ExcelFileAccessService.readBytes(_excelFilePath!);
      final validation = await compute(_validateSecretCodeIsolate, {
        'bytes': workbookBytes,
        'sheetName': targetSheet,
        'secretCode': rawQr,
      });
      if (validation['found'] != true) {
        await _scannerController.stop();
        if (mounted) setState(() => _isScanningActive = false);
        final message = validation['duplicate'] == true
            ? 'الرقم السري لهذا الطالب مكرر في ورقة المادة ($targetSheet)، ولا يمكن متابعة الرصد.'
            : 'لا يوجد رقم سري لهذا الطالب في ورقة المادة ($targetSheet). راجع كشف الطلاب أو أعد توليد الرقم السري.';
        _showDialogAlert(title: 'لا يمكن متابعة الرصد', message: message);
        return;
      }

      // المرحلة الثالثة: بعد نجاح التحقق فقط تُقرأ الدرجة المكتوبة.
      final leftBytes = await _cropRegionBesideQr(
        fullImage: oriented, qrRect: qrRect, rightSide: false,
      );
      final gradeText = leftBytes == null ? '' : _extractNumber(await _ocrFromBytes(leftBytes));
      if (mounted) {
        setState(() {
          _secretCode = _normalizeSecretCode(rawQr);
          _printedExamCode = detectedCode?.toString() ?? '';
          if (gradeText.isNotEmpty) _gradeController.text = gradeText;
        });
      }
      _showSnack(gradeText.isNotEmpty
          ? 'تم التحقق من الرقم السري وقراءة الدرجة ($gradeText).'
          : 'تم التحقق من الرقم السري؛ تعذر قراءة الدرجة، أدخلها يدوياً.');
    } catch (e) {
      _showSnack('تعذر إكمال المسح: $e');
    } finally {
      _isProcessingCapture = false;
      if (mounted && _isScanningActive) await _scannerController.start();
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _toggleScanning() async {
    if (!_excelLoaded) {
      _showSnack('⚠️ اختر ملف الأكسيل أولاً');
      return;
    }
    setState(() => _isScanningActive = !_isScanningActive);
    if (_isScanningActive) {
      await _scannerController.start();
      if (_isTorchOn) await _scannerController.toggleTorch();
    } else {
      await _scannerController.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F8E9),
      appBar: AppBar(
        title: const Text('إدخال الدرجات من أوراق الإجابة',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: Colors.white)),
        backgroundColor: const Color(0xFF0288D1),
        centerTitle: true,
        actions: [
          if (_excelLoaded && _excelFilePath != null)
            IconButton(
              icon: const Icon(Icons.table_chart, color: Colors.white),
              tooltip: 'فتح الملف في تطبيق آخر',
              onPressed: () async {
                try {
                  const mimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
                  if (ExcelFileAccessService.isDocumentUri(_excelFilePath!)) {
                    await ExcelFileAccessService.openDocumentExternally(_excelFilePath!, mimeType);
                  } else {
                    final result = await OpenFilex.open(_excelFilePath!, type: mimeType);
                    if (result.type != ResultType.done) _showSnack('تعذر فتح الملف: ${result.message}');
                  }
                } catch (e) {
                  _showSnack('تعذر فتح الملف الأصلي: $e');
                }
              },
            ),
          IconButton(
            icon: Icon(_isTorchOn ? Icons.flash_on : Icons.flash_off,
                color: Colors.white),
            onPressed: () async {
              setState(() => _isTorchOn = !_isTorchOn);
              if (_isScanningActive) await _scannerController.toggleTorch();
            },
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF4CAF50),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(25)),
              ),
              icon: _isLoading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.folder_open, color: Colors.white),
              onPressed: _isLoading ? null : _pickExcelFile,
              label: Text(
                _excelLoaded
                    ? 'تغيير ملف الأكسيل'
                    : 'اختر ملف الأكسيل (الكشوفات)',
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 15),
              ),
            ),
            const SizedBox(height: 8),

            Container(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _excelLoaded
                      ? Colors.green.shade400
                      : Colors.grey.shade300,
                  width: _excelLoaded ? 1.5 : 1.0,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(_excelLoaded ? Icons.check_circle : Icons.info_outline,
                      color: _excelLoaded ? Colors.green : Colors.grey,
                      size: 18),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _excelFileName ?? 'لم يتم تحديد ملف إكسيل بعد',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: _excelLoaded
                              ? Colors.black87
                              : Colors.red.shade700),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            const Text('المادة (ورقة العمل):',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                  color: _excelLoaded ? Colors.white : Colors.grey.shade200,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300)),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedSheet,
                  isExpanded: true,
                  hint: Text(
                      _excelLoaded
                          ? 'اختر المادة'
                          : 'يرجى اختيار ملف الأكسيل أولاً',
                      style: TextStyle(
                          color: _excelLoaded ? Colors.black54 : Colors.grey)),
                  items: _excelLoaded
                      ? _sheetNames
                          .map((s) => DropdownMenuItem(
                              value: s,
                              child: Text(s,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold))))
                          .toList()
                      : null,
                  onChanged: (_excelLoaded && !_isLoading)
                      ? (v) async {
                          setState(() => _selectedSheet = v);
                          final prefs = await SharedPreferences.getInstance();
                          await prefs.setString('last_sheet_$_excelFileName', v!);
                          _loadMonthsAndStudents();
                        }
                      : null,
                ),
              ),
            ),
            const SizedBox(height: 12),

            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: (!_isTerm2 && _excelLoaded)
                          ? const Color(0xFF1976D2)
                          : Colors.white,
                      foregroundColor: (!_isTerm2 && _excelLoaded)
                          ? Colors.white
                          : Colors.black87,
                      side: BorderSide(
                          color: _excelLoaded
                              ? const Color(0xFF1976D2)
                              : Colors.grey),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    onPressed: (_excelLoaded && !_isLoading)
                        ? () => _switchTerm(false)
                        : null,
                    child: const Text('اختبار الفصل الأول',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: (_isTerm2 && _excelLoaded)
                          ? const Color(0xFF1976D2)
                          : Colors.white,
                      foregroundColor: (_isTerm2 && _excelLoaded)
                          ? Colors.white
                          : Colors.black87,
                      side: BorderSide(
                          color: _excelLoaded
                              ? const Color(0xFF1976D2)
                              : Colors.grey),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    onPressed: (_excelLoaded && !_isLoading)
                        ? () => _switchTerm(true)
                        : null,
                    child: const Text('اختبار الفصل الثاني',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 12)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),

            const Text('فترة الرصد (الشهر / نهاية الفصل):',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                  color: _excelLoaded ? Colors.white : Colors.grey.shade200,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300)),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedMonthOrSubject,
                  isExpanded: true,
                  hint: const Text('حدد الشهر أو الفترة'),
                  items: _excelLoaded
                      ? _monthsList.map((m) {
                          final isTerm = m == 'ف١' || m == 'ف٢';
                          return DropdownMenuItem(
                            value: m,
                            child: Text(
                              isTerm ? '$m (نهاية الفصل)' : m,
                              style: TextStyle(
                                  fontWeight: isTerm
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                  color: isTerm
                                      ? const Color(0xFF0F766E)
                                      : Colors.black87),
                            ),
                          );
                        }).toList()
                      : null,
                  onChanged: (_excelLoaded && !_isLoading)
                      ? (v) => setState(() => _selectedMonthOrSubject = v)
                      : null,
                ),
              ),
            ),
            const SizedBox(height: 10),

            const Text('الرقم السري للطالب:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            const SizedBox(height: 4),
            Container(
              height: 48,
              decoration: BoxDecoration(
                  color: _excelLoaded ? Colors.white : Colors.grey.shade200,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300)),
              child: Center(
                child: Text(
                  _secretCode.isNotEmpty ? _secretCode : 'سيظهر بعد المسح',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      color: _secretCode.isNotEmpty
                          ? const Color(0xFF1976D2)
                          : Colors.grey),
                ),
              ),
            ),
            if (_selectedMonthOrSubject != null &&
                (_isFasl1(_selectedMonthOrSubject!) ||
                    _isFasl2(_selectedMonthOrSubject!))) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Row(
                  children: [
                    const Text('كود المادة المقروء:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                    const SizedBox(width: 8),
                    Text(
                      _printedExamCode.isNotEmpty ? _printedExamCode : 'لم يُقرأ بعد',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: _printedExamCode.isNotEmpty ? Colors.teal.shade800 : Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],

            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('الدرجة:',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 13)),
                      const SizedBox(height: 4),
                      TextField(
                        controller: _gradeController,
                        enabled: _excelLoaded && !_isLoading,
                        textAlign: TextAlign.center,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16),
                        decoration: InputDecoration(
                          hintText: '0.0',
                          filled: true,
                          fillColor: _excelLoaded
                              ? Colors.white
                              : Colors.grey.shade200,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 10),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('العداد:',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 13)),
                      const SizedBox(height: 4),
                      Container(
                        height: 48,
                        decoration: BoxDecoration(
                            color: _excelLoaded
                                ? Colors.white
                                : Colors.grey.shade200,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.grey.shade300)),
                        child: Center(
                          child: Text(
                            '$_totalStudentsCount / $_scannedStudentsCount',
                            style: TextStyle(
                                color: _excelLoaded
                                    ? const Color(0xFF2E7D32)
                                    : Colors.grey,
                                fontWeight: FontWeight.bold,
                                fontSize: 16),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: !_excelLoaded
                    ? Colors.grey
                    : (_isScanningActive
                        ? Colors.red.shade700
                        : const Color(0xFF4CAF50)),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(25)),
              ),
              icon: Icon(_isScanningActive ? Icons.stop : Icons.camera_alt,
                  color: Colors.white),
              label: Text(
                _isScanningActive ? 'إيقاف الكاميرا' : 'ابدأ المسح',
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 14),
              ),
              onPressed:
                  (_excelLoaded && !_isLoading) ? _toggleScanning : null,
            ),
            const SizedBox(height: 8),

            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _excelLoaded
                    ? const Color(0xFF0288D1)
                    : const Color(0xFFB0BEC5),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(25)),
              ),
              onPressed:
                  (_excelLoaded && !_isLoading) ? _saveGradeDirectly : null,
              child: _isLoading
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2))
                  : const Text('تأكيد وحفظ الدرجة',
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 14)),
            ),
            const SizedBox(height: 12),

            if (_isScanningActive && _excelLoaded)
              Container(
                height: 220,
                decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade400, width: 2)),
                clipBehavior: Clip.antiAlias,
                child: MobileScanner(
                    controller: _scannerController, onDetect: _processCapture),
              ),
          ],
        ),
      ),
    );
  }
}
