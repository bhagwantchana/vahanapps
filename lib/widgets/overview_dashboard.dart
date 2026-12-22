import 'package:fl_chart/fl_chart.dart';
import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/document_item_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/document_repository.dart';
import 'package:fleet_monitor/screens/document_vault_screen.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:fleet_monitor/widgets/dash_safety.dart';
import 'package:fleet_monitor/widgets/dash_today_activity.dart';

/// The home dashboard PAGER: three swipeable pages sharing one card
/// language — Fleet Overview (the status donut), Today's Activity (km and
/// trips so far today) and Safety Score (last-7-days events as one 0-100
/// ring). The dots under the pages are the whole navigation; the owner's
/// brief was "more dashboards, zero clutter", and a swipe is the least
/// clutter there is. Selected via Settings → Dashboard style; the other
/// option is the full-screen map.
class OverviewDashboard extends StatefulWidget {
  const OverviewDashboard({
    super.key,
    required this.vehicles,
    required this.onOpenMap,
  });

  final List<VehicleRecord> vehicles;

  /// Opens the fleet map filtered to [filter] (all|running|idle|stopped|
  /// offline|overspeed).
  final void Function(String filter) onOpenMap;

  @override
  State<OverviewDashboard> createState() => _OverviewDashboardState();
}

class _OverviewDashboardState extends State<OverviewDashboard> {
  final PageController _pager = PageController();
  int _page = 0;

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Expanded(
          child: PageView(
            controller: _pager,
            onPageChanged: (i) => setState(() => _page = i),
            children: <Widget>[
              _FleetOverviewPage(
                vehicles: widget.vehicles,
                onOpenMap: widget.onOpenMap,
              ),
              const TodayActivityDashboard(),
              const SafetyDashboard(),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              for (var i = 0; i < 3; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: _page == i ? 20 : 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: _page == i
                        ? AppTheme.primaryBlue
                        : Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Page 1 — the original status donut, byte-for-byte behaviour.
class _FleetOverviewPage extends StatefulWidget {
  const _FleetOverviewPage({
    required this.vehicles,
    required this.onOpenMap,
  });

  final List<VehicleRecord> vehicles;
  final void Function(String filter) onOpenMap;

  @override
  State<_FleetOverviewPage> createState() => _FleetOverviewPageState();
}

class _FleetOverviewPageState extends State<_FleetOverviewPage>
    with AutomaticKeepAliveClientMixin {
  final DocumentRepository _docRepo = DocumentRepository();
  List<DocumentItemModel> _dueDocs = const <DocumentItemModel>[];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadDueDocuments();
  }

  Future<void> _loadDueDocuments() async {
    try {
      final docs = await _docRepo.fetchDocuments(limit: 50);
      if (!mounted) return;
      final due = docs.where((d) => d.needsAttention).toList(growable: false);
      setState(() => _dueDocs = due);
    } catch (_) {
      // Soft-fail: dashboard still renders fleet counts without error walls.
    }
  }

  // isMoving is stale-aware, so a fix minutes old can no longer raise an
  // overspeed flag — the speed it carries is not a claim about right now.
  bool _isOverspeed(VehicleRecord v) =>
      v.overspeedLimit > 0 && v.speed > v.overspeedLimit && v.isMoving;

  /// One exclusive bucket per vehicle, so the tiles always sum to the fleet.
  /// The map calls it `moving`; this dashboard's tile is labelled `running`.
  String _bucket(VehicleRecord v) {
    final key = v.statusKey;
    return key == 'moving' ? 'running' : key;
  }

  void _openExpirySheet(
    BuildContext context,
    List<VehicleRecord> duePlans,
    List<DocumentItemModel> dueDocs,
  ) {
    final strings = AppStrings.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                strings.t('expiry_reminders_title'),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 12),
              if (duePlans.isNotEmpty) ...<Widget>[
                for (final v in duePlans.take(5))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 16,
                      backgroundColor: Colors.red.withValues(alpha: 0.12),
                      child: const Icon(LucideIcons.calendar, size: 16, color: Colors.red),
                    ),
                    title: Text(
                      v.displayName,
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                    ),
                    subtitle: Text(
                      '${strings.t('plan_expiry')}: ${v.expiryDate} (${v.expiryBadgeLabel})',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              if (dueDocs.isNotEmpty) ...<Widget>[
                for (final d in dueDocs.take(5))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 16,
                      backgroundColor: Colors.orange.withValues(alpha: 0.14),
                      child: const Icon(LucideIcons.fileWarning, size: 16, color: Colors.orange),
                    ),
                    title: Text(
                      d.title.isNotEmpty ? d.title : d.categoryKey,
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                    ),
                    subtitle: Text(
                      d.isExpired
                          ? '${d.expiryDate} · ${strings.t('subs_expired')}'
                          : '${d.expiryDate} · ${d.daysToExpiry ?? 0}d',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const DocumentVaultScreen(),
                      ),
                    );
                  },
                  icon: const Icon(LucideIcons.folderOpen, size: 17),
                  label: Text(strings.t('open_documents')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    var running = 0, idle = 0, stopped = 0, offline = 0, over = 0;
    final duePlans = <VehicleRecord>[];
    for (final v in widget.vehicles) {
      switch (_bucket(v)) {
        case 'running':
          running++;
          break;
        case 'stopped':
          stopped++;
          break;
        case 'offline':
          offline++;
          break;
        default:
          idle++;
      }
      if (_isOverspeed(v)) over++;
      if (v.showExpiryBadge) duePlans.add(v);
    }
    final total = widget.vehicles.length;

    // Pie sections in a fixed order so touch indices map back to a status.
    final order = <List<dynamic>>[
      <dynamic>['running', running, AppColors.green],
      <dynamic>['idle', idle, AppColors.orange],
      <dynamic>['stopped', stopped, AppColors.red],
      <dynamic>['offline', offline, AppColors.grey],
    ];
    final sections = <PieChartSectionData>[
      for (final s in order)
        if ((s[1] as int) > 0)
          PieChartSectionData(
            value: (s[1] as int).toDouble(),
            color: s[2] as Color,
            title: '${s[1]}',
            radius: 46,
            titleStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              color: Colors.white,
            ),
          ),
    ];
    // Which statuses are actually drawn (matches touch indices).
    final drawn = <String>[
      for (final s in order)
        if ((s[1] as int) > 0) s[0] as String,
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: <Widget>[
        Text(
          strings.t('fleet_overview'),
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w900,
            color: theme.colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          strings.t('fleet_overview_sub'),
          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
        ),
        const SizedBox(height: 18),
        _card(
          context,
          child: SizedBox(
            height: 230,
            child: sections.isEmpty
                ? Center(
                    child: Text(strings.t('no_vehicles_yet'),
                        style: TextStyle(color: Colors.grey.shade600)),
                  )
                : Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      PieChart(
                        PieChartData(
                          sections: sections,
                          centerSpaceRadius: 62,
                          sectionsSpace: 3,
                          startDegreeOffset: -90,
                          pieTouchData: PieTouchData(
                            touchCallback: (event, response) {
                              if (event is! FlTapUpEvent) return;
                              final idx =
                                  response?.touchedSection?.touchedSectionIndex;
                              if (idx == null || idx < 0 || idx >= drawn.length) {
                                return;
                              }
                              widget.onOpenMap(drawn[idx]);
                            },
                          ),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            '$total',
                            style: TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w900,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                          Text(
                            strings.t('total'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
        const SizedBox(height: 16),
        // Tappable status tiles.
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 2.6,
          children: <Widget>[
            _tile(context, strings.t('status_moving'), running, AppColors.green,
                LucideIcons.navigation, () => widget.onOpenMap('running')),
            _tile(context, strings.t('status_idle'), idle, AppColors.orange,
                LucideIcons.pauseCircle, () => widget.onOpenMap('idle')),
            _tile(context, strings.t('status_stopped'), stopped, AppColors.red,
                LucideIcons.octagon, () => widget.onOpenMap('stopped')),
            _tile(context, strings.t('status_offline'), offline, AppColors.grey,
                LucideIcons.wifiOff, () => widget.onOpenMap('offline')),
            _tile(context, strings.t('overspeed'), over, AppColors.accent,
                LucideIcons.gauge, () => widget.onOpenMap('overspeed')),
            _tile(context, strings.t('all_vehicles'), total, AppTheme.primaryBlue,
                LucideIcons.map, () => widget.onOpenMap('all')),
          ],
        ),
        if (duePlans.isNotEmpty || _dueDocs.isNotEmpty) ...<Widget>[
          const SizedBox(height: 14),
          InkWell(
            onTap: () => _openExpirySheet(context, duePlans, _dueDocs),
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: Colors.orange.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      LucideIcons.bellRing,
                      size: 18,
                      color: Colors.deepOrange,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          strings.t('expiry_reminders_title'),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          <String>[
                            if (_dueDocs.isNotEmpty)
                              strings.tf('docs_expiring_count', {'n': '${_dueDocs.length}'}),
                            if (duePlans.isNotEmpty)
                              strings.tf('plans_expiring_count', {'n': '${duePlans.length}'}),
                          ].join(' · '),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(LucideIcons.chevronRight, size: 18, color: Colors.grey.shade600),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _card(BuildContext context, {required Widget child}) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.cardTheme.color ?? theme.cardColor,
        borderRadius: BorderRadius.circular(20),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _tile(BuildContext context, String label, int count, Color color,
      IconData icon, VoidCallback onTap) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: theme.cardTheme.color ?? theme.cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.35), width: 1.2),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: <Widget>[
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 18, color: color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey.shade600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
