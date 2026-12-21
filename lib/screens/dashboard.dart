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

  Widget _buildNavItem({
    required int index,
    required IconData activeIcon,
    required IconData inactiveIcon,
    required String label,
    required bool isDark,
    Widget? badge,
  }) {
    final selected = _currentIndex == index;
    final activeColor = isDark ? AppTheme.darkPrimary : AppTheme.primaryBlue;
    final inactiveColor =
        isDark ? Colors.grey.shade400 : const Color(0xFF718096);

    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            if (_currentIndex != index) {
              HapticFeedback.lightImpact();
              _selectTab(index);
            }
          },
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              // Modern top-bar gradient accent indicator
              AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                width: selected ? 28 : 0,
                height: 3,
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  gradient: selected
                      ? const LinearGradient(
                          colors: <Color>[
                            AppTheme.primaryBlue,
                            AppTheme.primaryGreen,
                          ],
                        )
                      : null,
                  borderRadius: const BorderRadius.vertical(
                    bottom: Radius.circular(4),
                  ),
                ),
              ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  gradient: selected
                      ? LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: <Color>[
                            activeColor.withValues(alpha: isDark ? 0.24 : 0.12),
                            AppTheme.primaryGreen
                                .withValues(alpha: isDark ? 0.18 : 0.12),
                          ],
                        )
                      : null,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    AnimatedScale(
                      scale: selected ? 1.12 : 1.0,
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutBack,
                      child: Icon(
                        selected ? activeIcon : inactiveIcon,
                        size: 22,
                        color: selected ? activeColor : inactiveColor,
                      ),
                    ),
                    if (badge != null)
                      Positioned(
                        right: -9,
                        top: -5,
                        child: badge,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 3),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color: selected ? activeColor : inactiveColor,
                    letterSpacing: -0.1,
                  ),
                ),
              ),
              const SizedBox(height: 4),
            ],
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

    return Scaffold(
      body: IndexedStack(index: _currentIndex, children: screens),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).cardTheme.color ??
              (isDark ? AppTheme.darkSurface : Colors.white),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.07),
              blurRadius: 16,
              offset: const Offset(0, -4),
            ),
          ],
          border: Border(
            top: BorderSide(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : const Color(0xFFE8EEF5),
              width: 1,
            ),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: <Widget>[
                _buildNavItem(
                  index: 0,
                  activeIcon: Icons.home_rounded,
                  inactiveIcon: Icons.home_outlined,
                  label: strings.t('tab_home'),
                  isDark: isDark,
                ),
                _buildNavItem(
                  index: 1,
                  activeIcon: Icons.directions_car_filled_rounded,
                  inactiveIcon: Icons.directions_car_outlined,
                  label: strings.t('tab_vehicles'),
                  isDark: isDark,
                ),
                BlocBuilder<AlertsCubit, AlertsState>(
                  builder: (context, alertState) {
                    final unread = alertState.alertListModel?.meta.unreadCount ?? 0;
                    Widget? badge;
                    if (unread > 0) {
                      badge = Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4.5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.red,
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(
                            color: isDark ? AppTheme.darkSurface : Colors.white,
                            width: 1.4,
                          ),
                        ),
                        child: Text(
                          unread > 99 ? '99+' : '$unread',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 8.5,
                            fontWeight: FontWeight.w900,
                            height: 1.1,
                          ),
                        ),
                      );
                    }
                    return _buildNavItem(
                      index: 2,
                      activeIcon: Icons.notifications_rounded,
                      inactiveIcon: Icons.notifications_outlined,
                      label: strings.t('tab_alerts'),
                      isDark: isDark,
                      badge: badge,
                    );
                  },
                ),
                _buildNavItem(
                  index: 3,
                  activeIcon: Icons.analytics_rounded,
                  inactiveIcon: Icons.analytics_outlined,
                  label: strings.t('tab_reports'),
                  isDark: isDark,
                ),
                _buildNavItem(
                  index: 4,
                  activeIcon: Icons.person_rounded,
                  inactiveIcon: Icons.person_outline_rounded,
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
