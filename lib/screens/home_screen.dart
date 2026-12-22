import 'dart:async';
import 'package:fl_chart/fl_chart.dart';
import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_state.dart';
import 'package:fleet_monitor/cubits/settings_cubit/settings_cubit.dart';
import 'package:fleet_monitor/cubits/single_track_cubit/single_track_cubit.dart';
import 'package:fleet_monitor/models/dashboard_model.dart';
import 'package:fleet_monitor/models/vechile_list_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/repositorys/vehicle_repository.dart';
import 'package:fleet_monitor/screens/fleet_ai_screen.dart';
import 'package:fleet_monitor/services/sse_client.dart';
import 'package:fleet_monitor/services/assigned_vehicle_reminder_service.dart';
import 'package:fleet_monitor/services/geofence_monitor_service.dart';
import 'package:fleet_monitor/services/lifecycle_refresh.dart';
import 'package:fleet_monitor/services/local_notification.dart';
import 'package:fleet_monitor/widgets/app_logo.dart';
import 'package:fleet_monitor/widgets/custom_text.dart';
import 'package:fleet_monitor/widgets/drawer.dart';
import 'package:fleet_monitor/widgets/fleet_full_map.dart';
import 'package:fleet_monitor/widgets/overview_dashboard.dart';
import 'package:fleet_monitor/widgets/cards_dashboard.dart';
import 'package:fleet_monitor/widgets/google_fleet_map.dart';
import 'package:fleet_monitor/widgets/native_vehicle_map.dart';
import 'package:fleet_monitor/widgets/recharge_sheet.dart';
import 'package:fleet_monitor/widgets/single_vehicle_track.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:webview_flutter/webview_flutter.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.onSelectTab});

  final ValueChanged<int>? onSelectTab;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  // static const Duration _autoRefreshInterval = Duration(seconds: 3);

  /// Light foreground-only position poll for the overview map. The heavy
  /// dashboard fetch (counts/charts) still runs every 45 s; this fast poll
  /// only refreshes vehicle positions so the map glides continuously instead
  /// of jumping once per dashboard cycle.
  static const Duration _mapPollInterval = Duration(seconds: 4);
  static const Duration _mapMoveDuration = Duration(milliseconds: 4500);

  final AssignedVehicleReminderService _vehicleCareService =
      AssignedVehicleReminderService();
  final VehicleRepository _vehicleRepository = VehicleRepository();
  WebViewController? _controller;
  bool isLoading = true;
  String _loadedUrl = '';
  bool _isMapExpanded = false;
  // Overview dashboard → full map drill-down (which status the map opened on).
  bool _overviewMapOpen = false;
  String _overviewMapFilter = 'all';
  bool _checkedDailyExpiryNudge = false;
  Timer? _autoRefreshTimer;
  // bool _isAutoRefreshing = false;

  /// Positions shown on the overview map. Seeded from the dashboard vehicle
  /// list, then kept fresh by the 4 s position poll. The map reads THIS list
  /// (not dashboardModel directly) so it moves markers between polls; the
  /// dashboard fetch only reconciles the vehicle SET (added/removed devices).
  List<VehicleRecord> _liveVehicles = <VehicleRecord>[];

  /// Live push stream for the fleet map. Null until the first poll tells us
  /// which user to subscribe as.
  SseClient? _sseClient;
  StreamSubscription<SseEvent>? _sseSubscription;

  // Dashboard refresh: every 45 s while foreground, immediate on resume,
  // cancelled when app backgrounded. Slightly longer cadence than the
  // vehicle list (30 s) because the dashboard aggregates more data and
  // updates less critically.
  late final LifecycleRefresh _lifecycle = LifecycleRefresh(
    onRefresh: () async {
      if (!mounted) return;
      await context.read<HomeCubit>().fetchHomeData();
      if (!mounted) return;
      // Geofence evaluation runs after fresh vehicle data lands. Failures
      // inside the service are silent — never blocks the refresh tick.
      final vehicles =
          context.read<HomeCubit>().state.dashboardModel?.data?.vehicleList ??
              <VehicleRecord>[];
      final strings = AppStrings.of(context);
      await GeofenceMonitorService.instance.evaluate(
        vehicles: vehicles,
        entryLabel: strings.t('geofence_entry_alert'),
        exitLabel: strings.t('geofence_exit_alert'),
      );
    },
    interval: const Duration(seconds: 45),
  );

  // Overview-map position poll: every 4 s while foreground, immediate on
  // resume, cancelled when the app is backgrounded (LifecycleRefresh handles
  // that). The onRefresh body additionally no-ops while the Home tab is not
  // the visible tab (IndexedStack disables TickerMode for offstage children),
  // so we never poll for a screen the user isn't looking at.
  late final LifecycleRefresh _mapPoll = LifecycleRefresh(
    onRefresh: _pollLivePositions,
    interval: _mapPollInterval,
  );

  @override
  void initState() {
    super.initState();
    final homeCubit = context.read<HomeCubit>();
    if (homeCubit.state.dashboardModel == null) {
      homeCubit.fetchHomeData();
    }
    // Seed the map from whatever dashboard data we already have (cached from a
    // previous visit) so the first paint isn't empty before the poll lands.
    _liveVehicles =
        homeCubit.state.dashboardModel?.data?.vehicleList ?? <VehicleRecord>[];
    _lifecycle.start();
    _mapPoll.start();
    // // _startAutoRefresh();
    // WidgetsBinding.instance.addPostFrameCallback((_) {
    //   _syncVehicleCareReminders();
    // });
  }

  /// Fetches fresh vehicle positions via the light `vehicleList` path and
  /// merges them into [_liveVehicles]. Foreground-only + active-tab-only, and
  /// fully failure-tolerant: any error is swallowed and the last known
  /// positions are kept on the map (no clear, no user-visible error).
  Future<void> _pollLivePositions() async {
    if (!mounted) return;
    // Skip while the Home tab is offstage in the IndexedStack — TickerMode is
    // disabled for non-visible tabs, so this cheaply gates the poll to the
    // active tab without threading tab state down into the screen.
    if (!TickerMode.valuesOf(context).enabled) return;
    try {
      final result = await _vehicleRepository.fetchVehicles();
      if (!mounted) return;
      _mergeLivePositions(result.data);
      _ensureLiveStream(result);
    } catch (_) {
      // Swallow — keep last positions, never surface an error on the map.
    }
  }

  /// Subscribe the fleet map to the live push stream.
  ///
  /// The vehicle-list and single-vehicle screens have consumed SSE for a while,
  /// but THIS map — the one the operator actually watches — ran on the 4 s poll
  /// alone, so a fix could sit on the server for up to four seconds before the
  /// marker knew about it. The poll stays as the fallback: SSE only ever
  /// overwrites positions, so a dropped stream degrades to exactly the old
  /// behaviour rather than freezing the map.
  void _ensureLiveStream(VehicleListModel result) {
    if (_sseClient != null) return;
    if (result.data.isEmpty) return;
    final userId = result.data.first.userId;
    if (userId <= 0) return;

    // sig: server-computed HMAC, empty while GPS_SSE_SECRET is unarmed.
    _sseClient = SseClient(userId: userId, sig: result.sseSig);
    _sseSubscription = _sseClient!.stream.listen(_onSseEvent);
    _sseClient!.connect();
  }

  void _onSseEvent(SseEvent event) {
    if (event.event != 'vehicle' || !mounted) return;
    final VehicleRecord incoming;
    try {
      incoming = VehicleRecord.fromJson(event.data);
    } catch (_) {
      return;
    }
    if (incoming.id <= 0) return;
    final index = _liveVehicles.indexWhere((v) => v.id == incoming.id);
    if (index < 0) return; // not in the current set — the dashboard adds it
    // Merge the live fields onto the record we have, the way the vehicle and
    // single-track cubits already do — never replace the record. An SSE push
    // carries position, speed, heading, ignition and the fix time; it does not
    // carry the overspeed limit, the type, the icon or the alert counts, so a
    // wholesale swap blanked those and a vehicle filtered by "Overspeed"
    // vanished from the list the moment it moved. The merge also brings the
    // ordering guard, so a late packet cannot walk a marker backwards.
    final merged = _liveVehicles[index].mergeLiveFixFrom(incoming);
    if (identical(merged, _liveVehicles[index])) return; // stale, rejected
    final updated = List<VehicleRecord>.from(_liveVehicles);
    updated[index] = merged;
    setState(() => _liveVehicles = List<VehicleRecord>.unmodifiable(updated));
  }

  /// Swaps in the freshly-polled vehicle records (newest positions/headings)
  /// and reconciles the set — adds freshly-seen devices, drops vanished ones,
  /// preserving the incoming order. When the id SET is unchanged across polls
  /// the map only *moves* markers (cheap re-animation); a changed set triggers
  /// a marker rebuild inside NativeVehicleMap.
  void _mergeLivePositions(List<VehicleRecord> fresh) {
    if (!mounted) return;
    if (_liveVehicles.isEmpty || fresh.isEmpty) {
      setState(() => _liveVehicles = List<VehicleRecord>.unmodifiable(fresh));
      return;
    }
    final byId = <int, VehicleRecord>{
      for (final v in _liveVehicles) v.id: v,
    };
    final merged = fresh.map((incoming) {
      final old = byId[incoming.id];
      if (old == null || old.acceptsLiveFixFrom(incoming)) return incoming;
      return incoming.withLiveFieldsFrom(old);
    }).toList(growable: false);
    setState(() => _liveVehicles = merged);
  }

  /// Reconciles the vehicle SET from a heavy dashboard fetch WITHOUT clobbering
  /// the poll-fresh positions: keeps existing map records for ids still present
  /// (their coords stay as last polled), seeds newly-added devices from the
  /// dashboard, and drops removed ones — all in dashboard order.
  void _syncVehicleSetFromDashboard(List<VehicleRecord> dashboardVehicles) {
    if (!mounted) return;
    if (_liveVehicles.isEmpty) {
      setState(() => _liveVehicles = List<VehicleRecord>.unmodifiable(dashboardVehicles));
      return;
    }
    final byId = <int, VehicleRecord>{
      for (final v in _liveVehicles) v.id: v,
    };
    final reconciled = <VehicleRecord>[
      for (final v in dashboardVehicles) byId[v.id] ?? v,
    ];
    if (_sameVehicleSet(_liveVehicles, reconciled)) {
      return; // set unchanged — leave poll-fresh positions untouched
    }
    setState(() => _liveVehicles = List<VehicleRecord>.unmodifiable(reconciled));
  }

  /// True when both lists hold the same vehicle ids in the same order — the
  /// signal the map uses to decide "move markers" vs "rebuild markers".
  bool _sameVehicleSet(List<VehicleRecord> a, List<VehicleRecord> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  // void _startAutoRefresh() {
  //   _autoRefreshTimer?.cancel();
  //   _autoRefreshTimer = Timer.periodic(_autoRefreshInterval, (_) {
  //     if (!mounted || _isAutoRefreshing) {
  //       return;
  //     }

  //     _isAutoRefreshing = true;
  //     unawaited(_refreshHomeSnapshot());
  //   });
  // }

  // Future<void> _refreshHomeSnapshot() async {
  //   try {
  //     await context.read<HomeCubit>().fetchHomeData();
  //   } finally {
  //     _isAutoRefreshing = false;
  //   }
  // }

  Future<void> _syncVehicleCareReminders() async {
    try {
      final reminders = await _vehicleCareService.collectDueReminders();
      for (final reminder in reminders) {
        await CustomNotificationSoundService().showVehicleCareReminder(
          type: reminder.type.name,
          vehicleId: reminder.vehicleId,
          title: reminder.title,
          body: reminder.body,
        );
        await _vehicleCareService.markReminderSent(reminder);
      }
    } catch (_) {
      // Reminder sync should stay silent and never block the home screen.
    }
  }

  Future<void> _refreshHomeData() async {
    await context.read<HomeCubit>().fetchHomeData();
    await _syncVehicleCareReminders();
  }

  /// Non-irritating recharge reminder: shows at most ONCE per calendar day
  /// when 1+ vehicle plans have expired, never interrupting repeated refreshes.
  Future<void> _maybeShowDailyExpiryPrompt(List<VehicleRecord> vehicles) async {
    if (_checkedDailyExpiryNudge || !mounted || vehicles.isEmpty) return;
    _checkedDailyExpiryNudge = true;

    final expiredVehicles =
        vehicles.where((v) => v.isExpired && v.deviceId > 0).toList();
    if (expiredVehicles.isEmpty) return;

    final now = DateTime.now();
    final todayKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final seenDate = await LocalStorage.readValue('recharge_nudge_date');
    if (seenDate == todayKey || !mounted) return;
    await LocalStorage.setValue('recharge_nudge_date', todayKey);
    if (!mounted) return;

    final strings = AppStrings.of(context);
    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      LucideIcons.wallet,
                      color: Colors.red,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      strings.tf('expired_nudge_title', <String, String>{
                        'n': '${expiredVehicles.length}',
                      }),
                      style: const TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                strings.t('expired_nudge_body'),
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey.shade700,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(sheetCtx),
                      child: Text(strings.t('later')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primaryGreen,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        RechargeSheet.show(context, vehicles: vehicles);
                      },
                      icon: const Icon(LucideIcons.wallet, size: 17),
                      label: Text(
                        defaultTargetPlatform == TargetPlatform.iOS
                            ? 'Request Extension'
                            : strings.t('recharge_now'),
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _sseSubscription?.cancel();
    _sseClient?.close();
    _mapPoll.dispose();
    _lifecycle.dispose();
    super.dispose();
  }

  Map<String, int> calculateStats(List<VehicleRecord> vehicles) {
    int moving = 0;
    int idle = 0;
    int active = 0; // Total with Ignition ON (Moving + Idle)
    int stopped = 0;

    for (final vehicle in vehicles) {
      if (vehicle.engineOn) {
        active++;
        if (vehicle.speed > 5) {
          moving++;
        } else {
          idle++;
        }
      } else {
        stopped++;
      }
    }

    return <String, int>{
      'moving': moving,
      'idle': idle,
      'active': active,
      'stopped': stopped,
      'total': vehicles.length,
    };
  }

  void _initWebView(String url) {
    // Server regenerates the encrypted token in maps_url on every dashboard
    // fetch, so the URL changes each refresh — but the page runs its own AJAX
    // loop, so we load it exactly once and never reload from Flutter.
    if (_loadedUrl.isNotEmpty) {
      return;
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null) {
      return;
    }
    // Tell the web map to render in clean embed mode — hides the desktop
    // bottom Total/Running/Idle/Stopped bar so only the map shows on mobile.
    final embedUri = parsed.replace(
      queryParameters: <String, String>{
        ...parsed.queryParameters,
        'embed': '1',
      },
    );

    _loadedUrl = url;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF0F172A))
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => isLoading = true);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => isLoading = false);
          },
          onWebResourceError: (error) {
            if (mounted && error.isForMainFrame != false) {
              setState(() => isLoading = false);
            }
          },
        ),
      );

    _controller!.loadRequest(embedUri);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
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
          IconButton(
            tooltip: AppStrings.of(context).t('ai_title'),
            icon: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: AppTheme.primaryBlue.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                LucideIcons.sparkles,
                size: 18,
                color: AppTheme.primaryBlue,
              ),
            ),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const FleetAiScreen(),
                ),
              );
            },
          ),
          BlocBuilder<HomeCubit, HomeState>(
            builder: (context, state) {
              final dashboardData = state.dashboardModel?.data;
              final alertsMetaCount = context
                  .watch<AlertsCubit?>()
                  ?.state
                  .alertListModel
                  ?.meta
                  .unreadCount;
              // Prefer live AlertsCubit unread count when loaded so top &
              // bottom badges always show the exact same number.
              final alertCount =
                  alertsMetaCount ?? dashboardData?.unreadAlertCount ?? 0;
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
      drawer: AppDrawer(onSelectTab: widget.onSelectTab, activeTab: 0),
      body: BlocConsumer<HomeCubit, HomeState>(
        // Reconcile the map's vehicle SET whenever a heavy dashboard fetch
        // lands (device added/removed) without clobbering the poll-fresh
        // positions. Deferred to a post-frame callback so we never setState
        // during the build/notification phase.
        listenWhen: (previous, current) =>
            current.dashboardModel?.data?.vehicleList != null,
        listener: (context, state) {
          final dashboardVehicles =
              state.dashboardModel?.data?.vehicleList ?? <VehicleRecord>[];
          final rechargeEnabled =
              state.dashboardModel?.data?.appRechargeEnabled ?? true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _syncVehicleSetFromDashboard(dashboardVehicles);
            if (rechargeEnabled) {
              unawaited(_maybeShowDailyExpiryPrompt(dashboardVehicles));
            }
          });
        },
        builder: (context, state) {
          if (state is HomeLoadingState && state.dashboardModel == null) {
            return const Center(child: CircularProgressIndicator());
          }

          if (state is HomeErrorState && state.dashboardModel == null) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  const Icon(
                    LucideIcons.alertTriangle,
                    color: Colors.red,
                    size: 48,
                  ),
                  const SizedBox(height: 16),
                  CustomText(text: state.message),
                  const SizedBox(height: 16),
                  ElevatedButton(
                    onPressed: _refreshHomeData,
                    child: Text(AppStrings.of(context).t('retry')),
                  ),
                ],
              ),
            );
          }

          final dashboardData = state.dashboardModel?.data;
          final vehicles = dashboardData?.vehicleList ?? <VehicleRecord>[];
          final dashboardMap = dashboardData?.mapsUrl ?? '';
          final mobileMapMode = (dashboardData?.mobileMapMode ?? 'native')
              .toLowerCase();
          // Require a parseable URL — a malformed maps_url must NOT strand the
          // user on the loading placeholder; fall back to the native map.
          final hasWebMap =
              dashboardMap.isNotEmpty && Uri.tryParse(dashboardMap) != null;
          // Map mode comes from the server as mobile_map_mode = 'native' | 'url'
          // (Api.php getMobileMapMode). 'url' => embed the web map in a WebView;
          // 'native' => the in-app MapLibre map. 'webview'/'web' kept as aliases.
          // Fall back to native if web mode is set but no maps URL was provided.
          final wantsWebView =
              (mobileMapMode == 'url' ||
                      mobileMapMode == 'webview' ||
                      mobileMapMode == 'web') &&
                  hasWebMap;
          final useNativeMap = !wantsWebView;

          if (!useNativeMap && dashboardMap.isNotEmpty) {
            _initWebView(dashboardMap);
          }

          // NATIVE mode → the schools' "front look": a full-screen fleet map
          // and nothing else. Tap a vehicle → status-coloured highlight + a
          // details sheet; Track → the full single-vehicle screen. The `url`
          // mode keeps the dashboard below, so both options stay available.
          if (useNativeMap) {
            final liveList = _liveVehicles.isNotEmpty ? _liveVehicles : vehicles;
            final dashStyle =
                context.watch<SettingsCubit>().state.dashboardStyle;
            if (dashStyle == 'cards' && !_overviewMapOpen) {
              return CardsDashboard(
                vehicles: liveList,
                onOpenMap: (filter) => setState(() {
                  _overviewMapOpen = true;
                  _overviewMapFilter = filter;
                }),
                onTrack: _openVehicleDetail,
                onSelectTab: widget.onSelectTab,
              );
            }
            // Overview dashboard (pie) unless the user drilled into the map.
            if (dashStyle == 'overview' && !_overviewMapOpen) {
              return OverviewDashboard(
                vehicles: liveList,
                onOpenMap: (filter) => setState(() {
                  _overviewMapOpen = true;
                  _overviewMapFilter = filter;
                }),
              );
            }
            final fromOverview = dashStyle == 'overview' || dashStyle == 'cards';
            return FleetFullMap(
              vehicles: liveList,
              moveAnimationDuration: _mapMoveDuration,
              mapProvider: dashboardData?.mobileMapProvider ?? 'google',
              emptyTitle: AppStrings.of(context).t('no_vehicles_found'),
              emptySubtitle: AppStrings.of(context).t('connect_device_hint'),
              onTrack: _openVehicleDetail,
              initialFilter: fromOverview ? _overviewMapFilter : 'all',
              onBack: fromOverview
                  ? () => setState(() => _overviewMapOpen = false)
                  : null,
            );
          }

          // Stat tiles read the 4 s live poll (engineOn/speed are carried by
          // those records) so Moving/Idle/Stopped flip within seconds, same
          // as the map. Fall back to the dashboard list before the first poll.
          final stats = calculateStats(
            _liveVehicles.isNotEmpty ? _liveVehicles : vehicles,
          );

          return RefreshIndicator(
            onRefresh: _refreshHomeData,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              children: <Widget>[
                _buildMapSection(
                  // Map positions come from the 4 s live poll (_liveVehicles),
                  // not the 45 s dashboard fetch, so markers glide continuously.
                  // Fall back to the dashboard list before the first poll lands.
                  _liveVehicles.isNotEmpty ? _liveVehicles : vehicles,
                  useNativeMap,
                  dashboardData?.mobileMapProvider ?? 'google',
                ),
                const SizedBox(height: 16),
                _buildModernStats(stats),
                const SizedBox(height: 24),
                _buildQuickActions(context),
                const SizedBox(height: 24),
                _buildRecentActivity(dashboardData?.analytics.recentPanicAlerts ?? []),
                const SizedBox(height: 24),
                if (dashboardData != null)
                  _buildPerformanceOverview(dashboardData.analytics),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Opens the full-screen live-tracking map for a vehicle tapped on the home
  /// map. Mirrors the single-view fullscreen flow (`_openLiveMap`) and passes
  /// the vehicle so the frosted-glass info bar renders. Falls back to a
  /// SnackBar when no live URL is available.
  Future<void> _openVehicleLiveMap(
    BuildContext context,
    VehicleRecord vehicle,
  ) async {
    // Map-mode consistency: in native mode the full-screen is NATIVE too
    // (previously it always opened the web page, breaking the in-app-map
    // promise). Prime the track cubit so the screen has live data + SSE.
    final mode = (context.read<HomeCubit>().state.dashboardModel?.data?.mobileMapMode ??
            'native')
        .toLowerCase();
    if (mode != 'url' && mode != 'webview' && vehicle.imei.isNotEmpty) {
      context.read<SingleTrackCubit>().fetchVehicleTrack(vehicle.imei);
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => NativeLiveMapScreen(title: vehicle.displayName),
        ),
      );
      return;
    }

    final String liveUrl = vehicle.primaryMapUrl.isNotEmpty
        ? vehicle.primaryMapUrl
        : vehicle.googleTrackingUrl;
    final Uri? parsed = liveUrl.isEmpty ? null : Uri.tryParse(liveUrl);

    if (parsed == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppStrings.of(context).t('live_map_unavailable')),
        ),
      );
      return;
    }

    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => VehicleLiveMapScreen(
          title: vehicle.displayName,
          url: liveUrl,
          vehicle: vehicle,
        ),
      ),
    );
  }

  /// Opens the full single-vehicle tracking screen (path replay / live share /
  /// call driver / engine control all live there) for a vehicle picked on the
  /// full-screen fleet map. Primes the track cubit so the screen has live data
  /// + SSE the instant it opens — same path the vehicle list uses.
  void _openVehicleDetail(VehicleRecord vehicle) {
    if (vehicle.imei.isNotEmpty) {
      context.read<SingleTrackCubit>().fetchVehicleTrack(vehicle.imei);
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const VehicleDetailScreen()),
    );
  }

  Widget _buildMapSection(
    List<VehicleRecord> vehicles,
    bool useNativeMap,
    String mapProvider,
  ) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 20,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: <Widget>[
          SizedBox(
            height: MediaQuery.of(context).size.height * (_isMapExpanded ? 0.65 : 0.32),
            child: useNativeMap
                ? (mapProvider.toLowerCase() == 'google'
                    ? GoogleFleetMap(
                        vehicles: vehicles,
                        onVehicleTap: (v) => _openVehicleLiveMap(context, v),
                      )
                    : NativeVehicleMap(
                        vehicles: vehicles,
                        // Glide slightly LONGER than the 4 s poll so the tween
                        // never fully drains before the next update arrives — the
                        // marker is always in motion (re-targets from the current
                        // interpolated point each poll → no move-then-freeze jump).
                        moveAnimationDuration: _mapMoveDuration,
                        emptyTitle: AppStrings.of(context).t('no_vehicles_found'),
                        emptySubtitle: AppStrings.of(context).t('connect_device_hint'),
                        onVehicleTap: (v) => _openVehicleLiveMap(context, v),
                        mapProvider: mapProvider,
                      ))
                : (_controller == null
                    ? _EmptyMapState(title: AppStrings.of(context).t('loading_map'))
                    : WebViewWidget(
                        key: ValueKey<String>(
                          _loadedUrl.isNotEmpty ? _loadedUrl : 'home_web_map',
                        ),
                        controller: _controller!,
                        // Claim ALL touch gestures inside the webview's
                        // bounds before the outer ListView gets a chance.
                        // Without this, a pinch-out motion looks like a
                        // vertical scroll to the parent ListView and gets
                        // stolen mid-gesture — so the map could zoom IN
                        // but never zoom OUT. EagerGestureRecognizer says
                        // "this child wins any conflict with the parent".
                        gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                          Factory<EagerGestureRecognizer>(
                            () => EagerGestureRecognizer(),
                          ),
                        },
                      )),
          ),
          Positioned(
            left: 12,
            top: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color ?? Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.1),
                    blurRadius: 8,
                  )
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.users, size: 18, color: Color(0xFF4A688A)),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${vehicles.length} ${AppStrings.of(context).t('vehicles_count')}',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildMapStatusMini(Colors.green, '${vehicles.where((v) => v.statusKey == 'moving').length} ${AppStrings.of(context).t('status_moving')}'),
                            const SizedBox(width: 8),
                            _buildMapStatusMini(Colors.orange, '${vehicles.where((v) => v.statusKey == 'idle').length} ${AppStrings.of(context).t('status_idle')}'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            right: 12,
            top: 12,
            child: GestureDetector(
              onTap: () => setState(() => _isMapExpanded = !_isMapExpanded),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardTheme.color ?? Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.1),
                      blurRadius: 4,
                    )
                  ],
                ),
                child: Row(
                  children: [
                    Icon(
                      _isMapExpanded ? LucideIcons.minimize2 : LucideIcons.plus,
                      size: 14,
                      color: Colors.green,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _isMapExpanded
                          ? AppStrings.of(context).t('minimize')
                          : AppStrings.of(context).t('live'),
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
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

  Widget _buildMapStatusMini(Color color, String text) {
    return Row(
      children: [
        Container(
          width: 5,
          height: 5,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(fontSize: 10, color: Colors.grey.shade600, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  Widget _buildModernStats(Map<String, int> stats) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color ?? Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 15,
            offset: const Offset(0, 5),
          )
        ],
      ),
      child: Row(
        children: [
          _buildTotalDonut(stats['total']!, stats['active']!),
          const SizedBox(width: 6),
          Expanded(child: _buildStatItem(LucideIcons.car, AppStrings.of(context).t('status_moving'), stats['moving']!, Colors.green)),
          const SizedBox(width: 6),
          Expanded(child: _buildStatItem(LucideIcons.clock, AppStrings.of(context).t('status_idle'), stats['idle']!, Colors.orange)),
          const SizedBox(width: 6),
          Expanded(child: _buildStatItem(LucideIcons.power, AppStrings.of(context).t('status_stopped'), stats['stopped']!, Colors.red)),
          const SizedBox(width: 6),
          Expanded(child: _buildStatItem(LucideIcons.wifi, AppStrings.of(context).t('devices'), stats['total']!, Colors.grey)),
        ],
      ),
    );
  }

  Widget _buildTotalDonut(int total, int active) {
    final activePercentage = total > 0 ? active / total : 0.0;
    return SizedBox(
      width: 65,
      height: 65,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 60,
            height: 60,
            child: CircularProgressIndicator(
              value: activePercentage,
              strokeWidth: 5,
              backgroundColor: Colors.blue.withValues(alpha: 0.1),
              valueColor: AlwaysStoppedAnimation<Color>(
                activePercentage > 0.5 ? Colors.green : Colors.orange,
              ),
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                total.toString(),
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
              ),
              Text(
                AppStrings.of(context).t('total'),
                style: const TextStyle(fontSize: 8, color: Colors.grey, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatItem(IconData icon, String label, int count, Color color) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tileBg = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFFF1F4F8);
    final countColor = isDark ? Colors.white : const Color(0xFF1A1A1A);
    return Container(
      height: 70,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
      decoration: BoxDecoration(
        color: tileBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 14),
          const SizedBox(height: 4),
          Text(
            count.toString(),
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: countColor),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 8, color: Colors.grey.shade500, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickActions(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              AppStrings.of(context).t('quick_actions'),
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: Theme.of(context).colorScheme.onSurface),
            ),
            GestureDetector(
              onTap: () => widget.onSelectTab?.call(1), // Vehicles tab
              child: Text(
                '${AppStrings.of(context).t('view_all')} >',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.blue.shade700),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: GestureDetector(
                onTap: () => widget.onSelectTab?.call(1),
                child: _buildActionBtn(LucideIcons.navigation, AppStrings.of(context).t('track_live'), const Color(0xFFE8F5E9), Colors.green),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: GestureDetector(
                onTap: () => widget.onSelectTab?.call(3), // Reports tab
                child: _buildActionBtn(LucideIcons.barChart, AppStrings.of(context).t('tab_reports'), const Color(0xFFEDE7F6), Colors.purple),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: GestureDetector(
                onTap: () => widget.onSelectTab?.call(2), // Alerts tab
                child: _buildActionBtn(LucideIcons.bell, AppStrings.of(context).t('tab_alerts'), const Color(0xFFFFF3E0), Colors.orange),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildActionBtn(IconData icon, String label, Color bg, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 24),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: Theme.of(context).colorScheme.onSurface),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentActivity(List<DashboardPanicAlert> alerts) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              AppStrings.of(context).t('recent_activity'),
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: Theme.of(context).colorScheme.onSurface),
            ),
            GestureDetector(
              onTap: () => widget.onSelectTab?.call(2), // Alerts tab
              child: Text(
                '${AppStrings.of(context).t('see_all')} >',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.blue.shade700),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (alerts.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: Text(
                AppStrings.of(context).t('no_recent_activity'),
                style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600),
              ),
            ),
          )
        else
          ...alerts.take(3).map((alert) => _buildActivityItem(
                LucideIcons.alertTriangle,
                alert.vehicleLabel,
                alert.message,
                alert.createdAt,
                Colors.orange,
              )),
      ],
    );
  }

  Widget _buildActivityItem(IconData icon, String title, String sub, String time, Color color) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.1), shape: BoxShape.circle),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Theme.of(context).colorScheme.onSurface)),
                Text(sub, style: TextStyle(fontSize: 11, color: Colors.grey.shade600, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          Text(time, style: TextStyle(fontSize: 10, color: Colors.grey.shade500, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  String _shortPerfDate(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]}';
  }

  String _perfDateLabel() {
    final sel = context.read<HomeCubit>().selectedDate;
    if (sel == null || _isSameDay(sel, DateTime.now())) {
      return AppStrings.of(context).t('today');
    }
    return _shortPerfDate(sel);
  }

  Future<void> _pickPerformanceDate() async {
    final cubit = context.read<HomeCubit>();
    final now = DateTime.now();
    final initial = cubit.selectedDate ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(now.year - 1, now.month, now.day),
      lastDate: now,
    );
    if (picked != null && mounted) {
      cubit.fetchHomeData(date: picked);
    }
  }

  Widget _buildPerformanceOverview(DashboardAnalytics analytics) {
    final distanceTrend = analytics.distanceTrend;
    final values = distanceTrend.series.isNotEmpty ? distanceTrend.series.first.data : <double>[];
    final totalDistance = values.isNotEmpty ? values.reduce((a, b) => a + b) : 0.0;

    final spots = <FlSpot>[];
    for (var i = 0; i < values.length; i++) {
      spots.add(FlSpot(i.toDouble(), values[i]));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              AppStrings.of(context).t('performance_overview'),
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: Theme.of(context).colorScheme.onSurface),
            ),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _pickPerformanceDate,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: <Widget>[
                    const Icon(LucideIcons.calendar, size: 14, color: Colors.grey),
                    const SizedBox(width: 6),
                    Text(_perfDateLabel(),
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onSurface)),
                    const Icon(Icons.keyboard_arrow_down, size: 14, color: Colors.grey),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).cardTheme.color ?? Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(AppStrings.of(context).t('total_distance'), style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            totalDistance >= 1000 ? (totalDistance / 1000).toStringAsFixed(1) : totalDistance.toInt().toString(),
                            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900),
                          ),
                          SizedBox(width: 4),
                          Text(
                            totalDistance >= 1000 ? 'km' : 'm',
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.grey),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (values.length >= 2)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: values.last >= values[values.length - 2]
                            ? Colors.green.withValues(alpha: 0.1)
                            : Colors.red.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            values.last >= values[values.length - 2] ? Icons.arrow_upward : Icons.arrow_downward,
                            size: 12,
                            color: values.last >= values[values.length - 2] ? Colors.green : Colors.red,
                          ),
                          Text(
                            ' ${((values.last - values[values.length - 2]).abs() / (values[values.length - 2] == 0 ? 1 : values[values.length - 2]) * 100).toStringAsFixed(0)}%',
                            style: TextStyle(
                              color: values.last >= values[values.length - 2] ? Colors.green : Colors.red,
                              fontWeight: FontWeight.w800,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              if (spots.isEmpty)
                SizedBox(
                  height: 120,
                  child: Center(child: Text(AppStrings.of(context).t('no_distance_data'), style: const TextStyle(fontSize: 12, color: Colors.grey))),
                )
              else
                SizedBox(
                  height: 120,
                  child: LineChart(
                    LineChartData(
                      gridData: const FlGridData(show: false),
                      titlesData: const FlTitlesData(show: false),
                      borderData: FlBorderData(show: false),
                      lineBarsData: [
                        LineChartBarData(
                          spots: spots,
                          isCurved: true,
                          color: AppTheme.primaryBlue,
                          barWidth: 3,
                          dotData: const FlDotData(show: false),
                          belowBarData: BarAreaData(
                            show: true,
                            color: AppTheme.primaryBlue.withValues(alpha: 0.1),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }


  // Widget _buildHeatmapSummary(List<DashboardHeatmapPoint> points) {
  //   return Container(
  //     padding: const EdgeInsets.all(12),
  //     decoration: BoxDecoration(
  //       color: Colors.white,
  //       borderRadius: BorderRadius.circular(12),
  //     ),
  //     child: Column(
  //       crossAxisAlignment: CrossAxisAlignment.start,
  //       children: <Widget>[
  //         Row(
  //           children: <Widget>[
  //             const Text(
  //               'Heatmap Hotspots',
  //               style: TextStyle(
  //                 color: AppTheme.primaryBlue,
  //                 fontWeight: FontWeight.w800,
  //                 fontSize: 16,
  //               ),
  //             ),
  //             const Spacer(),
  //             Text(
  //               '${points.length} points',
  //               style: TextStyle(
  //                 color: Colors.grey.shade600,
  //                 fontWeight: FontWeight.w600,
  //               ),
  //             ),
  //           ],
  //         ),
  //         const SizedBox(height: 12),
  //         if (points.isEmpty)
  //           const Text('No heatmap points found')
  //         else
  //           Wrap(
  //             spacing: 8,
  //             runSpacing: 8,
  //             children: points.take(10).map((point) {
  //               final level = point.hits >= 20
  //                   ? Colors.red
  //                   : point.hits >= 10
  //                   ? Colors.orange
  //                   : AppTheme.primaryBlue;
  //               return Container(
  //                 padding: const EdgeInsets.symmetric(
  //                   horizontal: 10,
  //                   vertical: 8,
  //                 ),
  //                 decoration: BoxDecoration(
  //                   color: level.withValues(alpha: 0.12),
  //                   borderRadius: BorderRadius.circular(8),
  //                 ),
  //                 child: Text(
  //                   '${point.latitude.toStringAsFixed(3)}, ${point.longitude.toStringAsFixed(3)} • ${point.hits}',
  //                   style: TextStyle(
  //                     color: level,
  //                     fontWeight: FontWeight.w700,
  //                     fontSize: 12,
  //                   ),
  //                 ),
  //               );
  //             }).toList(),
  //           ),
  //       ],
  //     ),
  //   );
  // }
}

class _EmptyMapState extends StatelessWidget {
  const _EmptyMapState({required this.title});
  final String title;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardColor = theme.cardColor;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? <Color>[cardColor, theme.scaffoldBackgroundColor]
              : const <Color>[Color(0xFFF8FBFD), Color(0xFFF1F6F3)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: BorderRadius.circular(18),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 12,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: const Icon(
                LucideIcons.map,
                size: 36,
                color: AppTheme.primaryBlue,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

