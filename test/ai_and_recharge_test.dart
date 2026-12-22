import 'package:fleet_monitor/models/alert_model.dart';
import 'package:fleet_monitor/models/document_item_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/recharge_repository.dart';
import 'package:fleet_monitor/services/fleet_ai_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('FleetAiEngine detects idle, low battery, expiry, and answers Punjabi/English queries', () {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final vehicles = <VehicleRecord>[
      VehicleRecord(
        id: 1,
        deviceId: 11,
        registrationNumber: 'PB-10HV-7118',
        name: 'Innova',
        speed: 48,
        todayKm: 84.5,
        acc: 1,
        battery: 90,
        overspeedLimit: 80,
        latitude: 30.901,
        longitude: 75.857,
        cachedAddress: 'Ferozepur Road, Ludhiana',
        tsEpochMs: nowMs,
      ),
      VehicleRecord(
        id: 2,
        deviceId: 22,
        registrationNumber: 'PB-10EH-6222',
        name: 'Bus 37',
        speed: 0,
        todayKm: 12.0,
        acc: 1,
        battery: 15,
        expiryDate: '2026-01-01',
        tsEpochMs: nowMs,
      ),
    ];

    final alerts = <AlertItem>[
      const AlertItem(id: 1, alertType: 'overspeed', message: 'Overspeed'),
    ];
    final docs = <DocumentItemModel>[
      const DocumentItemModel(id: 1, title: 'Insurance', expiryDate: '2025-01-01'),
    ];

    final briefing = FleetAiEngine.analyze(
      vehicles: vehicles,
      alerts: alerts,
      documents: docs,
    );
    expect(briefing.healthScore, lessThan(100));
    expect(briefing.totalTodayKm, closeTo(96.5, 0.01));
    expect(briefing.insights.any((i) => i.kind == AiInsightKind.securityRisk), isTrue);
    expect(briefing.insights.any((i) => i.kind == AiInsightKind.expiryDue), isTrue);

    final q1 = FleetAiEngine.answerQuery(
      query: 'PB-10HV-7118 kithhe hai?',
      vehicles: vehicles,
      alerts: alerts,
      documents: docs,
    );
    expect(q1.answer, contains('Ferozepur Road, Ludhiana'));
    expect(q1.actions.any((a) => a.actionType == 'track'), isTrue);

    final q2 = FleetAiEngine.answerQuery(
      query: 'ajj kinni km chali?',
      vehicles: vehicles,
      alerts: alerts,
      documents: docs,
    );
    expect(q2.answer, contains('96.5 km'));

    final q3 = FleetAiEngine.answerQuery(
      query: 'expire plan recharge',
      vehicles: vehicles,
      alerts: alerts,
      documents: docs,
    );
    expect(q3.answer, contains('PB-10EH-6222'));
    expect(q3.actions.any((a) => a.actionType == 'recharge'), isTrue);
  });

  test('RechargeRepository.buildUpiUri constructs standard UPI payment link', () {
    final uri = RechargeRepository.buildUpiUri(
      upiId: 'vahan@okicici',
      payeeName: 'VahanConnect',
      amountInr: 1200,
      transactionNote: '1Yr PB10HV7118',
    );
    expect(uri.scheme, 'upi');
    expect(uri.host, 'pay');
    expect(uri.queryParameters['pa'], 'vahan@okicici');
    expect(uri.queryParameters['am'], '1200.00');
    expect(uri.queryParameters['cu'], 'INR');
  });
}
