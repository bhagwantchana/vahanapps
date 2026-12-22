import 'package:fleet_monitor/models/alert_model.dart';
import 'package:fleet_monitor/models/document_item_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';

enum AiInsightKind {
  idleWaste,
  securityRisk,
  weakGps,
  overspeedRisk,
  expiryDue,
}

class FleetAiInsight {
  const FleetAiInsight({
    required this.kind,
    required this.title,
    required this.detail,
    this.vehicle,
    this.severityScore = 1,
  });

  final AiInsightKind kind;
  final String title;
  final String detail;
  final VehicleRecord? vehicle;
  final int severityScore;
}

class FleetAiBriefing {
  const FleetAiBriefing({
    required this.healthScore,
    required this.movingCount,
    required this.idleCount,
    required this.stoppedCount,
    required this.offlineCount,
    required this.totalTodayKm,
    required this.topKmVehicle,
    required this.peakSpeedVehicle,
    required this.insights,
  });

  final int healthScore;
  final int movingCount;
  final int idleCount;
  final int stoppedCount;
  final int offlineCount;
  final double totalTodayKm;
  final VehicleRecord? topKmVehicle;
  final VehicleRecord? peakSpeedVehicle;
  final List<FleetAiInsight> insights;
}

class AiActionLink {
  const AiActionLink({
    required this.label,
    required this.actionType,
    this.vehicle,
  });

  final String label;
  final String actionType; // 'track' | 'replay' | 'recharge' | 'documents'
  final VehicleRecord? vehicle;
}

class AiChatReply {
  const AiChatReply({
    required this.answer,
    this.actions = const <AiActionLink>[],
  });

  final String answer;
  final List<AiActionLink> actions;
}

/// 100% Free On-Device AI & Fleet Anomaly Engine (zero external API keys,
/// works online & offline on cached fleet telemetry, alerts, and documents).
class FleetAiEngine {
  const FleetAiEngine._();

  static FleetAiBriefing analyze({
    required List<VehicleRecord> vehicles,
    required List<AlertItem> alerts,
    required List<DocumentItemModel> documents,
  }) {
    var moving = 0;
    var idle = 0;
    var stopped = 0;
    var offline = 0;
    var totalKm = 0.0;
    VehicleRecord? topKm;
    VehicleRecord? peakSpeed;
    final insights = <FleetAiInsight>[];
    var penalty = 0;

    for (final v in vehicles) {
      totalKm += v.todayKm;
      if (topKm == null || v.todayKm > topKm.todayKm) {
        topKm = v;
      }
      if (peakSpeed == null || v.lastSpeed > peakSpeed.lastSpeed) {
        peakSpeed = v;
      }

      switch (v.statusKey) {
        case 'moving':
          moving++;
          break;
        case 'idle':
          idle++;
          insights.add(
            FleetAiInsight(
              kind: AiInsightKind.idleWaste,
              title: '${v.displayName} is idling right now',
              detail:
                  'Engine is ON at 0 km/h — unnecessary fuel burn (~0.8-1.2 L/hr).',
              vehicle: v,
              severityScore: 2,
            ),
          );
          penalty += 3;
          break;
        case 'offline':
          offline++;
          insights.add(
            FleetAiInsight(
              kind: AiInsightKind.securityRisk,
              title: '${v.displayName} offline (${v.lastUpdateLabel})',
              detail:
                  'No packet for 2h+. Check power wiring, fuse, or SIM recharge.',
              vehicle: v,
              severityScore: 3,
            ),
          );
          penalty += 5;
          break;
        default:
          stopped++;
      }

      if (v.battery > 0 && v.battery < 20) {
        insights.add(
          FleetAiInsight(
            kind: AiInsightKind.securityRisk,
            title: '${v.displayName} low backup battery (${v.battery}%)',
            detail:
                'Device internal battery is low — external power cut may turn off tracking.',
            vehicle: v,
            severityScore: 3,
          ),
        );
        penalty += 4;
      }

      if (v.overspeedLimit > 0 && v.speed > v.overspeedLimit && v.isMoving) {
        insights.add(
          FleetAiInsight(
            kind: AiInsightKind.overspeedRisk,
            title:
                '${v.displayName} overspeeding (${v.speed.round()} km/h)',
            detail: 'Exceeding configured limit of ${v.overspeedLimit} km/h.',
            vehicle: v,
            severityScore: 3,
          ),
        );
        penalty += 5;
      }

      if (v.isWeakGps && v.statusKey != 'offline') {
        insights.add(
          FleetAiInsight(
            kind: AiInsightKind.weakGps,
            title: '${v.displayName} weak GPS satellites (${v.satellites})',
            detail:
                'Parked under roof/basement or metallic tint causing GPS drift.',
            vehicle: v,
            severityScore: 1,
          ),
        );
      }

      if (v.showExpiryBadge) {
        insights.add(
          FleetAiInsight(
            kind: AiInsightKind.expiryDue,
            title: '${v.displayName} plan ${v.expiryBadgeLabel}',
            detail: 'Expiry: ${v.expiryDate}. Tap to recharge in app.',
            vehicle: v,
            severityScore: v.isExpired ? 3 : 2,
          ),
        );
        penalty += v.isExpired ? 5 : 2;
      }
    }

    final dueDocs = documents.where((d) => d.needsAttention).length;
    if (dueDocs > 0) {
      insights.add(
        FleetAiInsight(
          kind: AiInsightKind.expiryDue,
          title: '$dueDocs vehicle document(s) expired or due within 30 days',
          detail: 'Insurance / PUC / Permit / Fitness need renewal.',
          severityScore: 2,
        ),
      );
      penalty += 3;
    }

    final overspeedAlerts =
        alerts.where((a) => a.alertType == 'overspeed').length;
    if (overspeedAlerts >= 3) {
      insights.add(
        FleetAiInsight(
          kind: AiInsightKind.overspeedRisk,
          title: '$overspeedAlerts recent overspeed events detected',
          detail:
              'High-speed pattern noticed in recent trips; coach drivers or lower alert threshold.',
          severityScore: 2,
        ),
      );
      penalty += 4;
    }

    insights.sort((a, b) => b.severityScore.compareTo(a.severityScore));
    final score = (100 - penalty).clamp(25, 100);

    return FleetAiBriefing(
      healthScore: score,
      movingCount: moving,
      idleCount: idle,
      stoppedCount: stopped,
      offlineCount: offline,
      totalTodayKm: totalKm,
      topKmVehicle: topKm,
      peakSpeedVehicle: peakSpeed,
      insights: insights,
    );
  }

  static AiChatReply answerQuery({
    required String query,
    required List<VehicleRecord> vehicles,
    required List<AlertItem> alerts,
    required List<DocumentItemModel> documents,
  }) {
    final q = query.trim().toLowerCase();
    final briefing = analyze(
      vehicles: vehicles,
      alerts: alerts,
      documents: documents,
    );

    if (vehicles.isEmpty) {
      return const AiChatReply(
        answer:
            'No vehicles are loaded right now. Pull to refresh or check your internet connection.',
      );
    }

    // 1. Check if the user mentioned a specific vehicle registration or name.
    final normalizedQuery = q.replaceAll(RegExp(r'[^a-z0-9]'), '');
    VehicleRecord? matchedVehicle;
    if (normalizedQuery.length >= 3) {
      for (final v in vehicles) {
        final reg =
            v.registrationNumber.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        final name = v.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        if ((reg.isNotEmpty &&
                (normalizedQuery.contains(reg) ||
                    (reg.length >= 4 &&
                        normalizedQuery.contains(reg.substring(reg.length - 4))))) ||
            (name.length >= 3 && normalizedQuery.contains(name))) {
          matchedVehicle = v;
          break;
        }
      }
    }

    if (matchedVehicle != null) {
      final addr = matchedVehicle.cachedAddress.isNotEmpty
          ? matchedVehicle.cachedAddress
          : '${matchedVehicle.latitude.toStringAsFixed(4)}, ${matchedVehicle.longitude.toStringAsFixed(4)}';
      return AiChatReply(
        answer:
            '${matchedVehicle.displayName} · ${matchedVehicle.statusLabel}\n'
            '• Current Speed: ${matchedVehicle.speed.round()} km/h (Engine ${matchedVehicle.engineOn ? "ON" : "OFF"})\n'
            '• Distance Today: ${matchedVehicle.todayKm.toStringAsFixed(1)} km\n'
            '• Location: $addr\n'
            '• Last Sync: ${matchedVehicle.lastUpdateLabel}',
        actions: <AiActionLink>[
          AiActionLink(
            label: 'Track Live',
            actionType: 'track',
            vehicle: matchedVehicle,
          ),
          AiActionLink(
            label: 'Today Path',
            actionType: 'replay',
            vehicle: matchedVehicle,
          ),
          if (matchedVehicle.showExpiryBadge)
            AiActionLink(
              label: 'Recharge Plan',
              actionType: 'recharge',
              vehicle: matchedVehicle,
            ),
        ],
      );
    }

    // 2. Expiry / Recharge / Documents
    if (_matchesAny(q, const <String>[
      'expir',
      'recharge',
      'renew',
      'plan',
      'insur',
      'doc',
      'puc',
      'permit',
    ])) {
      final dueVehicles =
          vehicles.where((v) => v.showExpiryBadge).toList(growable: false);
      final dueDocs =
          documents.where((d) => d.needsAttention).toList(growable: false);
      if (dueVehicles.isEmpty && dueDocs.isEmpty) {
        return const AiChatReply(
          answer:
              'Good news! All vehicle plans and uploaded documents look active right now.',
        );
      }
      final buf = StringBuffer();
      if (dueVehicles.isNotEmpty) {
        buf.writeln('Plans needing recharge (${dueVehicles.length}):');
        for (final v in dueVehicles.take(4)) {
          buf.writeln('• ${v.displayName}: ${v.expiryBadgeLabel} (${v.expiryDate})');
        }
      }
      if (dueDocs.isNotEmpty) {
        buf.writeln('Documents due/expired (${dueDocs.length}):');
        for (final d in dueDocs.take(4)) {
          buf.writeln('• ${d.title.isNotEmpty ? d.title : d.categoryKey}: ${d.expiryDate}');
        }
      }
      return AiChatReply(
        answer: buf.toString().trim(),
        actions: <AiActionLink>[
          if (dueVehicles.isNotEmpty)
            AiActionLink(
              label: 'Recharge in App',
              actionType: 'recharge',
              vehicle: dueVehicles.first,
            ),
          if (dueDocs.isNotEmpty)
            const AiActionLink(
              label: 'Open Documents',
              actionType: 'documents',
            ),
        ],
      );
    }

    // 3. Distance / Top Vehicle / Today Km
    if (_matchesAny(q, const <String>[
      'km',
      'dist',
      'chali',
      'chal',
      'run',
      'top',
      'most',
      'zyada',
      'sab',
      'mileage',
    ])) {
      final sorted = List<VehicleRecord>.of(vehicles)
        ..sort((a, b) => b.todayKm.compareTo(a.todayKm));
      final buf = StringBuffer(
        'Today\'s Fleet Mileage · ${briefing.totalTodayKm.toStringAsFixed(1)} km\n',
      );
      for (final v in sorted.take(4)) {
        buf.writeln('• ${v.displayName}: ${v.todayKm.toStringAsFixed(1)} km');
      }
      return AiChatReply(
        answer: buf.toString().trim(),
        actions: <AiActionLink>[
          if (sorted.isNotEmpty)
            AiActionLink(
              label: 'Today Path (${sorted.first.displayName})',
              actionType: 'replay',
              vehicle: sorted.first,
            ),
        ],
      );
    }

    // 4. Safety / Alerts / Theft / Speed / Risk
    if (_matchesAny(q, const <String>[
      'safe',
      'alert',
      'speed',
      'risk',
      'theft',
      'tamper',
      'harsh',
      'accident',
      'chori',
    ])) {
      final speedAlerts =
          alerts.where((a) => a.alertType == 'overspeed').length;
      final tamperAlerts = alerts
          .where((a) => a.alertType == 'tampering' || a.alertType == 'power_cut')
          .length;
      final overspeedingNow = vehicles
          .where((v) => v.overspeedLimit > 0 && v.speed > v.overspeedLimit && v.isMoving)
          .toList();
      final buf = StringBuffer(
        'Safety & Compliance Audit · Score ${briefing.healthScore}/100\n'
        '• Active Overspeeding: ${overspeedingNow.length} vehicle(s)\n'
        '• Recent Overspeed Events: $speedAlerts\n'
        '• Power / Tamper Events: $tamperAlerts\n',
      );
      if (overspeedingNow.isNotEmpty) {
        buf.writeln('Active: ${overspeedingNow.first.displayName} @ ${overspeedingNow.first.speed.round()} km/h');
      } else if (alerts.isNotEmpty) {
        final label = alerts.first.message.isNotEmpty
            ? alerts.first.message
            : alerts.first.alertType;
        buf.writeln('Latest alert: $label (${alerts.first.createdAt})');
      }
      return AiChatReply(
        answer: buf.toString().trim(),
        actions: <AiActionLink>[
          if (overspeedingNow.isNotEmpty)
            AiActionLink(
              label: 'Track ${overspeedingNow.first.displayName}',
              actionType: 'track',
              vehicle: overspeedingNow.first,
            ),
        ],
      );
    }

    // 5. Battery / Idle / Fuel Waste / Offline / Faults
    if (_matchesAny(q, const <String>[
      'batt',
      'off',
      'health',
      'gps',
      'idle',
      'fuel',
      'diesel',
      'petrol',
      'waste',
      'fault',
      'khrab',
    ])) {
      final anomalyInsights = briefing.insights.take(5).toList(growable: false);
      if (anomalyInsights.isEmpty) {
        return const AiChatReply(
          answer:
              'All trackers look healthy: strong battery, live GPS signal, and zero idle fuel waste right now.',
        );
      }
      final buf = StringBuffer('Diagnostics & Efficiency Scan\n');
      for (final item in anomalyInsights) {
        buf.writeln('• ${item.title} — ${item.detail}');
      }
      final firstWithVeh = anomalyInsights.firstWhere(
        (i) => i.vehicle != null,
        orElse: () => anomalyInsights.first,
      );
      return AiChatReply(
        answer: buf.toString().trim(),
        actions: <AiActionLink>[
          if (firstWithVeh.vehicle != null)
            AiActionLink(
              label: 'Inspect ${firstWithVeh.vehicle!.displayName}',
              actionType: 'track',
              vehicle: firstWithVeh.vehicle,
            ),
        ],
      );
    }

    // 6. Default: Full Fleet Status Summary ("Where are my vehicles?")
    final buf = StringBuffer(
      'Live Fleet Briefing · ${vehicles.length} Vehicles\n'
      '• Active on Road: ${briefing.movingCount}  |  Idling: ${briefing.idleCount}  |  Parked: ${briefing.stoppedCount}\n'
      '• Offline (>2h): ${briefing.offlineCount}\n'
      '• Today\'s Total Distance: ${briefing.totalTodayKm.toStringAsFixed(1)} km\n',
    );
    if (briefing.insights.isNotEmpty) {
      buf.writeln('• Priority Insight: ${briefing.insights.first.title}');
    }
    return AiChatReply(
      answer: buf.toString().trim(),
      actions: <AiActionLink>[
        if (briefing.topKmVehicle != null)
          AiActionLink(
            label: 'Track ${briefing.topKmVehicle!.displayName}',
            actionType: 'track',
            vehicle: briefing.topKmVehicle,
          ),
      ],
    );
  }

  static bool _matchesAny(String haystack, List<String> needles) {
    for (final needle in needles) {
      if (haystack.contains(needle)) return true;
    }
    return false;
  }
}
