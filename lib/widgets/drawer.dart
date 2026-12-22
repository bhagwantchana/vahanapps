import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/constant/preferences_key.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/auth_cubit/auth_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_cubit.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_state.dart';
import 'package:fleet_monitor/cubits/single_track_cubit/single_track_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_state.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/screens/assigned_vehicle_maintenance_screen.dart';
import 'package:fleet_monitor/screens/dashboard.dart';
import 'package:fleet_monitor/screens/fleet_ai_screen.dart';
import 'package:fleet_monitor/screens/geofence_screen.dart';
import 'package:fleet_monitor/screens/login_screen.dart';
import 'package:fleet_monitor/screens/sub_users_screen.dart';
import 'package:fleet_monitor/screens/subscriptions_screen.dart';
import 'package:fleet_monitor/screens/trip_replay_screen.dart';
import 'package:fleet_monitor/screens/web_page_screen.dart';
import 'package:fleet_monitor/widgets/app_logo.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';

bool get _isDrawerTest =>
    WidgetsBinding.instance.runtimeType.toString().contains('Test');

TextStyle _drawerDisplay({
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
  return _isDrawerTest ? base : GoogleFonts.plusJakartaSans(textStyle: base);
}

TextStyle _drawerBody({
  required double fontSize,
  FontWeight fontWeight = FontWeight.w500,
  Color? color,
  double? letterSpacing,
  double? height,
}) {
  final base = TextStyle(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    height: height,
  );
  return _isDrawerTest ? base : GoogleFonts.inter(textStyle: base);
}

class AppDrawer extends StatefulWidget {
  const AppDrawer({
    super.key,
    this.onSelectTab,
    this.activeTab,
  });

  final ValueChanged<int>? onSelectTab;
  final int? activeTab;

  @override
  State<AppDrawer> createState() => _AppDrawerState();
}

class _AppDrawerState extends State<AppDrawer> {
  // Exact same emerald glass active gradient approved on the bottom menu bar.
  static const Color _glassGreenTop = Color(0xFF5CC25F);
  static const Color _glassGreenMid = Color(0xFF47B04B);
  static const Color _glassGreenBottom = Color(0xFF3A9E3E);

  bool _isPrimaryUser = false;

  @override
  void initState() {
    super.initState();
    _loadRoleAndEnsureData();
  }

  Future<void> _loadRoleAndEnsureData() async {
    try {
      final raw = await LocalStorage.readValue(PreferencesKey.isSubUser);
      if (mounted) {
        setState(() => _isPrimaryUser = raw != '1');
      }
    } catch (_) {}

    if (!mounted) return;
    try {
      final profileCubit = context.read<ProfileCubit>();
      if (profileCubit.state.userProfileModel == null &&
          profileCubit.state is! ProfileLoadingState) {
        profileCubit.fetchProfile();
      }
    } catch (_) {}

    try {
      final vehicleCubit = context.read<VehicleCubit>();
      if (vehicleCubit.state.vechileListModel == null &&
          vehicleCubit.state is! VehicleLoadingState) {
        vehicleCubit.fetchVehicles();
      }
    } catch (_) {}
  }

  void _goToTab(BuildContext context, int tabIndex) {
    HapticFeedback.selectionClick();
    Navigator.pop(context);
    if (widget.onSelectTab != null) {
      widget.onSelectTab!(tabIndex);
      return;
    }
    Navigator.pushNamedAndRemoveUntil(
      context,
      DashboardScreen.routeName,
      (route) => false,
      arguments: tabIndex,
    );
  }

  void _pushScreen(BuildContext context, Widget screen) {
    HapticFeedback.selectionClick();
    Navigator.pop(context);
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => screen),
    );
  }

  Future<void> _confirmAndLogout(BuildContext context) async {
    final strings = AppStrings.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogCtx) => AlertDialog(
            backgroundColor: Theme.of(context).cardTheme.color ??
                (isDark ? AppTheme.darkSurface : Colors.white),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Text(
              strings.t('logout'),
              style: _drawerDisplay(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : const Color(0xFF0F172A),
              ),
            ),
            content: Text(
              'Are you sure you want to sign out of your VahanConnect account?',
              style: _drawerBody(
                fontSize: 13.5,
                fontWeight: FontWeight.w400,
                height: 1.4,
                color: isDark ? Colors.white70 : const Color(0xFF475569),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, false),
                child: Text(
                  strings.t('cancel'),
                  style: _drawerBody(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF64748B),
                  ),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.red,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => Navigator.pop(dialogCtx, true),
                child: Text(
                  strings.t('logout'),
                  style: _drawerDisplay(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmed || !context.mounted) return;
    await _logout(context);
  }

  Future<void> _logout(BuildContext context) async {
    final vehicleCubit = context.read<VehicleCubit>();
    final trackCubit = context.read<SingleTrackCubit>();
    final homeCubit = context.read<HomeCubit>();
    final alertsCubit = context.read<AlertsCubit>();
    final profileCubit = context.read<ProfileCubit>();
    final authCubit = context.read<AuthCubit>();
    await vehicleCubit.reset();
    await trackCubit.reset();
    homeCubit.reset();
    alertsCubit.reset();
    profileCubit.reset();
    await authCubit.signOut();
    if (!context.mounted) return;
    Navigator.popUntil(context, (route) => route.isFirst);
    Navigator.pushReplacementNamed(context, LoginScreen.routeName);
  }

  String _initialsFor(String fullName) {
    final parts = fullName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'VC';
    if (parts.length == 1) {
      return parts.first.substring(0, 1).toUpperCase();
    }
    return '${parts.first.substring(0, 1)}${parts.last.substring(0, 1)}'
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceBg = isDark ? AppTheme.darkSurface : Colors.white;
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : const Color(0xFFEEF2F6);

    final vehicles = context
            .watch<VehicleCubit?>()
            ?.state
            .vechileListModel
            ?.data ??
        const <VehicleRecord>[];

    var expiringCount = 0;
    for (final v in vehicles) {
      if (v.showExpiryBadge) {
        expiringCount++;
      }
    }

    return Drawer(
      width: 302,
      elevation: 12,
      backgroundColor: surfaceBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(24)),
      ),
      child: Column(
        children: <Widget>[
          _buildCleanBrandHeader(
            context,
            strings: strings,
            isDark: isDark,
          ),
          Divider(height: 1, thickness: 1, color: dividerColor),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
              children: <Widget>[
                _buildSectionLabel('OVERVIEW', isDark),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.home,
                  title: strings.t('dashboard'),
                  selected: widget.activeTab == 0,
                  onTap: () => _goToTab(context, 0),
                ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.car,
                  title: strings.t('tab_vehicles'),
                  selected: widget.activeTab == 1,
                  trailing: vehicles.isNotEmpty
                      ? _buildCountPill(
                          '${vehicles.length}',
                          selected: widget.activeTab == 1,
                          isDark: isDark,
                        )
                      : null,
                  onTap: () => _goToTab(context, 1),
                ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.barChart2,
                  title: strings.t('tab_reports'),
                  selected: widget.activeTab == 3,
                  onTap: () => _goToTab(context, 3),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Divider(height: 1, thickness: 1, color: dividerColor),
                ),
                _buildSectionLabel('FLEET TOOLS', isDark),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.sparkles,
                  title: strings.t('ai_title'),
                  accentIconColor: const Color(0xFF3AA640),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF47B04B).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'AI',
                      style: _drawerDisplay(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF2E9D38),
                      ),
                    ),
                  ),
                  onTap: () => _pushScreen(context, const FleetAiScreen()),
                ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.playCircle,
                  title: strings.t('trip_replay'),
                  onTap: () => _pushScreen(context, const TripReplayScreen()),
                ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.mapPin,
                  title: strings.t('geofence_zones'),
                  onTap: () => _pushScreen(context, const GeofenceScreen()),
                ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.wrench,
                  title: strings.t('drawer_vehicle_care'),
                  onTap: () => _pushScreen(
                    context,
                    const AssignedVehicleMaintenanceScreen(),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Divider(height: 1, thickness: 1, color: dividerColor),
                ),
                _buildSectionLabel('ACCOUNT & SUPPORT', isDark),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.shieldCheck,
                  title: strings.t('subscriptions_title'),
                  trailing: expiringCount > 0
                      ? Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7.5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.red.withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$expiringCount due',
                            style: _drawerDisplay(
                              fontSize: 10.2,
                              fontWeight: FontWeight.w700,
                              color: AppColors.red,
                            ),
                          ),
                        )
                      : null,
                  onTap: () =>
                      _pushScreen(context, const SubscriptionsScreen()),
                ),
                if (_isPrimaryUser)
                  _buildMenuItem(
                    context,
                    icon: LucideIcons.users,
                    title: 'Manage Sub-Users',
                    onTap: () => _pushScreen(context, const SubUsersScreen()),
                  ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.settings,
                  title: strings.t('profile'),
                  selected: widget.activeTab == 4,
                  onTap: () => _goToTab(context, 4),
                ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.headphones,
                  title: 'Help & Support',
                  onTap: () => _pushScreen(
                    context,
                    const WebPageScreen(
                      title: 'Help & Support',
                      url: 'https://vahanconnect.com/support',
                    ),
                  ),
                ),
                _buildMenuItem(
                  context,
                  icon: LucideIcons.shield,
                  title: strings.t('privacy_policy'),
                  onTap: () => _pushScreen(
                    context,
                    WebPageScreen(
                      title: strings.t('privacy_policy'),
                      url: 'https://vahanconnect.com/privacy-policy',
                    ),
                  ),
                ),
              ],
            ),
          ),
          _buildMinimalFooter(context, strings, dividerColor),
        ],
      ),
    );
  }

  /// Light, airy top header matching the dashboard's crisp white AppBar — no
  /// heavy dark-blue block. Shows the VahanConnect logo + close button, a soft
  /// frosted profile card, and subtle pastel live-fleet pills.
  Widget _buildCleanBrandHeader(
    BuildContext context, {
    required AppStrings strings,
    required bool isDark,
  }) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: isDark
            ? null
            : LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: <Color>[
                  const Color(0xFF47B04B).withValues(alpha: 0.06),
                  Colors.white,
                ],
              ),
        color: isDark ? AppTheme.darkSurface : null,
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: AppLogo(),
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => Navigator.pop(context),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.07)
                            : const Color(0xFFF3F6FA),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        LucideIcons.x,
                        size: 16,
                        color: isDark
                            ? Colors.white70
                            : const Color(0xFF64748B),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              BlocBuilder<ProfileCubit, ProfileState>(
                builder: (context, state) {
                  final user = state.userProfileModel?.data;
                  final fullName = (user?.fullName.trim().isNotEmpty ?? false)
                      ? user!.fullName.trim()
                      : strings.t('fleet_user');
                  final subtitle = (user?.phone.trim().isNotEmpty ?? false)
                      ? user!.phone.trim()
                      : (user?.email.trim() ?? '');
                  final hasAvatar = user?.avatarUrl.trim().isNotEmpty ?? false;

                  return Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _goToTab(context, 4),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(11, 10, 11, 10),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.05)
                              : const Color(0xFFF6F9FC),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.08)
                                : const Color(0xFFE6EDF5),
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: hasAvatar
                                    ? null
                                    : const LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: <Color>[
                                          _glassGreenTop,
                                          _glassGreenBottom,
                                        ],
                                      ),
                                image: hasAvatar
                                    ? DecorationImage(
                                        image: NetworkImage(user!.avatarUrl),
                                        fit: BoxFit.cover,
                                      )
                                    : null,
                              ),
                              alignment: Alignment.center,
                              child: hasAvatar
                                  ? null
                                  : Text(
                                      _initialsFor(fullName),
                                      style: _drawerDisplay(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    fullName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: _drawerDisplay(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.2,
                                      color: isDark
                                          ? Colors.white
                                          : const Color(0xFF0F172A),
                                    ),
                                  ),
                                  if (subtitle.isNotEmpty) ...<Widget>[
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: _drawerBody(
                                        fontSize: 11.8,
                                        fontWeight: FontWeight.w400,
                                        color: isDark
                                            ? Colors.white60
                                            : const Color(0xFF64748B),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            Icon(
                              LucideIcons.chevronRight,
                              size: 16,
                              color: isDark
                                  ? Colors.white38
                                  : const Color(0xFF94A3B8),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionLabel(String text, bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
      child: Text(
        text,
        style: _drawerDisplay(
          fontSize: 10.2,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.9,
          color: isDark ? Colors.white38 : const Color(0xFF94A3B8),
        ),
      ),
    );
  }

  Widget _buildCountPill(
    String text, {
    required bool selected,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: selected
            ? Colors.white.withValues(alpha: 0.22)
            : (isDark
                ? Colors.white.withValues(alpha: 0.08)
                : const Color(0xFFF1F5F9)),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: _drawerDisplay(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: selected
              ? Colors.white
              : (isDark ? Colors.white70 : const Color(0xFF475569)),
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _buildMenuItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required VoidCallback onTap,
    bool selected = false,
    Color? accentIconColor,
    Widget? trailing,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final iconColor = selected
        ? Colors.white
        : (accentIconColor ??
            (isDark
                ? Colors.white70
                : AppTheme.primaryBlue.withValues(alpha: 0.82)));
    final textColor = selected
        ? Colors.white
        : (isDark ? Colors.white : const Color(0xFF1E293B));

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          splashColor: _glassGreenMid.withValues(alpha: 0.10),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10.5),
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
              borderRadius: BorderRadius.circular(13),
              border: selected
                  ? Border.all(
                      color: Colors.white.withValues(alpha: 0.35),
                      width: 1,
                    )
                  : null,
              boxShadow: selected
                  ? <BoxShadow>[
                      BoxShadow(
                        color: _glassGreenBottom.withValues(alpha: 0.22),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              children: <Widget>[
                Icon(icon, size: 19, color: iconColor),
                const SizedBox(width: 13),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _drawerBody(
                      fontSize: 13.8,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      letterSpacing: -0.1,
                      color: textColor,
                    ),
                  ),
                ),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: 8),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMinimalFooter(
    BuildContext context,
    AppStrings strings,
    Color dividerColor,
  ) {
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: dividerColor)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _confirmAndLogout(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: <Widget>[
                    const Icon(
                      LucideIcons.logOut,
                      size: 18,
                      color: Color(0xFFDC2626),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      strings.t('logout'),
                      style: _drawerBody(
                        fontSize: 13.8,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFFDC2626),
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
}
