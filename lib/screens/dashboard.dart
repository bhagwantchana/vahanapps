import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_state.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/screens/home_screen.dart';
import 'package:fleet_monitor/screens/profile_screen.dart';
import 'package:fleet_monitor/screens/reports_screen.dart';
import 'package:fleet_monitor/screens/vehicle_list.dart';
import 'package:fleet_monitor/services/local_notification.dart';
import 'package:fleet_monitor/widgets/alerts_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons/lucide_icons.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, this.initialIndex = 0});

  static const String routeName = 'dashboard_screen';

  final int initialIndex;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late int _currentIndex;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(0, 4).toInt();
    // Dashboard is only reachable post-auth (splash biometric pass or fresh
    // login) — open the notification deep-link gate and flush any payload
    // stashed by a terminated-state tap. Post-frame so the flush navigates on
    // a settled stack (splash's pushReplacement has already run).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      CustomNotificationSoundService().markLaunchGateOpen();
    });
  }

  void _selectTab(int index) {
    if (!mounted) {
      return;
    }
    setState(() => _currentIndex = index);
  }

  // Exact dashboard-matched palette:
  // - Inactive tabs match AppBar & card primary blue (AppTheme.primaryBlue)
  // - Active glass pill matches the dashboard status green (#4CAF50) & logo green
  static const Color _glassGreenTop = Color(0xFF5CC25F);
  static const Color _glassGreenMid = Color(0xFF47B04B);
  static const Color _glassGreenBottom = Color(0xFF3A9E3E);

  Widget _buildNavItem({
    required int index,
    required IconData icon,
    required String label,
    required bool isDark,
    Widget? badge,
  }) {
    final selected = _currentIndex == index;
    final inactiveColor = isDark
        ? Colors.grey.shade300
        : AppTheme.primaryBlue.withValues(alpha: 0.78);

    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 4.5),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              if (_currentIndex != index) {
                HapticFeedback.selectionClick();
                _selectTab(index);
              }
            },
            splashColor: _glassGreenMid.withValues(alpha: 0.12),
            highlightColor: Colors.transparent,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                gradient: selected
                    ? const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[
                          _glassGreenTop,
                          _glassGreenMid,
                          _glassGreenBottom,
                        ],
                      )
                    : null,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: selected
                      ? Colors.white.withValues(alpha: 0.40)
                      : Colors.transparent,
                  width: 1,
                ),
                boxShadow: selected
                    ? <BoxShadow>[
                        BoxShadow(
                          color: _glassGreenBottom.withValues(
                            alpha: isDark ? 0.34 : 0.22,
                          ),
                          blurRadius: 11,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 6.5, horizontal: 4),
                decoration: selected
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(15),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const <double>[0.0, 0.45, 1.0],
                          colors: <Color>[
                            Colors.white.withValues(alpha: 0.22),
                            Colors.white.withValues(alpha: 0.04),
                            Colors.transparent,
                          ],
                        ),
                      )
                    : null,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Stack(
                      clipBehavior: Clip.none,
                      children: <Widget>[
                        AnimatedScale(
                          scale: selected ? 1.05 : 1.0,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          child: Icon(
                            icon,
                            size: 19,
                            color: selected ? Colors.white : inactiveColor,
                          ),
                        ),
                        if (badge != null)
                          Positioned(
                            right: -2,
                            top: -2,
                            child: badge,
                          ),
                      ],
                    ),
                    const SizedBox(height: 3.5),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 10.8,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w600,
                          color: selected ? Colors.white : inactiveColor,
                          letterSpacing: 0.0,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screens = <Widget>[
      HomeScreen(onSelectTab: _selectTab),
      VehicleListWidget(onSelectTab: _selectTab),
      AlertsScreen(onSelectTab: _selectTab),
      ReportsScreen(onSelectTab: _selectTab),
      ProfileScreen(onSelectTab: _selectTab),
    ];

    final strings = AppStrings.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor = Theme.of(context).cardTheme.color ??
        (isDark ? AppTheme.darkSurface : Colors.white);

    return Scaffold(
      body: IndexedStack(index: _currentIndex, children: screens),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: surfaceColor,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: isDark
                  ? Colors.black.withValues(alpha: 0.4)
                  : const Color(0xFF0D253F).withValues(alpha: 0.06),
              blurRadius: 18,
              offset: const Offset(0, -4),
            ),
          ],
          border: Border(
            top: BorderSide(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : AppTheme.primaryBlue.withValues(alpha: 0.12),
              width: 1,
            ),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 3, 6, 3),
            child: Row(
              children: <Widget>[
                _buildNavItem(
                  index: 0,
                  icon: LucideIcons.home,
                  label: strings.t('tab_home'),
                  isDark: isDark,
                ),
                _buildNavItem(
                  index: 1,
                  icon: LucideIcons.car,
                  label: strings.t('tab_vehicles'),
                  isDark: isDark,
                ),
                BlocBuilder<AlertsCubit, AlertsState>(
                  builder: (context, alertState) {
                    final unread =
                        alertState.alertListModel?.meta.unreadCount ?? 0;
                    Widget? badge;
                    if (unread > 0) {
                      badge = Container(
                        width: 8.5,
                        height: 8.5,
                        decoration: BoxDecoration(
                          color: AppColors.red,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _currentIndex == 2
                                ? Colors.white
                                : surfaceColor,
                            width: 1.5,
                          ),
                        ),
                      );
                    }
                    return _buildNavItem(
                      index: 2,
                      icon: LucideIcons.bell,
                      label: strings.t('tab_alerts'),
                      isDark: isDark,
                      badge: badge,
                    );
                  },
                ),
                _buildNavItem(
                  index: 3,
                  icon: LucideIcons.barChart2,
                  label: strings.t('tab_reports'),
                  isDark: isDark,
                ),
                _buildNavItem(
                  index: 4,
                  icon: LucideIcons.user,
                  label: strings.t('tab_profile'),
                  isDark: isDark,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
