import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/cubits/settings_cubit/settings_cubit.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/route_stop_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/single_track_repository.dart';
import 'package:fleet_monitor/services/local_notification.dart';
import 'package:fleet_monitor/services/voice_announcer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:lucide_icons/lucide_icons.dart';

/// Allowed per-phone alert lead distances (metres). `0` tells the tracking
/// server to use its default `GPS_STOP_ALERT_NOTIFY_M` (600 m).
const List<int> kLeadMetresOptions = <int>[0, 500, 1000, 2000];

String formatLeadDistanceLabel(int leadMetres, AppStrings strings) {
  switch (leadMetres) {
    case 500:
      return '500 m';
    case 1000:
      return '1 km';
    case 2000:
      return '2 km';
    default:
      return strings.t('lead_default_600m');
  }
}

String formatDistanceCompact(double metres) {
  if (metres < 1000) {
    return '${metres.round()} m';
  }
  return '${(metres / 1000).toStringAsFixed(1)} km';
}

/// Floating pill showing Morning/Afternoon shift + live "Stops Away" +
/// nearest stop name. Purely read-only and non-intrusive.
class RouteProgressPill extends StatelessWidget {
  const RouteProgressPill({
    super.key,
    required this.progress,
    this.gateStatus,
    this.compact = false,
  });

  final RouteProgress progress;
  final SchoolGateStatus? gateStatus;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final isMorning = progress.isMorning;
    final shiftColor = isMorning ? const Color(0xFFD97706) : AppTheme.primaryBlue;
    final shiftBg = isMorning
        ? const Color(0xFFFEF3C7)
        : AppTheme.primaryBlue.withValues(alpha: 0.12);

    String gateLabel = '';
    Color gateColor = AppTheme.primaryGreen;
    if (gateStatus != null && gateStatus!.hasBadge) {
      switch (gateStatus!.state) {
        case SchoolGateState.atSchool:
          gateLabel = strings.t('at_school_badge');
          gateColor = const Color(0xFF059669);
          break;
        case SchoolGateState.afternoonTrip:
          gateLabel = strings.t('afternoon_trip_badge');
          gateColor = AppTheme.primaryBlue;
          break;
        case SchoolGateState.morningTrip:
          gateLabel = strings.t('morning_trip_badge');
          gateColor = const Color(0xFFD97706);
          break;
        case SchoolGateState.none:
          break;
      }
    }

    String statusText = '';
    if (progress.stopsAway != null) {
      final n = progress.stopsAway!;
      if (n == 0) {
        statusText = strings.t('bus_at_your_stop');
      } else if (n == 1) {
        statusText = strings.t('next_stop_yours');
      } else {
        statusText = strings.tf('stops_away_n', <String, String>{'n': '$n'});
      }
    } else if (progress.passedTarget) {
      statusText = strings.t('bus_passed_stop');
    } else if (progress.distanceToTargetM != null) {
      statusText = strings.tf(
        'distance_away',
        <String, String>{'dist': formatDistanceCompact(progress.distanceToTargetM!)},
      );
    }

    final nearLabel = progress.nearestStop != null
        ? (progress.atNearestStop
            ? strings.tf('at_stop_name', <String, String>{'name': progress.nearestStop!.displayName})
            : strings.tf('near_stop_name', <String, String>{'name': progress.nearestStop!.displayName}))
        : '';

    return Material(
      color: Theme.of(context).cardTheme.color ?? Colors.white,
      borderRadius: BorderRadius.circular(16),
      elevation: compact ? 4 : 0,
      shadowColor: Colors.black38,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 11 : 12,
          vertical: compact ? 8 : 9,
        ),
        decoration: compact
            ? null
            : BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
              ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: shiftBg,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        isMorning ? LucideIcons.sunrise : LucideIcons.sunset,
                        size: 11,
                        color: shiftColor,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isMorning
                            ? strings.t('morning_pickup')
                            : strings.t('afternoon_drop'),
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: shiftColor,
                        ),
                      ),
                    ],
                  ),
                ),
                if (gateLabel.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: gateColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      gateLabel,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: gateColor,
                      ),
                    ),
                  ),
                if (statusText.isNotEmpty)
                  Text(
                    statusText,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: progress.stopsAway == 0 || progress.stopsAway == 1
                          ? AppTheme.primaryGreen
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
              ],
            ),
            if (nearLabel.isNotEmpty) ...<Widget>[
              const SizedBox(height: 3),
              Text(
                nearLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class BusDelayAlertBanner extends StatelessWidget {
  const BusDelayAlertBanner({
    super.key,
    required this.delay,
    this.onClear,
    this.compact = false,
  });

  final BusDelayBanner delay;
  final VoidCallback? onClear;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final title = delay.delayMinutes > 0
        ? strings.tf('bus_delayed_title', {'min': '${delay.delayMinutes}'})
        : strings.t('bus_update_title');

    return Material(
      color: const Color(0xFFFFFBEB),
      borderRadius: BorderRadius.circular(compact ? 14 : 12),
      elevation: compact ? 4 : 0,
      shadowColor: Colors.black26,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 12,
          vertical: compact ? 9 : 10,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(compact ? 14 : 12),
          border: Border.all(color: const Color(0xFFF59E0B), width: 1.2),
        ),
        child: Row(
          children: <Widget>[
            const Icon(
              LucideIcons.alertTriangle,
              size: 18,
              color: Color(0xFFD97706),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          title,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF92400E),
                          ),
                        ),
                      ),
                      if (delay.timeLabel.isNotEmpty) ...<Widget>[
                        const SizedBox(width: 6),
                        Text(
                          delay.timeLabel,
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFFB45309),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (delay.reason.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        delay.reason,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF78350F),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (onClear != null)
              TextButton(
                onPressed: onClear,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                ),
                child: Text(
                  strings.t('clear_delay'),
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFFB45309),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Bottom sheet allowing the school / primary vehicle owner to broadcast or
/// clear a bus delay notice to all route parents.
Future<BusDelayBanner?> showBroadcastDelaySheet({
  required BuildContext context,
  required VehicleRecord vehicle,
  required SingleTrackRepository repository,
  BusDelayBanner? currentDelay,
}) async {
  var selectedMin = currentDelay != null && currentDelay.delayMinutes > 0
      ? currentDelay.delayMinutes
      : 15;
  final reasonController = TextEditingController(
    text: currentDelay?.reason ?? '',
  );
  var busy = false;
  var changed = false;
  BusDelayBanner? resultDelay = currentDelay;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) {
        final strings = AppStrings.of(sheetContext);

        Future<void> submit({required bool clear}) async {
          if (busy) return;
          setSheetState(() => busy = true);
          try {
            resultDelay = await repository.broadcastBusDelay(
              imei: vehicle.imei,
              delayMinutes: selectedMin,
              reason: reasonController.text.trim(),
              clear: clear,
            );
            changed = true;
            if (sheetContext.mounted) Navigator.of(sheetContext).pop();
          } catch (e) {
            if (!sheetContext.mounted) return;
            setSheetState(() => busy = false);
            ScaffoldMessenger.of(sheetContext).showSnackBar(
              SnackBar(
                content: Text(e.toString().replaceFirst('Exception: ', '')),
              ),
            );
          }
        }

        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              18,
              20,
              16 + MediaQuery.of(sheetContext).viewInsets.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  strings.t('broadcast_delay_title'),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final m in const <int>[10, 15, 20, 30, 45])
                      ChoiceChip(
                        label: Text('$m min'),
                        selected: selectedMin == m,
                        onSelected: (_) =>
                            setSheetState(() => selectedMin = m),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  maxLength: 160,
                  decoration: InputDecoration(
                    hintText: strings.t('delay_reason_hint'),
                    counterText: '',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: <Widget>[
                    if (currentDelay != null) ...<Widget>[
                      Expanded(
                        child: OutlinedButton(
                          onPressed: busy ? null : () => submit(clear: true),
                          child: Text(strings.t('clear_delay')),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      flex: 2,
                      child: ElevatedButton.icon(
                        icon: busy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(LucideIcons.megaphone, size: 17),
                        label: Text(strings.t('broadcast_delay')),
                        onPressed: busy ? null : () => submit(clear: false),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  reasonController.dispose();
  return changed ? resultDelay : currentDelay;
}

class MyStopSheetResult {
  const MyStopSheetResult({
    required this.saved,
    required this.stopId,
    required this.alertEnabled,
    required this.leadMetres,
    this.updatedStops,
    this.updatedSkips,
  });

  final bool saved;
  final int? stopId;
  final bool alertEnabled;
  final int leadMetres;
  final List<RouteStop>? updatedStops;
  final List<StopSkipRecord>? updatedSkips;
}

/// Shared bottom sheet for choosing a school stop OR dropping/moving a private
/// parent home pin, plus configuring alert toggle, lead distance, and Skip Stop Today.
Future<MyStopSheetResult?> showMyStopSheet({
  required BuildContext context,
  required VehicleRecord vehicle,
  required List<RouteStop> routeStops,
  required SingleTrackRepository repository,
  required int? currentStopId,
  required bool currentAlertEnabled,
  required int currentLeadMetres,
  List<StopSkipRecord> currentSkips = const <StopSkipRecord>[],
  Map<int, int> skipCountByStop = const <int, int>{},
}) async {
  var stops = List<RouteStop>.from(routeStops);
  var skips = List<StopSkipRecord>.from(currentSkips);
  final shift = DateTime.now().hour < 12
      ? RouteShift.morning
      : RouteShift.afternoon;
  int? pickedId = currentStopId;
  bool alertOn = currentAlertEnabled;
  int leadMetres = kLeadMetresOptions.contains(currentLeadMetres)
      ? currentLeadMetres
      : 0;
  final initialSkip = skips.where((s) => s.stopId == currentStopId).firstOrNull;
  bool skipToday = initialSkip != null;
  String skipShift = initialSkip?.shift ?? 'all';
  final skipNoteController = TextEditingController(
    text: initialSkip?.note ?? '',
  );
  bool busyPin = false;
  var voiceOn = await VoiceAnnouncer.instance.isEnabled();
  if (!context.mounted) {
    skipNoteController.dispose();
    return null;
  }

  final result = await showModalBottomSheet<MyStopSheetResult>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) {
        final strings = AppStrings.of(sheetContext);
        final parentPin = stops.where((s) => s.isParentPin).firstOrNull;
        final schoolStops = RouteProgress.orderedSchoolStops(stops, shift);

        void syncSkipForStop(int? nextStopId) {
          final found = nextStopId == null
              ? null
              : skips.where((s) => s.stopId == nextStopId).firstOrNull;
          skipToday = found != null;
          skipShift = found?.shift ?? 'all';
          skipNoteController.text = found?.note ?? '';
        }

        Future<void> openPinPicker() async {
          final LatLng initialCenter;
          if (parentPin != null &&
              (parentPin.latitude != 0 || parentPin.longitude != 0)) {
            initialCenter = LatLng(parentPin.latitude, parentPin.longitude);
          } else if (vehicle.latitude != 0 || vehicle.longitude != 0) {
            initialCenter = LatLng(vehicle.latitude, vehicle.longitude);
          } else if (schoolStops.isNotEmpty) {
            initialCenter = LatLng(
              schoolStops.first.latitude,
              schoolStops.first.longitude,
            );
          } else {
            initialCenter = const LatLng(30.9010, 75.8573);
          }

          final picked = await Navigator.of(sheetContext).push<_PickedPinResult>(
            MaterialPageRoute<_PickedPinResult>(
              builder: (_) => ParentPinMapPicker(
                initialCenter: initialCenter,
                initialName: parentPin?.name ?? 'My Home',
                vehicle: vehicle,
                schoolStops: schoolStops,
              ),
            ),
          );
          if (picked == null || !sheetContext.mounted) return;

          setSheetState(() => busyPin = true);
          try {
            final savedPin = await repository.saveParentPin(
              imei: vehicle.imei,
              latitude: picked.point.latitude,
              longitude: picked.point.longitude,
              name: picked.name,
            );
            if (!sheetContext.mounted) return;
            setSheetState(() {
              stops = <RouteStop>[
                ...stops.where((s) => !s.isParentPin),
                savedPin,
              ];
              pickedId = savedPin.id;
              alertOn = true;
              busyPin = false;
            });
          } catch (e) {
            if (!sheetContext.mounted) return;
            setSheetState(() => busyPin = false);
            ScaffoldMessenger.of(sheetContext).showSnackBar(
              SnackBar(
                content: Text(
                  e.toString().replaceFirst('Exception: ', ''),
                ),
              ),
            );
          }
        }

        Future<void> removeParentPin() async {
          if (parentPin == null) return;
          setSheetState(() => busyPin = true);
          try {
            await repository.deleteParentPin(imei: vehicle.imei);
            if (!sheetContext.mounted) return;
            setSheetState(() {
              stops = stops.where((s) => !s.isParentPin).toList();
              if (pickedId == parentPin.id) {
                pickedId = null;
                alertOn = false;
              }
              busyPin = false;
            });
          } catch (e) {
            if (!sheetContext.mounted) return;
            setSheetState(() => busyPin = false);
            ScaffoldMessenger.of(sheetContext).showSnackBar(
              SnackBar(
                content: Text(
                  e.toString().replaceFirst('Exception: ', ''),
                ),
              ),
            );
          }
        }

        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              18,
              20,
              16 + MediaQuery.of(sheetContext).viewInsets.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        strings.t('choose_your_stop'),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: shift == RouteShift.morning
                            ? const Color(0xFFFEF3C7)
                            : AppTheme.primaryBlue.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        shift == RouteShift.morning
                            ? strings.t('morning_pickup')
                            : strings.t('afternoon_drop'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: shift == RouteShift.morning
                              ? const Color(0xFFD97706)
                              : AppTheme.primaryBlue,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  strings.t('saved_on_this_phone_only'),
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
                const SizedBox(height: 12),

                // ── Private Parent Home Pin card ─────────────────────────
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryGreen.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppTheme.primaryGreen.withValues(alpha: 0.28),
                    ),
                  ),
                  child: parentPin == null
                      ? InkWell(
                          onTap: busyPin ? null : openPinPicker,
                          borderRadius: BorderRadius.circular(10),
                          child: Row(
                            children: <Widget>[
                              const Icon(
                                LucideIcons.mapPin,
                                color: AppTheme.primaryGreen,
                                size: 20,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      strings.t('drop_home_pin'),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                    Text(
                                      strings.t('drop_home_pin_subtitle'),
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: Colors.grey.shade700,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (busyPin)
                                const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              else
                                const Icon(
                                  LucideIcons.plusCircle,
                                  color: AppTheme.primaryGreen,
                                  size: 20,
                                ),
                            ],
                          ),
                        )
                      : Row(
                          children: <Widget>[
                            Expanded(
                              child: RadioListTile<int?>(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                value: parentPin.id,
                                groupValue: pickedId,
                                title: Text(
                                  '${parentPin.displayName} (${strings.t('private_pin_tag')})',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13.5,
                                  ),
                                ),
                                subtitle: Text(
                                  '${parentPin.latitude.toStringAsFixed(4)}, ${parentPin.longitude.toStringAsFixed(4)}',
                                  style: const TextStyle(fontSize: 11),
                                ),
                                onChanged: (v) =>
                                    setSheetState(() => pickedId = v),
                              ),
                            ),
                            IconButton(
                              tooltip: strings.t('move_pin'),
                              icon: const Icon(LucideIcons.locateFixed, size: 18),
                              onPressed: busyPin ? null : openPinPicker,
                            ),
                            IconButton(
                              tooltip: strings.t('remove_pin'),
                              icon: const Icon(
                                LucideIcons.trash2,
                                size: 18,
                                color: Colors.redAccent,
                              ),
                              onPressed: busyPin ? null : removeParentPin,
                            ),
                          ],
                        ),
                ),

                const SizedBox(height: 8),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: <Widget>[
                      RadioListTile<int?>(
                        dense: true,
                        value: null,
                        groupValue: pickedId,
                        title: Text(strings.t('no_stop_hide_eta')),
                        onChanged: (v) => setSheetState(() {
                          pickedId = null;
                          alertOn = false;
                        }),
                      ),
                      ...schoolStops.map(
                        (s) {
                          final skipCnt = skipCountByStop[s.id] ?? 0;
                          return RadioListTile<int?>(
                            dense: true,
                            value: s.id,
                            groupValue: pickedId,
                            title: Text(s.displayName),
                            subtitle: skipCnt > 0
                                ? Text(
                                    strings.tf('skipped_count_n', {'n': '$skipCnt'}),
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFFD97706),
                                    ),
                                  )
                                : null,
                            onChanged: (v) => setSheetState(() {
                              pickedId = v;
                              syncSkipForStop(v);
                            }),
                          );
                        },
                      ),
                    ],
                  ),
                ),

                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: alertOn && pickedId != null,
                  onChanged: pickedId == null
                      ? null
                      : (v) => setSheetState(() => alertOn = v),
                  title: Text(
                    strings.t('notify_bus_near'),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    strings.t('only_this_phone_alert'),
                    style: const TextStyle(fontSize: 11),
                  ),
                ),

                if (alertOn && pickedId != null) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    strings.t('alert_distance_label'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.grey.shade700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final opt in kLeadMetresOptions)
                        ChoiceChip(
                          label: Text(formatLeadDistanceLabel(opt, strings)),
                          selected: leadMetres == opt,
                          onSelected: (_) =>
                              setSheetState(() => leadMetres = opt),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                ],

                // Custom Stop Arrival Voice toggle + language quick-pick
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: voiceOn,
                  onChanged: (v) async {
                    setSheetState(() => voiceOn = v);
                    await VoiceAnnouncer.instance.setEnabled(v);
                    await CustomNotificationSoundService.syncVoicePref();
                  },
                  title: Text(
                    strings.t('voice_stop_alerts_title'),
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    strings.t('voice_stop_alerts_sub'),
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
                if (voiceOn)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Wrap(
                      spacing: 8,
                      children: <Widget>[
                        for (final lang in const <List<String>>[
                          <String>['en', 'English'],
                          <String>['pa', 'ਪੰਜਾਬੀ'],
                          <String>['hi', 'हिन्दी'],
                        ])
                          ChoiceChip(
                            label: Text(lang[1]),
                            selected: strings.locale.languageCode == lang[0],
                            onSelected: (_) async {
                              try {
                                await sheetContext
                                    .read<SettingsCubit>()
                                    .setLocale(Locale(lang[0]));
                                if (sheetContext.mounted) setSheetState(() {});
                              } catch (_) {}
                            },
                          ),
                      ],
                    ),
                  ),

                if (pickedId != null) ...<Widget>[
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: skipToday,
                    onChanged: (v) => setSheetState(() => skipToday = v),
                    title: Text(
                      strings.t('skip_stop_today'),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: Text(
                      strings.t('skip_stop_subtitle'),
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                  if (skipToday) ...<Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final sh in const <String>['morning', 'afternoon', 'all'])
                          ChoiceChip(
                            label: Text(
                              sh == 'morning'
                                  ? strings.t('skip_shift_morning')
                                  : (sh == 'afternoon'
                                      ? strings.t('skip_shift_afternoon')
                                      : strings.t('skip_shift_all')),
                            ),
                            selected: skipShift == sh,
                            onSelected: (_) =>
                                setSheetState(() => skipShift = sh),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: skipNoteController,
                      maxLength: 80,
                      decoration: InputDecoration(
                        hintText: strings.t('skip_note_hint'),
                        counterText: '',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],

                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: busyPin
                        ? null
                        : () async {
                            final chosen = pickedId;
                            if (chosen != null) {
                              final existingSkip = skips
                                  .where((s) => s.stopId == chosen)
                                  .firstOrNull;
                              final wantsSkipChange = skipToday
                                  ? (existingSkip == null ||
                                      existingSkip.shift != skipShift ||
                                      existingSkip.note !=
                                          skipNoteController.text.trim())
                                  : existingSkip != null;
                              if (wantsSkipChange) {
                                setSheetState(() => busyPin = true);
                                try {
                                  skips = await repository.skipStopToday(
                                    imei: vehicle.imei,
                                    stopId: chosen,
                                    skip: skipToday,
                                    shift: skipShift,
                                    note: skipNoteController.text.trim(),
                                  );
                                } catch (e) {
                                  if (sheetContext.mounted) {
                                    setSheetState(() => busyPin = false);
                                    ScaffoldMessenger.of(sheetContext)
                                        .showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          e
                                              .toString()
                                              .replaceFirst('Exception: ', ''),
                                        ),
                                      ),
                                    );
                                  }
                                  return;
                                }
                              }
                            }
                            if (!sheetContext.mounted) return;
                            Navigator.of(sheetContext).pop(
                              MyStopSheetResult(
                                saved: true,
                                stopId: pickedId,
                                alertEnabled: pickedId != null && alertOn,
                                leadMetres: leadMetres,
                                updatedStops: stops,
                                updatedSkips: skips,
                              ),
                            );
                          },
                    child: Text(strings.t('save')),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  skipNoteController.dispose();
  // If the user dropped/removed a pin and then dismissed the sheet via back
  // tap, callers still want the updated stop list reflected.
  if (result == null && stops.length != routeStops.length) {
    return MyStopSheetResult(
      saved: false,
      stopId: currentStopId,
      alertEnabled: currentAlertEnabled,
      leadMetres: currentLeadMetres,
      updatedStops: stops,
      updatedSkips: skips,
    );
  }
  return result;
}

class _PickedPinResult {
  const _PickedPinResult(this.point, this.name);
  final LatLng point;
  final String name;
}

/// Interactive map picker where the parent pans/zooms the map under a fixed
/// center pin to mark their exact pickup/home spot.
class ParentPinMapPicker extends StatefulWidget {
  const ParentPinMapPicker({
    super.key,
    required this.initialCenter,
    required this.initialName,
    required this.vehicle,
    required this.schoolStops,
  });

  final LatLng initialCenter;
  final String initialName;
  final VehicleRecord vehicle;
  final List<RouteStop> schoolStops;

  @override
  State<ParentPinMapPicker> createState() => _ParentPinMapPickerState();
}

class _ParentPinMapPickerState extends State<ParentPinMapPicker> {
  final MapController _mapController = MapController();
  late final TextEditingController _nameController;
  late LatLng _center;
  bool _locating = false;

  Future<void> _jumpToPhoneLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(AppStrings.of(context).t('gps_disabled_hint'))),
          );
        }
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(AppStrings.of(context).t('gps_denied_hint'))),
          );
        }
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      if (!mounted) return;
      final pt = LatLng(pos.latitude, pos.longitude);
      setState(() => _center = pt);
      _mapController.move(pt, 16.5);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.of(context).t('gps_disabled_hint'))),
        );
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _center = widget.initialCenter;
    _nameController = TextEditingController(
      text: widget.initialName.trim().isEmpty
          ? 'My Home'
          : widget.initialName.trim(),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final hasBus =
        widget.vehicle.latitude != 0 || widget.vehicle.longitude != 0;

    return Scaffold(
      appBar: AppBar(
        title: Text(strings.t('drop_home_pin')),
        actions: <Widget>[
          IconButton(
            tooltip: strings.t('use_current_location'),
            icon: _locating
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.locateFixed),
            onPressed: _locating ? null : _jumpToPhoneLocation,
          ),
          if (hasBus)
            IconButton(
              tooltip: strings.t('jump_to_bus'),
              icon: const Icon(LucideIcons.bus),
              onPressed: () {
                final bus = LatLng(
                  widget.vehicle.latitude,
                  widget.vehicle.longitude,
                );
                setState(() => _center = bus);
                _mapController.move(bus, 16);
              },
            ),
        ],
      ),
      body: Column(
        children: <Widget>[
          Expanded(
            child: Stack(
              children: <Widget>[
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: _center,
                    initialZoom: 16,
                    onPositionChanged: (camera, hasGesture) {
                      setState(() => _center = camera.center);
                    },
                  ),
                  children: <Widget>[
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.vahanconnect.fleet_monitor',
                    ),
                    MarkerLayer(
                      markers: <Marker>[
                        for (final s in widget.schoolStops)
                          Marker(
                            point: LatLng(s.latitude, s.longitude),
                            width: 24,
                            height: 24,
                            child: Tooltip(
                              message: s.displayName,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: AppTheme.primaryBlue,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 2,
                                  ),
                                ),
                                child: const Icon(
                                  LucideIcons.mapPin,
                                  size: 12,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        if (hasBus)
                          Marker(
                            point: LatLng(
                              widget.vehicle.latitude,
                              widget.vehicle.longitude,
                            ),
                            width: 30,
                            height: 30,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.amber.shade700,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2,
                                ),
                              ),
                              child: const Icon(
                                LucideIcons.bus,
                                size: 15,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                // Fixed crosshair pin at the center of the map.
                const IgnorePointer(
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.only(bottom: 34),
                      child: Icon(
                        Icons.location_pin,
                        size: 46,
                        color: AppTheme.primaryGreen,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 14,
                  right: 14,
                  top: 12,
                  child: Material(
                    color: Theme.of(context).cardColor.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(12),
                    elevation: 2,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Text(
                        strings.t('move_map_to_pin'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              color: Theme.of(context).cardColor,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  TextField(
                    controller: _nameController,
                    maxLength: 60,
                    decoration: InputDecoration(
                      labelText: strings.t('pin_name_label'),
                      counterText: '',
                      prefixIcon: const Icon(LucideIcons.home, size: 18),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      icon: const Icon(LucideIcons.check, size: 18),
                      label: Text(strings.t('save_home_pin')),
                      onPressed: () {
                        Navigator.of(context).pop(
                          _PickedPinResult(
                            _center,
                            _nameController.text.trim().isEmpty
                                ? 'My Home'
                                : _nameController.text.trim(),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
