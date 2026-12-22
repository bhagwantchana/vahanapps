import 'dart:typed_data';

import 'package:fleet_monitor/models/model_helpers.dart';
import 'package:fleet_monitor/models/report_model.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Generates a branded VahanConnect A4 landscape PDF from a loaded [ReportData].
/// Uses built-in PDF Helvetica fonts and sanitizes non-Latin characters so it
/// works reliably offline without bundling megabytes of custom font files.
class ReportPdfBuilder {
  const ReportPdfBuilder._();

  static const PdfColor _brandBlue = PdfColor.fromInt(0xFF2D5C88);
  static const PdfColor _brandGreen = PdfColor.fromInt(0xFF7BC043);
  static const PdfColor _lightSurface = PdfColor.fromInt(0xFFF4F7FA);
  static const PdfColor _borderGrey = PdfColor.fromInt(0xFFDDE4EC);
  static const int maxPdfRows = 150;

  static Future<Uint8List> build(ReportData report, {String? fallbackTitle}) async {
    final doc = pw.Document(
      title: _ascii(report.title.isNotEmpty ? report.title : (fallbackTitle ?? 'VahanConnect Report')),
      author: 'VahanConnect',
    );

    final title = _ascii(
      report.title.isNotEmpty
          ? report.title
          : (fallbackTitle ?? humanizeSnakeCase(report.reportKey)),
    );
    final period = (report.fromDate.isNotEmpty && report.toDate.isNotEmpty)
        ? '${_ascii(report.fromDate)} to ${_ascii(report.toDate)}'
        : (report.fromDate.isNotEmpty ? _ascii(report.fromDate) : 'Recent Period');

    final rawRows = report.rows;
    final exportedRows = rawRows.take(maxPdfRows).toList(growable: false);
    final columns = exportedRows.isNotEmpty
        ? _selectPdfColumns(exportedRows.first.keys.toList(growable: false))
        : const <String>[];

    final now = DateTime.now();
    final generatedAt =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.fromLTRB(24, 24, 24, 28),
        header: (ctx) => _buildHeader(title, period, generatedAt, ctx.pageNumber),
        footer: (ctx) => _buildFooter(ctx.pageNumber, ctx.pagesCount, rawRows.length),
        build: (ctx) => <pw.Widget>[
          if (report.summaryCards.isNotEmpty) ...<pw.Widget>[
            _buildSummaryRow(report.summaryCards),
            pw.SizedBox(height: 14),
          ],
          if (columns.isNotEmpty)
            _buildTable(columns, exportedRows)
          else
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 24),
              child: pw.Text(
                'No rows available for this report period.',
                style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey700),
              ),
            ),
        ],
      ),
    );

    return doc.save();
  }

  static List<String> _selectPdfColumns(List<String> keys) {
    // Drop noisy internal IDs when better display columns exist.
    const skip = <String>{'id', 'vehicle_id', 'device_id', 'customer_id', 'vendor_id'};
    final filtered = keys.where((k) => !skip.contains(k)).toList(growable: false);
    final chosen = filtered.isNotEmpty ? filtered : keys;
    return chosen.take(9).toList(growable: false);
  }

  static pw.Widget _buildHeader(
    String title,
    String period,
    String generatedAt,
    int pageNumber,
  ) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: <pw.Widget>[
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: const pw.BoxDecoration(
            color: _brandBlue,
            borderRadius: pw.BorderRadius.all(pw.Radius.circular(6)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: <pw.Widget>[
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: <pw.Widget>[
                  pw.Text(
                    'VahanConnect Fleet Report',
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    title,
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 15,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
              ),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: <pw.Widget>[
                  pw.Text(
                    'Period: $period',
                    style: const pw.TextStyle(color: PdfColors.white, fontSize: 9.5),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    'Generated: $generatedAt',
                    style: const pw.TextStyle(color: PdfColors.grey200, fontSize: 8.5),
                  ),
                ],
              ),
            ],
          ),
        ),
        pw.Container(height: 3, color: _brandGreen),
        if (pageNumber == 1) pw.SizedBox(height: 12) else pw.SizedBox(height: 8),
      ],
    );
  }

  static pw.Widget _buildSummaryRow(List<ReportSummaryCard> cards) {
    return pw.Wrap(
      spacing: 8,
      runSpacing: 8,
      children: cards
          .take(6)
          .map(
            (card) => pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: pw.BoxDecoration(
                color: _lightSurface,
                border: pw.Border.all(color: _borderGrey, width: 0.7),
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: <pw.Widget>[
                  pw.Text(
                    _ascii(card.label),
                    style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    _ascii(card.value),
                    style: pw.TextStyle(
                      fontSize: 12,
                      fontWeight: pw.FontWeight.bold,
                      color: _brandBlue,
                    ),
                  ),
                ],
              ),
            ),
          )
          .toList(growable: false),
    );
  }

  static pw.Widget _buildTable(
    List<String> columns,
    List<Map<String, dynamic>> rows,
  ) {
    return pw.TableHelper.fromTextArray(
      headers: columns.map((c) => _ascii(humanizeSnakeCase(c))).toList(growable: false),
      data: rows
          .map(
            (row) => columns
                .map((c) => _ascii((row[c] ?? '').toString()))
                .toList(growable: false),
          )
          .toList(growable: false),
      headerStyle: pw.TextStyle(
        color: PdfColors.white,
        fontSize: 8.5,
        fontWeight: pw.FontWeight.bold,
      ),
      headerDecoration: const pw.BoxDecoration(color: _brandBlue),
      cellStyle: const pw.TextStyle(fontSize: 8, color: PdfColors.grey900),
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      oddRowDecoration: const pw.BoxDecoration(color: _lightSurface),
      border: pw.TableBorder.all(color: _borderGrey, width: 0.5),
      headerAlignment: pw.Alignment.centerLeft,
      cellAlignment: pw.Alignment.centerLeft,
    );
  }

  static pw.Widget _buildFooter(int pageNumber, int pagesCount, int totalRows) {
    final truncatedNote = totalRows > maxPdfRows
        ? 'Showing first $maxPdfRows of $totalRows rows (use CSV for full export)  |  '
        : '';
    return pw.Padding(
      padding: const pw.EdgeInsets.only(top: 6),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: <pw.Widget>[
          pw.Text(
            '${truncatedNote}VahanConnect GPS Fleet Tracking',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
          pw.Text(
            'Page $pageNumber of $pagesCount',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
        ],
      ),
    );
  }

  /// Helvetica renders CP1252/ASCII cleanly; strip unsupported codepoints so
  /// unexpected Unicode symbols never fail PDF generation.
  static String _ascii(String input) {
    return input
        .replaceAll('·', '-')
        .replaceAll('•', '-')
        .replaceAll('–', '-')
        .replaceAll('—', '-')
        .replaceAll('₹', 'Rs.')
        .replaceAll(RegExp(r'[^\x20-\x7E]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
