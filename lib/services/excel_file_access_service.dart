import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

class ExcelFileSelection {
  final String reference;
  final String name;

  const ExcelFileSelection({required this.reference, required this.name});
}

/// Reads and writes the selected workbook through its original Android document URI.
/// Every write is validated after read-back; the previous bytes are restored on failure.
class ExcelFileAccessService {
  static const MethodChannel _channel =
      MethodChannel('com.fawaz.exam_maker_app/document_pdf');

  static Future<ExcelFileSelection?> pickExcelDocument() async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'pickExcelDocument',
    );
    if (result == null) return null;

    final uri = result['uri']?.toString();
    final name = result['name']?.toString() ?? 'workbook.xlsx';
    if (uri == null || uri.isEmpty) {
      throw Exception('لم يُرجع منتقي الملفات مرجعًا صالحًا للملف.');
    }

    final extension = name.toLowerCase().split('.').last;
    if (extension != 'xlsx' && extension != 'xlsm') {
      throw Exception('الصيغة المدعومة هي XLSX أو XLSM للحفاظ على بنية المصنف.');
    }
    return ExcelFileSelection(reference: uri, name: name);
  }

  static bool isSupportedExcelName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.xlsx') || lower.endsWith('.xlsm');
  }

  static Future<String> getDisplayName(String reference) async {
    if (isDocumentUri(reference)) {
      final name = await _channel.invokeMethod<String>(
        'getExcelDocumentName',
        <String, dynamic>{'uri': reference},
      );
      if (name != null && name.trim().isNotEmpty) return name;
      throw Exception('تعذر استعادة الاسم الحقيقي لملف Excel من مزود الملفات. أعد اختيار الملف.');
    }
    return reference.split(RegExp(r'[/\\\\]')).last;
  }

  static bool isDocumentUri(String reference) =>
      reference.startsWith('content://');

  static Future<Uint8List> readBytes(String reference) async {
    if (isDocumentUri(reference)) {
      final bytes = await _channel.invokeMethod<Uint8List>(
        'readExcelDocument',
        <String, dynamic>{'uri': reference},
      );
      if (bytes == null || bytes.isEmpty) {
        throw Exception('ملف Excel الأصلي فارغ أو تعذرت قراءته.');
      }
      return bytes;
    }

    final file = File(reference);
    if (!await file.exists()) {
      throw Exception('ملف Excel المحدد غير موجود أو لم يعد متاحًا.');
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw Exception('ملف Excel الأصلي فارغ.');
    return bytes;
  }

  static Future<void> openDocumentExternally(
    String reference,
    String mimeType,
  ) async {
    if (!isDocumentUri(reference)) {
      throw Exception('مرجع المستند ليس رابطًا مباشرًا من منتقي Android.');
    }
    final opened = await _channel.invokeMethod<bool>(
      'openExcelDocument',
      <String, dynamic>{'uri': reference, 'mimeType': mimeType},
    );
    if (opened != true) {
      throw Exception('لم يؤكد النظام فتح ملف Excel الأصلي.');
    }
  }

  static Set<String> _validateAndListEntries(Uint8List bytes) {
    if (bytes.length < 100) {
      throw Exception('بيانات ملف Excel الناتج أقصر من الحد المتوقع.');
    }
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = archive.files.where((file) => file.isFile).toList();
    final names = files.map((file) => file.name.replaceAll('\\', '/')).toSet();

    for (final required in [
      '[Content_Types].xml',
      'xl/workbook.xml',
      'xl/_rels/workbook.xml.rels',
    ]) {
      if (!names.contains(required)) {
        throw Exception('ملف Excel يفتقد المكوّن الأساسي: $required');
      }
    }

    final workbookFile = archive.findFile('xl/workbook.xml');
    if (workbookFile == null) throw Exception('تعذر قراءة بنية المصنف.');
    final workbook = XmlDocument.parse(
      utf8.decode(workbookFile.content as List<int>),
    );
    final sheets = workbook.descendants
        .whereType<XmlElement>()
        .where((element) => element.name.local == 'sheet')
        .toList();
    if (sheets.isEmpty) throw Exception('ملف Excel لا يحتوي على أوراق عمل.');

    final worksheetNames = names.where((name) =>
        name.startsWith('xl/worksheets/') && name.endsWith('.xml'));
    if (worksheetNames.isEmpty) {
      throw Exception('ملف Excel لا يحتوي على ملفات أوراق العمل.');
    }
    for (final name in worksheetNames) {
      final sheetFile = archive.findFile(name);
      if (sheetFile == null) throw Exception('تعذر العثور على ورقة العمل $name.');
      XmlDocument.parse(utf8.decode(sheetFile.content as List<int>));
    }
    return names;
  }

  static Future<void> _writeRaw(String reference, Uint8List bytes) async {
    if (isDocumentUri(reference)) {
      final saved = await _channel.invokeMethod<bool>(
        'writeExcelDocument',
        <String, dynamic>{'uri': reference, 'bytes': bytes},
      );
      if (saved != true) {
        throw Exception('لم يؤكد مزود الملفات حفظ التغييرات في الملف الأصلي.');
      }
      return;
    }

    final file = File(reference);
    if (!await file.exists()) {
      throw Exception('ملف Excel الأصلي غير موجود لحفظ التغييرات.');
    }
    await file.writeAsBytes(bytes, flush: true);
  }

  static void _validateUnchangedPackageParts(
    Uint8List originalBytes,
    Uint8List updatedBytes,
  ) {
    final original = ZipDecoder().decodeBytes(originalBytes);
    final updated = ZipDecoder().decodeBytes(updatedBytes);
    final updatedFiles = <String, List<int>>{
      for (final file in updated.files.where((file) => file.isFile))
        file.name.replaceAll('\\\\', '/'): file.content as List<int>,
    };

    bool isMutableMetadata(String name) {
      final normalized = name.replaceAll('\\\\', '/');
      return normalized.startsWith('xl/worksheets/') ||
          normalized == 'xl/calcChain.xml' ||
          normalized == 'xl/workbook.xml' ||
          normalized == 'xl/_rels/workbook.xml.rels' ||
          normalized == '[Content_Types].xml';
    }

    for (final file in original.files.where((file) => file.isFile)) {
      final name = file.name.replaceAll('\\\\', '/');
      if (isMutableMetadata(name)) continue;
      final before = file.content as List<int>;
      final after = updatedFiles[name];
      if (after == null || before.length != after.length) {
        throw Exception('تغير أحد مكونات تنسيق المصنف أو فُقد أثناء التحديث: $name');
      }
      for (var i = 0; i < before.length; i++) {
        if (before[i] != after[i]) {
          throw Exception('تغير أحد مكونات تنسيق المصنف؛ أُوقف الحفظ لحماية التنسيقات: $name');
        }
      }
    }

    Map<String, String> formulaSignatures(Archive archive) {
      final signatures = <String, String>{};
      for (final file in archive.files.where((file) =>
          file.isFile &&
          file.name.replaceAll('\\\\', '/').startsWith('xl/worksheets/') &&
          file.name.toLowerCase().endsWith('.xml'))) {
        final document = XmlDocument.parse(
          utf8.decode(file.content as List<int>),
        );
        for (final cell in document.descendants.whereType<XmlElement>().where(
              (element) => element.name.local == 'c',
            )) {
          final reference = cell.getAttribute('r');
          if (reference == null) continue;
          for (final formula in cell.children.whereType<XmlElement>().where(
                (element) => element.name.local == 'f',
              )) {
            signatures['${file.name}!$reference'] =
                formula.toXmlString(pretty: false);
          }
        }
      }
      return signatures;
    }

    Map<String, String> cellStyleSignatures(Archive archive) {
      final signatures = <String, String>{};
      for (final file in archive.files.where((file) =>
          file.isFile &&
          file.name.replaceAll('\\\\', '/').startsWith('xl/worksheets/') &&
          file.name.toLowerCase().endsWith('.xml'))) {
        final document = XmlDocument.parse(
          utf8.decode(file.content as List<int>),
        );
        for (final cell in document.descendants.whereType<XmlElement>().where(
              (element) => element.name.local == 'c',
            )) {
          final reference = cell.getAttribute('r');
          if (reference != null) {
            signatures['${file.name}!$reference'] = cell.getAttribute('s') ?? '';
          }
        }
      }
      return signatures;
    }

    final originalStyles = cellStyleSignatures(original);
    final updatedStyles = cellStyleSignatures(updated);
    for (final entry in originalStyles.entries) {
      if (updatedStyles[entry.key] != entry.value) {
        throw Exception('تغير تنسيق خلية موجودة في المصنف (${entry.key})؛ أُوقف الحفظ لحماية التنسيقات.');
      }
    }

    final originalFormulas = formulaSignatures(original);
    final updatedFormulas = formulaSignatures(updated);
    if (originalFormulas.length != updatedFormulas.length) {
      throw Exception('تغير عدد معادلات المصنف؛ أُوقف الحفظ لحماية الدوال.');
    }
    for (final entry in originalFormulas.entries) {
      if (updatedFormulas[entry.key] != entry.value) {
        throw Exception('تغيرت معادلة في المصنف (${entry.key})؛ أُوقف الحفظ لحماية الدوال.');
      }
    }
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Future<void> writeBytes(
    String reference,
    Uint8List bytes, {
    Uint8List? expectedOriginalBytes,
  }) async {
    if (bytes.isEmpty) throw Exception('لا توجد بيانات صالحة لحفظها في Excel.');

    final backup = await readBytes(reference);
    if (expectedOriginalBytes != null &&
        !_sameBytes(backup, expectedOriginalBytes)) {
      throw Exception('تغير ملف Excel في تطبيق آخر بعد تحميله. لم تُكتب أي بيانات؛ أعد تحميل الملف ثم حاول مجددًا.');
    }
    final backupEntries = _validateAndListEntries(backup);
    _validateUnchangedPackageParts(backup, bytes);
    final newEntries = _validateAndListEntries(bytes);
    if (!newEntries.containsAll(backupEntries.where((name) =>
        name != 'xl/calcChain.xml')) ||
        !backupEntries.containsAll(newEntries.where((name) =>
            name != 'xl/calcChain.xml'))) {
      throw Exception('تغيرت مكونات المصنف على نحو غير متوقع؛ أُوقف الحفظ لحماية الملف الأصلي.');
    }

    try {
      await _writeRaw(reference, bytes);
      final readBack = await readBytes(reference);
      final savedEntries = _validateAndListEntries(readBack);
      if (!savedEntries.containsAll(newEntries) ||
          !newEntries.containsAll(savedEntries) ||
          !_sameBytes(readBack, bytes)) {
        throw Exception('لم تتطابق بيانات الملف بعد إعادة قراءته مع البيانات المطلوب حفظها.');
      }
    } catch (error) {
      try {
        await _writeRaw(reference, backup);
        final restored = await readBytes(reference);
        final restoredEntries = _validateAndListEntries(restored);
        if (!restoredEntries.containsAll(backupEntries) ||
            !backupEntries.containsAll(restoredEntries) ||
            !_sameBytes(restored, backup)) {
          throw Exception('لم تتطابق بيانات الملف المستعادة مع النسخة الأصلية.');
        }
      } catch (restoreError) {
        throw Exception(
          'فشل حفظ ملف Excel، وتعذر تأكيد استعادة النسخة السابقة. '
          'لا تستخدم الملف قبل فحصه. تفاصيل الحفظ: $error. تفاصيل الاستعادة: $restoreError',
        );
      }
      throw Exception(
        'فشل التحقق من الحفظ؛ تمت استعادة النسخة السابقة من ملف Excel. التفاصيل: $error',
      );
    }
  }
}
