import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_state.dart';
import 'package:fleet_monitor/cubits/single_track_cubit/single_track_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_state.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/services/geofence_monitor_service.dart';
import 'package:fleet_monitor/services/lifecycle_refresh.dart';
import 'package:fleet_monitor/widgets/app_logo.dart';
import 'package:fleet_monitor/widgets/drawer.dart';
import 'package:fleet_monitor/widgets/live_address_text.dart';
import 'package:fleet_monitor/widgets/recharge_sheet.dart';
import 'package:fleet_monitor/widgets/single_vehicle_track.dart';
import 'package:fleet_monitor/widgets/skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';

bool get _isFlutterTest =>
    WidgetsBinding.instance.runtimeType.toString().contains('Test');

TextStyle _displayFont({
  required double fontSize,
  FontWeight fontWeight = FontWeight.w700,
  Color? color,
  double? letterSpacing,
  double? height,
  List<FontFeature>? fontFeatures,
}) {
  final base = TextStyle(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    height: height,
    fontFeatures: fontFeatures,
  );
  return _isFlutterTest ? base : GoogleFonts.plusJakartaSans(textStyle: base);
}

TextStyle _bodyFont({
  required double fontSize,
  FontWeight fontWeight = FontWeight.w500,
  Color? color,
  double? letterSpacing,
  double? height,
  List<FontFeature>? fontFeatures,
}) {
  final base = TextStyle(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    height: height,
    fontFeatures: fontFeatures,
  );
  return _isFlutterTest ? base : GoogleFonts.inter(textStyle: base);
}

enum _FleetSortMode {
  defaultOrder,
  movingFirst,
  highestSpeed,
  highestTodayKm,
  expiringSoon,
}

class VehicleListWidget extends StatefulWidget {
  const VehicleListWidget({super.key, this.onSelectTab});
  static const String routeName = 'vehicle_listWidget';
  final ValueChanged<int>? onSelectTab;
  @override
  State<VehicleListWidget> createState() => _VehicleListWidgetState();
}

class _VehicleListWidgetState extends State<VehicleListWidget> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _autoRefreshTimer;
  String _searchText = '';
  String _filterStatus = 'All';
  _FleetSortMode _sortMode = _FleetSortMode.defaultOrder;

  /// The street each card is currently SHOWING (LiveAddressText reports it),
  /// so the card can measure whether the full-address (i) button is needed.
  final Map<int, String> _cardAddresses = <int, String>{};

  IconData _typeIcon(String typeName) {
    final t = typeName.toLowerCase();
    if (t.contains('bike') ||
        t.contains('motor') ||
        t.contains('scoot') ||
        t.contains('activa') ||
        t.contains('cycle')) {
      return LucideIcons.bike;
    }
    if (t.contains('bus')) return LucideIcons.bus;
    if (t.contains('truck') ||
        t.contains('lorry') ||
        t.contains('tractor') ||
        t.contains('trolley') ||
        t.contains('trailer')) {
      return LucideIcons.truck;
    }
    return LucideIcons.car;
  }

  late final LifecycleRefresh _lifecycle = LifecycleRefresh(
    onRefresh: () async {
      if (!mounted) return;
      await context.read<VehicleCubit>().fetchVehicles();
      if (!mounted) return;
      final vehicles =
          context.read<VehicleCubit>().state.vechileListModel?.data ??
              <VehicleRecord>[];
      final strings = AppStrings.of(context);
      await GeofenceMonitorService.instance.evaluate(
        vehicles: vehicles,
        entryLabel: strings.t('geofence_entry_alert'),
        exitLabel: strings.t('geofence_exit_alert'),
      );
    },
    interval: const Duration(seconds: 30),
  );

  @override
  void initState() {
    super.initState();
    final cubit = context.read<VehicleCubit>();
    if (cubit.state.vechileListModel == null) {
      cubit.fetchVehicles();
    }
    _lifecycle.start();
  }

  Future<void> _refreshVehicles() async {
    await context.read<VehicleCubit>().fetchVehicles();
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _lifecycle.dispose();
    _searchController.dispose();
    super.dispose();
  }

  List<VehicleRecord> _applySort(List<VehicleRecord> list) {
    if (_sortMode == _FleetSortMode.defaultOrder || list.length <= 1) {
      return list;
    }
    final sorted = List<VehicleRecord>.of(list);
    int statusRank(String key) {
      switch (key) {
        case 'moving':
          return 0;
        case 'idle':
          return 1;
        case 'stopped':
          return 2;
        default:
          return 3;
      }
    }

    switch (_sortMode) {
      case _FleetSortMode.defaultOrder:
        break;
      case _FleetSortMode.movingFirst:
        sorted.sort((a, b) {
          final r = statusRank(a.statusKey).compareTo(statusRank(b.statusKey));
          if (r != 0) return r;
          return b.speed.compareTo(a.speed);
        });
        break;
      case _FleetSortMode.highestSpeed:
        sorted.sort((a, b) => b.speed.compareTo(a.speed));
        break;
      case _FleetSortMode.highestTodayKm:
        sorted.sort((a, b) => b.todayKm.compareTo(a.todayKm));
        break;
      case _FleetSortMode.expiringSoon:
        sorted.sort((a, b) {
          final aDays = a.daysToExpiry ?? 99999;
          final bDays = b.daysToExpiry ?? 99999;
          return aDays.compareTo(bDays);
        });
        break;
    }
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final headerBg = Theme.of(context).cardTheme.color ??
        (isDark ? AppTheme.darkSurface : Colors.white);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      drawer: AppDrawer(onSelectTab: widget.onSelectTab, activeTab: 1),
      appBar: AppBar(
        elevation: 0,
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(LucideIcons.menu),
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        title: const AppLogo(),
        actions: <Widget>[
          BlocBuilder<HomeCubit, HomeState>(
            builder: (context, state) {
              final alertsMetaCount = context
                  .watch<AlertsCubit?>()
                  ?.state
                  .alertListModel
                  ?.meta
                  .unreadCount;
              final alertCount = alertsMetaCount ??
                  state.dashboardModel?.data?.unreadAlertCount ??
                  0;
              final badgeBorderColor =
                  Theme.of(context).appBarTheme.backgroundColor ?? Colors.white;
              return IconButton(
                tooltip: AppStrings.of(context).t('tab_alerts'),
                icon: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    const Icon(LucideIcons.bell, size: 22),
                    if (alertCount > 0)
                      Positioned(
                        right: -1,
                        top: -1,
                        child: Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: AppColors.red,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: badgeBorderColor,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                onPressed: () => widget.onSelectTab?.call(2),
              );
            },
          ),
        ],
      ),
      body: BlocBuilder<VehicleCubit, VehicleState>(
        builder: (context, state) {
          final vehicles = state.vechileListModel?.data ?? <VehicleRecord>[];
          final stats = _calculateStats(vehicles);
          final filteredVehicles = _applySort(
            vehicles.where((vehicle) {
              final query = _searchText.trim().toLowerCase();
              final matchesSearch = query.isEmpty ||
                  vehicle.registrationNumber.toLowerCase().contains(query) ||
                  vehicle.name.toLowerCase().contains(query) ||
                  vehicle.imei.toLowerCase().contains(query);

              final statusKey = vehicle.statusKey;
              final matchesStatus = _filterStatus == 'All' ||
                  (_filterStatus == 'Moving' && statusKey == 'moving') ||
                  (_filterStatus == 'Idle' && statusKey == 'idle') ||
                  (_filterStatus == 'Stopped' && statusKey == 'stopped') ||
                  (_filterStatus == 'Offline' && statusKey == 'offline') ||
                  (_filterStatus == 'LowBattery' && _isLowBattery(vehicle)) ||
                  (_filterStatus == 'Overspeed' && _isOverspeed(vehicle));

              return matchesSearch && matchesStatus;
            }).toList(),
          );

          return Column(
            children: <Widget>[
              if (state is VehicleLoggedInState && state.isFromCache)
                _buildOfflineBanner(state.cachedAge!),
              Container(
                decoration: BoxDecoration(
                  color: headerBg,
                  border: Border(
                    bottom: BorderSide(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.07)
                          : const Color(0xFFE5EAF2),
                    ),
                  ),
                ),
                child: Column(
                  children: <Widget>[
                    _buildTopSearchRow(),
                    _buildStatusFilterRow(stats),
                  ],
                ),
              ),
              Expanded(
                child: state is VehicleLoadingState && vehicles.isEmpty
                    ? ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        itemCount: 6,
                        itemBuilder: (context, index) =>
                            const SkeletonVehicleRow(),
                      )
                    : RefreshIndicator(
                        onRefresh: _refreshVehicles,
                        color: AppTheme.primaryBlue,
                        child: filteredVehicles.isEmpty
                            ? _buildEmptyState()
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  12,
                                  14,
                                  20,
                                ),
                                itemCount: filteredVehicles.length,
                                itemBuilder: (context, index) =>
                                    _buildExecutiveVehicleCard(
                                  filteredVehicles[index],
                                ),
                              ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmptyState() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final strings = AppStrings.of(context);
    final hasActiveFilter =
        _filterStatus != 'All' || _searchText.trim().isNotEmpty;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 64),
      children: <Widget>[
        Center(
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Theme.of(context).cardTheme.color ??
                  (isDark ? AppTheme.darkSurface : Colors.white),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : const Color(0xFFE5EAF2),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: AppTheme.primaryBlue.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: const Icon(
                    LucideIcons.car,
                    size: 23,
                    color: AppTheme.primaryBlue,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  strings.t('no_vehicles_found'),
                  textAlign: TextAlign.center,
                  style: _displayFont(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: isDark ? Colors.white : const Color(0xFF0F172A),
                  ),
                ),
                if (hasActiveFilter) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    'Try clearing your search or switching the status filter.',
                    textAlign: TextAlign.center,
                    style: _bodyFont(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w400,
                      height: 1.4,
                      color: const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 14),
                  InkWell(
                    borderRadius: BorderRadius.circular(11),
                    onTap: () {
                      _searchController.clear();
                      setState(() {
                        _searchText = '';
                        _filterStatus = 'All';
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8.5,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryBlue.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: AppTheme.primaryBlue.withValues(alpha: 0.22),
                        ),
                      ),
                      child: Text(
                        'Show All Vehicles',
                        style: _displayFont(
                          fontSize: 12.4,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primaryBlue,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOfflineBanner(Duration age) {
    final mins = age.inMinutes;
    final when = mins < 1
        ? 'moments ago'
        : mins < 60
            ? '$mins min ago'
            : '${age.inHours} h ago';
    return Container(
      width: double.infinity,
      color: Colors.orange.withValues(alpha: 0.14),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: <Widget>[
          Icon(LucideIcons.wifiOff, size: 15, color: Colors.orange.shade800),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'No connection — showing last known positions from $when',
              style: _bodyFont(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.orange.shade900,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Map<String, int> _calculateStats(List<VehicleRecord> vehicles) {
    int moving = 0;
    int idle = 0;
    int stopped = 0;
    int offline = 0;
    int lowBattery = 0;
    int overspeed = 0;
    for (final v in vehicles) {
      switch (v.statusKey) {
        case 'moving':
          moving++;
          break;
        case 'idle':
          idle++;
          break;
        case 'stopped':
          stopped++;
          break;
        default:
          offline++;
      }
      if (_isLowBattery(v)) lowBattery++;
      if (_isOverspeed(v)) overspeed++;
    }
    return <String, int>{
      'total': vehicles.length,
      'moving': moving,
      'idle': idle,
      'stopped': stopped,
      'offline': offline,
      'lowBattery': lowBattery,
      'overspeed': overspeed,
    };
  }

  bool _isLowBattery(VehicleRecord v) => v.battery > 0 && v.battery < 20;

  bool _isOverspeed(VehicleRecord v) =>
      v.overspeedLimit > 0 && v.speed > v.overspeedLimit && v.isMoving;

  Widget _buildTopSearchRow() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fieldBg = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFFF4F6FA);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.10)
        : const Color(0xFFE3E8F0);
    final sortActive = _sortMode != _FleetSortMode.defaultOrder;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 9),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Container(
              height: 42,
              decoration: BoxDecoration(
                color: fieldBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: borderColor, width: 1),
              ),
              child: TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _searchText = v),
                style: _bodyFont(
                  fontSize: 13.4,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.1,
                  color: isDark ? Colors.white : const Color(0xFF0F172A),
                ),
                decoration: InputDecoration(
                  hintText: AppStrings.of(context).t('search_vehicle_hint'),
                  hintStyle: _bodyFont(
                    fontSize: 13,
                    fontWeight: FontWeight.w400,
                    color: isDark
                        ? Colors.white54
                        : const Color(0xFF8C98A9),
                  ),
                  prefixIcon: Icon(
                    LucideIcons.search,
                    size: 17,
                    color: isDark
                        ? Colors.white60
                        : const Color(0xFF64748B),
                  ),
                  suffixIcon: _searchText.isNotEmpty
                      ? IconButton(
                          icon: const Icon(
                            LucideIcons.x,
                            size: 15,
                            color: Color(0xFF64748B),
                          ),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _searchText = '');
                          },
                        )
                      : null,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          ),
          const SizedBox(width: 9),
          Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _showSortSheet,
              child: Container(
                height: 42,
                width: 42,
                decoration: BoxDecoration(
                  gradient: sortActive
                      ? const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: <Color>[
                            Color(0xFF0F2C4C),
                            AppTheme.primaryBlue,
                          ],
                        )
                      : null,
                  color: sortActive ? null : fieldBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: sortActive
                        ? AppTheme.primaryBlue.withValues(alpha: 0.4)
                        : borderColor,
                  ),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Icon(
                      LucideIcons.arrowUpDown,
                      size: 17,
                      color: sortActive
                          ? Colors.white
                          : (isDark
                              ? Colors.white70
                              : const Color(0xFF334155)),
                    ),
                    if (sortActive)
                      Positioned(
                        right: 8,
                        top: 8,
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: Color(0xFF58BF5B),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showSortSheet() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final options = <(_FleetSortMode, IconData, String, String)>[
      (
        _FleetSortMode.defaultOrder,
        LucideIcons.list,
        'Default Fleet Order',
        'Original account vehicle sequence',
      ),
      (
        _FleetSortMode.movingFirst,
        LucideIcons.navigation,
        'Moving Vehicles First',
        'Running → Idle → Stopped → Offline',
      ),
      (
        _FleetSortMode.highestSpeed,
        LucideIcons.gauge,
        'Highest Live Speed',
        'Fastest moving vehicles at the top',
      ),
      (
        _FleetSortMode.highestTodayKm,
        LucideIcons.milestone,
        'Highest Today Distance',
        'Most active vehicles by today\'s KM',
      ),
      (
        _FleetSortMode.expiringSoon,
        LucideIcons.calendarClock,
        'Plan Expiring Soon',
        'Nearest renewal dates at the top',
      ),
    ];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).cardTheme.color ??
          (isDark ? AppTheme.darkSurface : Colors.white),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              Row(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.primaryBlue.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(
                      LucideIcons.arrowUpDown,
                      size: 17,
                      color: AppTheme.primaryBlue,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Text(
                    'Sort Fleet List',
                    style: _displayFont(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.25,
                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ...options.map((opt) {
                final selected = _sortMode == opt.$1;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _sortMode = opt.$1);
                      Navigator.pop(sheetCtx);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? AppTheme.primaryBlue.withValues(
                                alpha: isDark ? 0.24 : 0.08,
                              )
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: selected
                              ? AppTheme.primaryBlue.withValues(alpha: 0.30)
                              : Colors.transparent,
                        ),
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            opt.$2,
                            size: 18,
                            color: selected
                                ? const Color(0xFF43AD47)
                                : Colors.grey.shade500,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  opt.$3,
                                  style: _displayFont(
                                    fontSize: 13.8,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.1,
                                    color: isDark
                                        ? Colors.white
                                        : const Color(0xFF0F172A),
                                  ),
                                ),
                                const SizedBox(height: 1.5),
                                Text(
                                  opt.$4,
                                  style: _bodyFont(
                                    fontSize: 11.8,
                                    fontWeight: FontWeight.w400,
                                    color: Colors.grey.shade500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (selected)
                            const Icon(
                              LucideIcons.checkCircle2,
                              size: 18,
                              color: Color(0xFF43AD47),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusFilterRow(Map<String, int> stats) {
    final strings = AppStrings.of(context);
    final lowBattCount = stats['lowBattery']!;
    final overspeedCount = stats['overspeed']!;

    final chips = <(String, String, int, Color)>[
      (
        'All',
        strings.t('filter_all'),
        stats['total']!,
        const Color(0xFF16355B),
      ),
      (
        'Moving',
        strings.t('status_moving'),
        stats['moving']!,
        const Color(0xFF3AA640),
      ),
      (
        'Idle',
        strings.t('status_idle'),
        stats['idle']!,
        const Color(0xFFE58A00),
      ),
      (
        'Stopped',
        strings.t('status_stopped'),
        stats['stopped']!,
        const Color(0xFFDC2626),
      ),
      (
        'Offline',
        strings.t('filter_offline'),
        stats['offline']!,
        const Color(0xFF64748B),
      ),
      if (lowBattCount > 0 || _filterStatus == 'LowBattery')
        (
          'LowBattery',
          strings.t('filter_low_battery'),
          lowBattCount,
          const Color(0xFFEA580C),
        ),
      if (overspeedCount > 0 || _filterStatus == 'Overspeed')
        (
          'Overspeed',
          'Overspeed',
          overspeedCount,
          const Color(0xFFB91C1C),
        ),
    ];
    return SizedBox(
      height: 41,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 9),
        children: chips
            .map((c) => _buildFilterChip(c.$1, c.$2, c.$3, c.$4))
            .toList(),
      ),
    );
  }

  Widget _buildFilterChip(
    String filterKey,
    String label,
    int count,
    Color color,
  ) {
    final isSelected = _filterStatus == filterKey;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final chipBg = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFFF4F6FA);
    final chipBorder = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : const Color(0xFFE3E8F0);
    final chipFg = isDark ? Colors.white : const Color(0xFF334155);

    return GestureDetector(
      onTap: () {
        if (_filterStatus != filterKey) {
          HapticFeedback.selectionClick();
          setState(() => _filterStatus = filterKey);
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        margin: const EdgeInsets.only(right: 7),
        padding: const EdgeInsets.symmetric(horizontal: 11.5, vertical: 5),
        decoration: BoxDecoration(
          color: isSelected ? color : chipBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? color : chipBorder,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (filterKey != 'All') ...<Widget>[
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: isSelected ? Colors.white : color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5.5),
            ],
            Text(
              label,
              style: _bodyFont(
                color: isSelected ? Colors.white : chipFg,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                fontSize: 12.3,
                letterSpacing: -0.1,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              count.toString(),
              style: _displayFont(
                color: isSelected
                    ? Colors.white.withValues(alpha: 0.90)
                    : (count > 0
                        ? color
                        : (isDark
                            ? Colors.white38
                            : const Color(0xFF94A3B8))),
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Clean, uncluttered 4-zone executive card arrangement:
  /// 1. Top Identity Bar: Vehicle Avatar + Registration Plate & Subtitle + Status Pill
  /// 2. Full-Width Location Row: Edge-to-edge 2-line street address (never squeezed by buttons)
  /// 3. Unified Telemetry Strip: Single sleek 4-column hairline-divided bar (no nested box clutter)
  /// 4. Crisp Footer Bar: Updated timestamp on left <-> Glossy Track button on right
  Widget _buildExecutiveVehicleCard(VehicleRecord vehicle) {
    final statusColor = getStatusColor(vehicle.statusLabel);
    final strings = AppStrings.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = Theme.of(context).cardTheme.color ??
        (isDark ? AppTheme.darkSurface : Colors.white);
    final titleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subColor = isDark
        ? Colors.white.withValues(alpha: 0.62)
        : const Color(0xFF64748B);
    final hairline = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : const Color(0xFFE8EEF5);

    final reg = vehicle.registrationNumber.trim();
    final rawName = vehicle.name.trim();
    final hasDistinctName =
        rawName.isNotEmpty && rawName.toLowerCase() != reg.toLowerCase();
    final typeLabel = vehicle.typeName.trim();
    final subtitleParts = <String>[
      if (hasDistinctName) rawName,
      if (typeLabel.isNotEmpty) typeLabel,
    ];
    final subtitleText = subtitleParts.join('  ·  ');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : const Color(0xFFE4EBF3),
          width: 1,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.24)
                : const Color(0xFF0F172A).withValues(alpha: 0.04),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _navigateToDetail(vehicle),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // ── 1. HEADER: Vehicle Icon + Reg/Name + Status Pill ──
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    _buildVehicleImage(vehicle, statusColor, isDark),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Flexible(
                                child: Text(
                                  reg.isNotEmpty ? reg : vehicle.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: _displayFont(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15.8,
                                    letterSpacing: -0.2,
                                    height: 1.15,
                                    color: titleColor,
                                  ),
                                ),
                              ),
                              if (vehicle.showExpiryBadge) ...<Widget>[
                                const SizedBox(width: 7),
                                GestureDetector(
                                  onTap: () => _openRechargeForVehicle(vehicle),
                                  child: _buildExpiryBadge(vehicle),
                                ),
                              ],
                            ],
                          ),
                          if (subtitleText.isNotEmpty) ...<Widget>[
                            const SizedBox(height: 3.5),
                            Row(
                              children: <Widget>[
                                Icon(
                                  _typeIcon(vehicle.typeName),
                                  size: 13,
                                  color: subColor,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    subtitleText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: _bodyFont(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w500,
                                      letterSpacing: -0.05,
                                      color: subColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _buildStatusBadge(vehicle, strings, statusColor, isDark),
                  ],
                ),

                // ── 2. FULL-WIDTH ADDRESS ROW ──
                const SizedBox(height: 11),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final addressStyle = _bodyFont(
                      fontSize: 12.8,
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.88)
                          : const Color(0xFF1E293B),
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.1,
                      height: 1.38,
                    );
                    final address =
                        _cardAddresses[vehicle.id] ?? vehicle.cachedAddress;
                    var truncated = false;
                    if (address.trim().isNotEmpty) {
                      final painter = TextPainter(
                        text: TextSpan(text: address, style: addressStyle),
                        maxLines: 2,
                        textDirection: TextDirection.ltr,
                        textScaler: MediaQuery.textScalerOf(context),
                      )..layout(maxWidth: constraints.maxWidth - 34);
                      truncated = painter.didExceedMaxLines;
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Container(
                          width: 24,
                          height: 24,
                          margin: const EdgeInsets.only(top: 1),
                          decoration: BoxDecoration(
                            color: AppTheme.primaryBlue.withValues(
                              alpha: isDark ? 0.20 : 0.08,
                            ),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: const Icon(
                            LucideIcons.mapPin,
                            size: 13,
                            color: AppTheme.primaryBlue,
                          ),
                        ),
                        const SizedBox(width: 8.5),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: LiveAddressText(
                              latitude: vehicle.latitude,
                              longitude: vehicle.longitude,
                              initialAddress: vehicle.cachedAddress,
                              style: addressStyle,
                              maxLines: 2,
                              onAddressChanged: (value) {
                                if (_cardAddresses[vehicle.id] == value) {
                                  return;
                                }
                                setState(
                                  () => _cardAddresses[vehicle.id] = value,
                                );
                              },
                            ),
                          ),
                        ),
                        if (truncated) ...<Widget>[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => _showFullAddressModal(vehicle),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Icon(
                                LucideIcons.info,
                                size: 15.5,
                                color: AppTheme.primaryBlue.withValues(
                                  alpha: 0.85,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),

                // ── 3. UNIFIED 4-COLUMN TELEMETRY BAR (No Box-ception!) ──
                const SizedBox(height: 11),
                Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 8.5,
                    horizontal: 6,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.04)
                        : const Color(0xFFF7F9FC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: hairline),
                  ),
                  child: IntrinsicHeight(
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: _buildTelemetryColumn(
                            label: strings.t('speed_label'),
                            value: '${vehicle.speed.round()}',
                            unit: 'km/h',
                            isDark: isDark,
                            valueColor: vehicle.isMoving
                                ? const Color(0xFF2E9D38)
                                : null,
                          ),
                        ),
                        VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: hairline,
                        ),
                        Expanded(
                          child: _buildTelemetryColumn(
                            label: strings.t('today_km_label'),
                            value: vehicle.todayKm.toStringAsFixed(1),
                            unit: 'km',
                            isDark: isDark,
                          ),
                        ),
                        VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: hairline,
                        ),
                        Expanded(
                          child: _buildTelemetryColumn(
                            label: strings.t('last_speed_label'),
                            value: '${vehicle.lastSpeed.round()}',
                            unit: 'km/h',
                            isDark: isDark,
                          ),
                        ),
                        VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: hairline,
                        ),
                        Expanded(
                          child: _buildTelemetryColumn(
                            label: strings.t('engine'),
                            value: vehicle.engineOn
                                ? strings.t('on')
                                : strings.t('off'),
                            unit: '',
                            isDark: isDark,
                            valueColor: vehicle.engineOn
                                ? const Color(0xFF2E9D38)
                                : const Color(0xFFDC2626),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // ── 4. CLEAN FOOTER: Updated Timestamp <-> Track Button ──
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Icon(
                      LucideIcons.clock,
                      size: 12,
                      color: subColor,
                    ),
                    const SizedBox(width: 5.5),
                    Expanded(
                      child: Text(
                        '${strings.t('updated_label')} ${_formatUpdatedAtShort(vehicle, strings)}',
                        style: _bodyFont(
                          fontSize: 11.2,
                          color: subColor,
                          fontWeight: FontWeight.w400,
                          letterSpacing: -0.05,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 10),
                    _buildTrackActionPill(
                      strings.t('track'),
                      () => _navigateToDetail(vehicle),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openRechargeForVehicle(VehicleRecord vehicle) {
    final rechargeEnabled = context
            .read<HomeCubit>()
            .state
            .dashboardModel
            ?.data
            ?.appRechargeEnabled ??
        true;
    if (!rechargeEnabled) return;
    final all = context.read<VehicleCubit>().state.vechileListModel?.data ??
        <VehicleRecord>[vehicle];
    RechargeSheet.show(
      context,
      vehicles: all,
      preselectedDeviceId: vehicle.deviceId,
    );
  }

  Widget _buildStatusBadge(
    VehicleRecord vehicle,
    AppStrings strings,
    Color statusColor,
    bool isDark,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9.5, vertical: 4.5),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: isDark ? 0.18 : 0.09),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: statusColor.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: statusColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 5.5),
          Text(
            _localizedStatus(strings, vehicle.statusLabel),
            style: _displayFont(
              color: statusColor,
              fontWeight: FontWeight.w600,
              fontSize: 11.3,
              letterSpacing: 0.05,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTelemetryColumn({
    required String label,
    required String value,
    required String unit,
    required bool isDark,
    Color? valueColor,
  }) {
    final labelCol = isDark
        ? Colors.white.withValues(alpha: 0.54)
        : const Color(0xFF64748B);
    final valCol =
        valueColor ?? (isDark ? Colors.white : const Color(0xFF0F172A));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: _bodyFont(
              fontSize: 10.4,
              fontWeight: FontWeight.w500,
              letterSpacing: -0.05,
              color: labelCol,
            ),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: <Widget>[
                Text(
                  value,
                  style: _displayFont(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.25,
                    color: valCol,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
                if (unit.isNotEmpty) ...<Widget>[
                  const SizedBox(width: 2),
                  Text(
                    unit,
                    style: _bodyFont(
                      fontSize: 9.8,
                      fontWeight: FontWeight.w500,
                      color: labelCol,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpiryBadge(VehicleRecord vehicle) {
    final bool expired = vehicle.isExpired;
    const Color red = Color(0xFFE53935);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
      decoration: BoxDecoration(
        color: expired ? red : red.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: expired
            ? null
            : Border.all(color: red.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Text(
        vehicle.expiryBadgeLabel,
        style: _displayFont(
          color: expired ? Colors.white : red,
          fontWeight: FontWeight.w600,
          fontSize: 9.8,
          letterSpacing: 0.05,
        ),
      ),
    );
  }

  Widget _buildVehicleImage(
    VehicleRecord vehicle,
    Color statusColor,
    bool isDark,
  ) {
    return Container(
      width: 46,
      height: 46,
      padding: const EdgeInsets.all(5.5),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : const Color(0xFFF5F7FB),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: statusColor.withValues(alpha: 0.28),
          width: 1,
        ),
      ),
      child: CachedNetworkImage(
        imageUrl: vehicle.statusIconUrl,
        fit: BoxFit.contain,
        errorWidget: (c, u, e) => CachedNetworkImage(
          imageUrl: vehicle.vehicleIconUrl,
          fit: BoxFit.contain,
          errorWidget: (c, u, e) => Icon(
            _typeIcon(vehicle.typeName),
            color: statusColor,
            size: 19,
          ),
        ),
      ),
    );
  }

  Widget _buildTrackActionPill(String label, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(9),
      onTap: onTap,
      child: Container(
        height: 31,
        padding: const EdgeInsets.symmetric(horizontal: 11.5),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              Color(0xFF58BF5B),
              Color(0xFF43AD47),
              Color(0xFF349838),
            ],
          ),
          borderRadius: BorderRadius.circular(9),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: const Color(0xFF349838).withValues(alpha: 0.20),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              LucideIcons.navigation,
              size: 12.5,
              color: Colors.white,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: _displayFont(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 11.8,
                letterSpacing: 0.05,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatUpdatedAtShort(VehicleRecord vehicle, AppStrings strings) {
    final ts = vehicle.tsEpochMs;
    final DateTime? parsed = ts > 0
        ? DateTime.fromMillisecondsSinceEpoch(ts).toLocal()
        : DateTime.tryParse(vehicle.createdAt)?.toLocal();
    if (parsed == null) return strings.t('now');

    final day = parsed.day.toString().padLeft(2, '0');
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final monthStr = months[parsed.month - 1];
    final hour12 = parsed.hour % 12 == 0 ? 12 : parsed.hour % 12;
    final hourStr = hour12.toString().padLeft(2, '0');
    final minuteStr = parsed.minute.toString().padLeft(2, '0');
    final ampm = parsed.hour >= 12 ? 'PM' : 'AM';
    final timeFormatted = '$day $monthStr, $hourStr:$minuteStr $ampm';

    final diff = DateTime.now().difference(parsed);
    if (diff.isNegative || diff.inMinutes < 1) {
      return '${strings.t('now')}  ·  $timeFormatted';
    }
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes} ${strings.t('min_ago')}  ·  $timeFormatted';
    }
    if (diff.inHours < 24) {
      return '${diff.inHours} ${strings.t('hr_ago')}  ·  $timeFormatted';
    }
    return '${diff.inDays} ${strings.t('days_ago')}  ·  $timeFormatted';
  }

  String _localizedStatus(AppStrings strings, String label) {
    switch (label) {
      case 'Moving':
        return strings.t('status_moving');
      case 'Idle':
        return strings.t('status_idle');
      case 'Stopped':
        return strings.t('status_stopped');
      default:
        return label;
    }
  }

  Color getStatusColor(String status) {
    switch (status) {
      case 'Moving':
        return const Color(0xFF3AA640);
      case 'Idle':
        return const Color(0xFFE58A00);
      case 'Stopped':
        return const Color(0xFFDC2626);
      default:
        return const Color(0xFF64748B);
    }
  }

  void _showFullAddressModal(VehicleRecord vehicle) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.primaryBlue.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      LucideIcons.mapPin,
                      color: AppTheme.primaryBlue,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Vehicle Location',
                          style: _displayFont(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryBlue,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          vehicle.displayName,
                          style: _bodyFont(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              LiveAddressText(
                latitude: vehicle.latitude,
                longitude: vehicle.longitude,
                initialAddress: vehicle.cachedAddress,
                style: _bodyFont(
                  color: Colors.grey.shade800,
                  fontWeight: FontWeight.w500,
                  fontSize: 15,
                  height: 1.5,
                ),
                maxLines: 10,
              ),
              const SizedBox(height: 14),
              Text(
                'Coordinates: ${vehicle.latitude.toStringAsFixed(6)}, ${vehicle.longitude.toStringAsFixed(6)}',
                style: _bodyFont(
                  color: Colors.grey.shade500,
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _navigateToDetail(VehicleRecord vehicle) {
    context.read<SingleTrackCubit>().fetchVehicleTrack(vehicle.imei);
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (context) => const VehicleDetailScreen(),
      ),
    );
  }
}
