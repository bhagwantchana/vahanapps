import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/route_stop_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/single_track_repository.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

/// Which localisation key names this vehicle's KIND, from its free-text type
/// name ("School Bus", "Car", "Motor Cycle"...). Pure, so tests can pin it.
String vehicleTypeWordKey(String typeName) {
  final t = typeName.toLowerCase();
  if (t.contains('bus')) return 'veh_bus';
  if (t.contains('car') || t.contains('cab')) return 'veh_car';
  if (t.contains('bike') ||
      t.contains('cycle') ||
      t.contains('scoot') ||
      t.contains('activa')) {
    return 'veh_bike';
  }
  if (t.contains('truck') || t.contains('lorr')) return 'veh_truck';
  return 'veh_generic';
}

/// Visual vertical timeline drawer for today's trips & stop arrivals.
/// Shared by both `SingleVehicleTrack` (fleet + school) and `StudentMapScreen`.
Future<void> showTodayJourneyDrawer({
  required BuildContext context,
  required VehicleRecord vehicle,
  required List<TimelineEvent> events,
  String? highlightStopName,
  Future<List<TimelineEvent>> Function()? onRefresh,
  Future<StopVisitReport> Function()? onLoadStopVisits,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _TodayJourneySheet(
      vehicle: vehicle,
      initialEvents: events,
      highlightStopName: highlightStopName,
      onRefresh: onRefresh,
      onLoadStopVisits: onLoadStopVisits,
    ),
  );
}

class _TodayJourneySheet extends StatefulWidget {
  const _TodayJourneySheet({
    required this.vehicle,
    required this.initialEvents,
    this.highlightStopName,
    this.onRefresh,
    this.onLoadStopVisits,
  });

  final VehicleRecord vehicle;
  final List<TimelineEvent> initialEvents;
  final String? highlightStopName;
  final Future<List<TimelineEvent>> Function()? onRefresh;
  final Future<StopVisitReport> Function()? onLoadStopVisits;

  @override
  State<_TodayJourneySheet> createState() => _TodayJourneySheetState();
}

class _TodayJourneySheetState extends State<_TodayJourneySheet> {
  late List<TimelineEvent> _events;
  bool _refreshing = false;
  int _tab = 0; // 0 = Timeline, 1 = Stop Visits report
  StopVisitReport? _visitReport;
  bool _loadingVisits = false;

  @override
  void initState() {
    super.initState();
    _events = List<TimelineEvent>.from(widget.initialEvents);
  }

  Future<void> _loadVisits({bool force = false}) async {
    if (widget.onLoadStopVisits == null) return;
    if (!force && _visitReport != null) return;
    setState(() => _loadingVisits = true);
    try {
      final rep = await widget.onLoadStopVisits!();
      if (!mounted) return;
      setState(() {
        _visitReport = rep;
        _loadingVisits = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingVisits = false);
    }
  }

  Future<void> _refresh() async {
    if (_tab == 1) {
      await _loadVisits(force: true);
      return;
    }
    if (widget.onRefresh == null || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      final fresh = await widget.onRefresh!();
      if (!mounted) return;
      setState(() {
        _events = fresh;
        _refreshing = false;
      });
    } catch (_) {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final typeKey = vehicleTypeWordKey(widget.vehicle.typeName);
    final isMoving = widget.vehicle.statusKey == 'moving';

    var trips = 0;
    var stopsHit = 0;
    var totalKm = 0.0;
    for (final e in _events) {
      if (e.type == 'trip_start') trips++;
      if (e.type == 'stop') stopsHit++;
      if (e.type == 'trip_end' && e.distanceKm != null) {
        totalKm += e.distanceKm!;
      }
    }

    String formatDwell(int sec) {
      if (sec < 60) return '${sec}s';
      final m = sec ~/ 60;
      final s = sec % 60;
      return s > 0 ? '${m}m ${s}s' : '${m}m';
    }

    String labelFor(TimelineEvent e) {
      switch (e.type) {
        case 'trip_start':
          return strings.tf('tl_left', {'veh': strings.t(typeKey)});
        case 'trip_end':
          return e.distanceKm != null
              ? strings.tf(
                  'tl_trip_end_km',
                  {'km': e.distanceKm!.toStringAsFixed(1)},
                )
              : strings.t('tl_trip_end');
        case 'brief_stop':
          return strings.tf('brief_stop_at', {
            'dur': formatDwell(e.dwellSeconds ?? 20),
            'place': e.stopName.isNotEmpty ? e.stopName : 'Stop',
          });
        case 'stop':
          return strings.tf('tl_reached', {'name': e.stopName});
        default:
          return e.type;
      }
    }

    Color colorFor(TimelineEvent e, bool isHighlight) {
      if (isHighlight) return AppTheme.primaryGreen;
      switch (e.type) {
        case 'trip_start':
          return AppTheme.primaryGreen;
        case 'trip_end':
          return const Color(0xFF6366F1);
        case 'brief_stop':
          return const Color(0xFFD97706);
        default:
          return AppTheme.primaryBlue;
      }
    }

    IconData iconFor(TimelineEvent e) {
      switch (e.type) {
        case 'trip_start':
          return Icons.play_arrow_rounded;
        case 'trip_end':
          return Icons.flag_rounded;
        case 'brief_stop':
          return Icons.pause_circle_filled_rounded;
        default:
          return Icons.location_on_rounded;
      }
    }

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.78,
      ),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(height: 10),
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
              child: Row(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.primaryBlue.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      LucideIcons.calendarClock,
                      size: 18,
                      color: AppTheme.primaryBlue,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Text(
                              strings.t('today_journey'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                              ),
                            ),
                            if (isMoving) ...<Widget>[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppTheme.primaryGreen
                                      .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: const BoxDecoration(
                                        color: AppTheme.primaryGreen,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      strings.t('live_now'),
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: AppTheme.primaryGreen,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.vehicle.displayName,
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  if (widget.onRefresh != null)
                    IconButton(
                      tooltip: strings.t('refresh'),
                      onPressed: _refreshing ? null : _refresh,
                      icon: _refreshing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(LucideIcons.refreshCw, size: 18),
                    ),
                ],
              ),
            ),

            // Summary chips
            if (_events.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    _summaryChip(
                      context,
                      LucideIcons.navigation,
                      strings.tf('journey_trips_n', {'n': '$trips'}),
                    ),
                    if (stopsHit > 0)
                      _summaryChip(
                        context,
                        LucideIcons.mapPin,
                        strings.tf('journey_stops_n', {'n': '$stopsHit'}),
                      ),
                    if (totalKm > 0 || widget.vehicle.todayKm > 0)
                      _summaryChip(
                        context,
                        LucideIcons.gauge,
                        '${(totalKm > 0 ? totalKm : widget.vehicle.todayKm).toStringAsFixed(1)} km',
                      ),
                  ],
                ),
              ),

            if (widget.onLoadStopVisits != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: ChoiceChip(
                        label: Center(child: Text(strings.t('timeline_tab'))),
                        selected: _tab == 0,
                        onSelected: (_) => setState(() => _tab = 0),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ChoiceChip(
                        label: Center(child: Text(strings.t('stop_visits_tab'))),
                        selected: _tab == 1,
                        onSelected: (_) {
                          setState(() => _tab = 1);
                          _loadVisits();
                        },
                      ),
                    ),
                  ],
                ),
              ),

            const Divider(height: 1),

            if (_tab == 1)
              _buildStopVisitsBody(context, strings)
            else if (_events.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 34, 24, 42),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      LucideIcons.clock3,
                      size: 36,
                      color: Colors.grey.shade400,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      strings.t('no_journey_today'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  itemCount: _events.length,
                  itemBuilder: (_, i) {
                    final e = _events[i];
                    final isLast = i == _events.length - 1;
                    final isMyStop = widget.highlightStopName != null &&
                        widget.highlightStopName!.trim().isNotEmpty &&
                        e.type == 'stop' &&
                        e.stopName.trim().toLowerCase() ==
                            widget.highlightStopName!.trim().toLowerCase();
                    final nodeColor = colorFor(e, isMyStop);

                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          // Vertical rail + node
                          SizedBox(
                            width: 30,
                            child: Column(
                              children: <Widget>[
                                Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: nodeColor.withValues(alpha: 0.14),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: nodeColor,
                                      width: isLast || isMyStop ? 2 : 1.5,
                                    ),
                                  ),
                                  child: Icon(
                                    iconFor(e),
                                    size: 13,
                                    color: nodeColor,
                                  ),
                                ),
                                if (!isLast)
                                  Expanded(
                                    child: Container(
                                      width: 2,
                                      margin: const EdgeInsets.symmetric(
                                        vertical: 3,
                                      ),
                                      color: Colors.grey.shade300,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(
                                bottom: isLast ? 2 : 16,
                                top: 2,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    e.time,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                      color: isLast
                                          ? nodeColor
                                          : Theme.of(context)
                                              .colorScheme
                                              .onSurface,
                                      fontFeatures: const <FontFeature>[
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          labelFor(e),
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: isMyStop || isLast
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                          ),
                                        ),
                                        if (e.latitude != null && e.longitude != null)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 3),
                                            child: GestureDetector(
                                              onTap: () async {
                                                final uri = Uri.parse(
                                                  'https://www.google.com/maps?q=${e.latitude},${e.longitude}',
                                                );
                                                await launchUrl(
                                                  uri,
                                                  mode: LaunchMode
                                                      .externalApplication,
                                                );
                                              },
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: <Widget>[
                                                  const Icon(
                                                    LucideIcons.mapPin,
                                                    size: 11,
                                                    color: AppTheme.primaryBlue,
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    'View pin on map',
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color:
                                                          AppTheme.primaryBlue,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        if (isMyStop)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 2),
                                            child: Text(
                                              strings.t('your_stop_badge'),
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w700,
                                                color: AppTheme.primaryGreen,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStopVisitsBody(BuildContext context, AppStrings strings) {
    if (_loadingVisits) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 42),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
      );
    }
    final stops = _visitReport?.stops ?? const <StopVisitEntry>[];
    if (stops.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 34, 24, 42),
        child: Text(
          strings.t('no_stops_defined'),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: Colors.grey.shade600,
          ),
        ),
      );
    }

    Color badgeColor(String st) {
      switch (st) {
        case 'stopped':
          return AppTheme.primaryGreen;
        case 'passed':
          return Colors.orange.shade700;
        case 'skipped':
          return AppTheme.primaryBlue;
        default:
          return Colors.grey.shade600;
      }
    }

    String badgeText(String st) {
      switch (st) {
        case 'stopped':
          return strings.t('status_stopped_badge');
        case 'passed':
          return strings.t('status_passed_badge');
        case 'skipped':
          return strings.t('status_skipped_badge');
        default:
          return strings.t('status_pending_badge');
      }
    }

    return Flexible(
      child: ListView.separated(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        itemCount: stops.length,
        separatorBuilder: (_, _) => const Divider(height: 14),
        itemBuilder: (_, i) {
          final s = stops[i];
          final c = badgeColor(s.status);
          final detail = s.visits.isNotEmpty
              ? s.visits
                  .map((v) =>
                      '${v.time} (${v.shift == 'morning' ? 'AM' : 'PM'} · ${v.dwellSeconds}s)')
                  .join('   ')
              : (s.status == 'passed' && s.firstStopAt.isNotEmpty
                  ? 'Passed ${s.firstStopAt}'
                  : (s.skipNote.isNotEmpty ? s.skipNote : '—'));
          return Row(
            children: <Widget>[
              Icon(
                s.isParentPin ? LucideIcons.home : LucideIcons.mapPin,
                size: 16,
                color: c,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      s.name,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: c.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  badgeText(s.status),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: c,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _summaryChip(BuildContext context, IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Theme.of(context)
            .colorScheme
            .surfaceContainerHighest
            .withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: AppTheme.primaryBlue),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}
