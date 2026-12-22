import 'package:fleet_monitor/models/document_item_model.dart';
import 'package:fleet_monitor/models/report_model.dart';
import 'package:fleet_monitor/services/report_pdf_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ReportPdfBuilder generates valid non-empty PDF bytes with Unicode sanitization', () async {
    final report = ReportData(
      reportKey: 'daily_running',
      title: 'Daily Running — Summary · ₹500',
      fromDate: '2026-12-15',
      toDate: '2026-12-22',
      summaryCards: const <ReportSummaryCard>[
        ReportSummaryCard(label: 'Distance', value: '342.5 km'),
        ReportSummaryCard(label: 'Trips', value: '12'),
      ],
      rows: const <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 1,
          'report_date': '2026-12-21',
          'vehicle_label': 'PB-10HV-7118',
          'trip_count': 4,
          'total_distance_km': 125.4,
        },
        <String, dynamic>{
          'id': 2,
          'report_date': '2026-12-22',
          'vehicle_label': 'PB-10EH-6222 · Bus',
          'trip_count': 8,
          'total_distance_km': 217.1,
        },
      ],
    );

    final bytes = await ReportPdfBuilder.build(report);
    expect(bytes.length, greaterThan(500));
    // Standard PDF magic header "%PDF-"
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('DocumentItemModel expiry helpers classify expired and 30-day due docs', () {
    final now = DateTime.now();
    String fmt(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';

    final expired = DocumentItemModel(
      id: 1,
      title: 'Insurance',
      expiryDate: fmt(now.subtract(const Duration(days: 2))),
    );
    expect(expired.isExpired, isTrue);
    expect(expired.isExpiringSoon, isFalse);
    expect(expired.needsAttention, isTrue);

    final dueSoon = DocumentItemModel(
      id: 2,
      title: 'PUC',
      expiryDate: fmt(now.add(const Duration(days: 10))),
    );
    expect(dueSoon.isExpired, isFalse);
    expect(dueSoon.isExpiringSoon, isTrue);
    expect(dueSoon.needsAttention, isTrue);

    final healthy = DocumentItemModel(
      id: 3,
      title: 'Permit',
      expiryDate: fmt(now.add(const Duration(days: 90))),
    );
    expect(healthy.needsAttention, isFalse);
  });
}
