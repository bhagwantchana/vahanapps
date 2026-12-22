import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:fleet_monitor/constant/api.dart';
import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/constant/preferences_key.dart';
import 'package:fleet_monitor/networks/network_api.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/auth_cubit/auth_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/single_track_cubit/single_track_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_cubit.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_state.dart';
import 'package:fleet_monitor/cubits/settings_cubit/settings_cubit.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/repositorys/device_health_repository.dart';
import 'package:fleet_monitor/screens/device_health_screen.dart';
import 'package:fleet_monitor/screens/login_screen.dart';
import 'package:fleet_monitor/services/local_notification.dart';
import 'package:fleet_monitor/screens/web_page_screen.dart';
import 'package:fleet_monitor/services/biometric_auth_service.dart';
import 'package:fleet_monitor/services/force_update_service.dart';
import 'package:fleet_monitor/services/voice_announcer.dart';
import 'package:fleet_monitor/widgets/app_logo.dart';
import 'package:fleet_monitor/widgets/custom_text.dart';
import 'package:fleet_monitor/widgets/drawer.dart';
import 'package:fleet_monitor/widgets/help_sport.dart';
import 'package:fleet_monitor/widgets/profile_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:fleet_monitor/services/data_saver.dart';
import 'package:fleet_monitor/services/trip_live_card.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, this.onSelectTab, this.isStudent = false});

  /// Lets the shared drawer switch dashboard tabs from this screen.
  final ValueChanged<int>? onSelectTab;

  /// Locked "student" sub-user mode: no sidebar drawer (which would expose
  /// Dashboard/Vehicles/etc. with no way back), a plain back button instead of
  /// the hamburger, and no Account Settings section. Everything else (name,
  /// security, preferences) stays.
  final bool isStudent;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _biometricEnabled = false;
  bool _biometricSupported = false;
  bool _tripLiveEnabled = false;
  bool _biometricBusy = false;
  bool _voiceAlerts = false; // opt-in — mirrors VoiceAnnouncer's default
  int? _deviceHealthNeeds; // null until the first fetch lands
  String _appVersion = '';

  @override
  void initState() {
    super.initState();
    final cubit = context.read<ProfileCubit>();
    if (cubit.state.userProfileModel == null) {
      cubit.fetchProfile();
    }
    _loadBiometricState();
    _loadVoiceAlertsState();
    if (!widget.isStudent) {
      _loadDeviceHealthBadge();
    }
    _loadAppVersion();
  }

  Future<void> _loadAppVersion() async {
    final version = await ForceUpdateService.currentVersion();
    if (!mounted || version.isEmpty) return;
    setState(() => _appVersion = version);
  }

  Future<void> _loadVoiceAlertsState() async {
    final enabled = await VoiceAnnouncer.instance.isEnabled();
    if (!mounted) return;
    setState(() => _voiceAlerts = enabled);
  }

  Future<void> _loadBiometricState() async {
    final enabled = await BiometricAuthService.isEnabled();
    final supported = await BiometricAuthService.isSupported();
    final tripLive = await TripLiveCard.instance.isEnabled();
    if (!mounted) {
      return;
    }
    setState(() {
      _biometricEnabled = enabled;
      _biometricSupported = supported;
      _tripLiveEnabled = tripLive;
    });
  }

  Future<void> _toggleBiometricLogin(bool enabled) async {
    if (_biometricBusy) {
      return;
    }

    if (!enabled) {
      await BiometricAuthService.setEnabled(false);
      if (!mounted) {
        return;
      }
      setState(() => _biometricEnabled = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppStrings.of(context).t('biometric_disabled'))));
      return;
    }

    if (!_biometricSupported) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppStrings.of(context).t('biometric_unavailable')),
        ),
      );
      return;
    }

    setState(() => _biometricBusy = true);
    final authenticated = await BiometricAuthService.authenticate(
      reason: 'Confirm your identity to enable biometric login',
    );
    if (!mounted) {
      return;
    }

    if (authenticated) {
      await BiometricAuthService.setEnabled(true);
      // setEnabled is async — re-check mounted before touching context.
      if (!mounted) return;
      setState(() => _biometricEnabled = true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppStrings.of(context).t('biometric_enabled'))));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.of(context).t('biometric_cancelled'))),
      );
    }

    if (mounted) {
      setState(() => _biometricBusy = false);
    }
  }

  Future<void> _showDeleteAccountDialog() async {
    final passwordCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final canUseBio = _biometricEnabled && _biometricSupported;
    bool submitting = false;
    String? errorText;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            Future<void> submit({required bool viaBiometric}) async {
              if (submitting) return;
              if (viaBiometric) {
                final ok = await BiometricAuthService.authenticate(
                  reason: 'Confirm account deletion request',
                );
                if (!ok) return;
              } else if (passwordCtrl.text.trim().isEmpty) {
                setDialogState(() {
                  errorText = 'Please enter your current password.';
                });
                return;
              }

              setDialogState(() {
                submitting = true;
                errorText = null;
              });

              try {
                final token =
                    await LocalStorage.readValue(PreferencesKey.token) ?? '';
                final res = await NetworkApi().sendRequest.post<dynamic>(
                  AppUrl.requestAccountDeletion,
                  data: FormData.fromMap(<String, dynamic>{
                    if (!viaBiometric) 'password': passwordCtrl.text.trim(),
                    'biometric_confirmed': viaBiometric ? '1' : '0',
                    'reason': reasonCtrl.text.trim(),
                  }),
                  options: NetworkApi.buildOptions(authToken: token),
                );
                final raw = res.data;
                final flag = raw is Map ? (raw['flag'] ?? 0) : 0;
                final msg = raw is Map && raw['message'] != null
                    ? raw['message'].toString()
                    : 'Account deletion request submitted.';
                if (flag == 1 || flag == '1') {
                  final simulated = raw is Map &&
                      raw['data'] is Map &&
                      (raw['data']['simulated'] == 1 ||
                          raw['data']['simulated'] == '1');
                  if (dialogCtx.mounted) Navigator.of(dialogCtx).pop();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(msg),
                      backgroundColor: AppTheme.primaryGreen,
                    ),
                  );
                  if (!simulated) {
                    await _logout();
                  }
                } else {
                  setDialogState(() {
                    submitting = false;
                    errorText = msg;
                  });
                }
              } catch (e) {
                setDialogState(() {
                  submitting = false;
                  errorText = NetworkApi.parseError(e);
                });
              }
            }

            return AlertDialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              title: const Row(
                children: <Widget>[
                  Icon(Icons.warning_amber_rounded, color: AppColors.red),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Delete Account',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'Your profile, credentials, alerts, and personal data will be queued for permanent removal within 30 days.',
                      style: TextStyle(fontSize: 13, height: 1.4),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: passwordCtrl,
                      obscureText: true,
                      enabled: !submitting,
                      decoration: InputDecoration(
                        labelText: 'Current Password',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: reasonCtrl,
                      enabled: !submitting,
                      maxLines: 2,
                      decoration: InputDecoration(
                        labelText: 'Reason (optional)',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    if (errorText != null) ...<Widget>[
                      const SizedBox(height: 10),
                      Text(
                        errorText!,
                        style: const TextStyle(
                          color: AppColors.red,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed:
                      submitting ? null : () => Navigator.of(dialogCtx).pop(),
                  child: const Text('Cancel'),
                ),
                if (canUseBio)
                  OutlinedButton.icon(
                    onPressed: submitting
                        ? null
                        : () => submit(viaBiometric: true),
                    icon: const Icon(Icons.fingerprint_rounded, size: 17),
                    label: const Text('Biometric'),
                  ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.red,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: submitting
                      ? null
                      : () => submit(viaBiometric: false),
                  child: submitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Confirm Delete'),
                ),
              ],
            );
          },
        );
      },
    );
    passwordCtrl.dispose();
    reasonCtrl.dispose();
  }

  Future<void> _logout() async {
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
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
            ),
            content: const Text(
              'Are you sure you want to sign out of this account?',
              style: TextStyle(fontSize: 13.5, height: 1.4),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, false),
                child: Text(strings.t('cancel')),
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
                child: Text(strings.t('logout')),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    // Capture cubits synchronously, then stop the live SSE streams before
    // clearing the session — the root-scoped cubits otherwise keep streaming
    // the old user and block the next user from reconnecting until restart.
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
    if (!mounted) {
      return;
    }
    Navigator.popUntil(context, (route) => route.isFirst);
    Navigator.pushReplacementNamed(context, LoginScreen.routeName);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final mutedText = isDark ? Colors.grey.shade400 : const Color(0xFF64748B);
    const brandGreen = Color(0xFF2E9D38);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      drawer: widget.isStudent
          ? null
          : AppDrawer(onSelectTab: widget.onSelectTab, activeTab: 4),
      appBar: AppBar(
        elevation: 0,
        title: const AppLogo(),
        leading: widget.isStudent
            ? IconButton(
                icon: const Icon(LucideIcons.chevronLeft),
                onPressed: () => Navigator.of(context).pop(),
              )
            : Builder(
                builder: (context) => IconButton(
                  icon: const Icon(LucideIcons.menu),
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: IconButton(
              tooltip: 'Sign Out',
              onPressed: _logout,
              icon: Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: AppColors.red.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  LucideIcons.logOut,
                  size: 17,
                  color: AppColors.red,
                ),
              ),
            ),
          ),
        ],
      ),
      body: BlocBuilder<ProfileCubit, ProfileState>(
        builder: (context, state) {
          if (state is ProfileLoadingState && state.userProfileModel == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (state is ProfileErrorState && state.userProfileModel == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      LucideIcons.cloudOff,
                      size: 46,
                      color: Colors.grey.shade400,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Could not load your profile',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      state.message,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: mutedText, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: () =>
                          context.read<ProfileCubit>().fetchProfile(),
                      icon: const Icon(LucideIcons.refreshCw, size: 16),
                      label: Text(AppStrings.of(context).t('retry')),
                    ),
                  ],
                ),
              ),
            );
          }

          final userData = state.userProfileModel?.data;
          if (userData == null) {
            return Center(
              child: CustomText(
                text: AppStrings.of(context).t('no_profile_found'),
              ),
            );
          }

          final strings = AppStrings.of(context);
          final displayName = userData.fullName.trim().isEmpty
              ? strings.t('fleet_user')
              : userData.fullName.trim();
          final contactSub = userData.phone.trim().isNotEmpty
              ? userData.phone.trim()
              : userData.email.trim();

          return ListView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: <Widget>[
              // ── Executive Hero Profile Banner ─────────────────────────────
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      Color(0xFF0D253F),
                      Color(0xFF1B3B6F),
                      AppTheme.primaryBlue,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: const Color(0xFF0D253F).withValues(alpha: 0.25),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 60,
                      height: 60,
                      padding: const EdgeInsets.all(2.5),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.45),
                          width: 1.5,
                        ),
                      ),
                      child: CircleAvatar(
                        backgroundColor: Colors.white.withValues(alpha: 0.14),
                        backgroundImage: userData.avatarUrl.isNotEmpty
                            ? CachedNetworkImageProvider(userData.avatarUrl)
                            : null,
                        child: userData.avatarUrl.isEmpty
                            ? Text(
                                displayName[0].toUpperCase(),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                ),
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 17.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.3,
                            ),
                          ),
                          if (contactSub.isNotEmpty) ...<Widget>[
                            const SizedBox(height: 3),
                            Text(
                              contactSub,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                          if (userData.email.trim().isNotEmpty &&
                              userData.phone.trim().isNotEmpty) ...<Widget>[
                            const SizedBox(height: 2),
                            Text(
                              userData.email.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.62),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (!widget.isStudent) ...<Widget>[
                      const SizedBox(width: 8),
                      Material(
                        color: Colors.white.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => const ProfileWidget(),
                              ),
                            );
                          },
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.25),
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  LucideIcons.userCog,
                                  size: 14,
                                  color: Colors.white,
                                ),
                                SizedBox(width: 5),
                                Text(
                                  'Edit',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // ── Section 1: Account & Security ─────────────────────────────
              if (!widget.isStudent || _biometricSupported) ...<Widget>[
                _sectionHeader(
                  widget.isStudent
                      ? strings.t('security')
                      : '${strings.t('account_settings')} & ${strings.t('security')}',
                ),
                _buildSettingsGroup(<Widget>[
                  if (!widget.isStudent)
                    _settingsItem(
                      LucideIcons.user,
                      strings.t('view_edit_profile'),
                      strings.t('change_basic_info'),
                      accentColor: AppTheme.primaryBlue,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const ProfileWidget(initialTab: 0),
                          ),
                        );
                      },
                    ),
                  if (!widget.isStudent)
                    _settingsItem(
                      LucideIcons.keyRound,
                      'Change Password',
                      'Update your account login password',
                      accentColor: AppTheme.primaryBlue,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const ProfileWidget(initialTab: 1),
                          ),
                        );
                      },
                    ),
                  if (!widget.isStudent || _biometricSupported)
                    _settingsSwitch(
                      LucideIcons.shieldCheck,
                      strings.t('biometric_login'),
                      _biometricSupported
                          ? strings.t('biometric_login_subtitle')
                          : strings.t('biometric_unsupported'),
                      accentColor: brandGreen,
                      value: _biometricEnabled,
                      enabled: _biometricSupported && !_biometricBusy,
                      onChanged: _toggleBiometricLogin,
                    ),
                  if (!widget.isStudent) _buildDeviceHealthTile(),
                ]),
                const SizedBox(height: 18),
              ],

              // ── Section 2: Preferences & Experience ───────────────────────
              _sectionHeader(strings.t('preferences')),
              _buildSettingsGroup(<Widget>[
                if (!widget.isStudent) _buildDashboardTile(),
                _buildLanguageTile(),
                _buildThemeTile(),
                if (!widget.isStudent) _buildAlertsTile(),
                _buildVoiceAlertsTile(),
                if (Theme.of(context).platform == TargetPlatform.android)
                  _settingsSwitch(
                    LucideIcons.navigation,
                    strings.t('trip_live_card'),
                    strings.t('trip_live_card_subtitle'),
                    accentColor: AppTheme.primaryBlue,
                    value: _tripLiveEnabled,
                    enabled: true,
                    onChanged: (v) async {
                      await TripLiveCard.instance.setEnabled(v);
                      if (mounted) setState(() => _tripLiveEnabled = v);
                    },
                  ),
                _settingsSwitch(
                  LucideIcons.wifi,
                  strings.t('data_saver'),
                  strings.t('data_saver_subtitle'),
                  accentColor: const Color(0xFF475569),
                  value: DataSaver.isOn,
                  enabled: true,
                  onChanged: (v) async {
                    await DataSaver.set(v);
                    if (mounted) setState(() {});
                  },
                ),
              ]),
              const SizedBox(height: 18),

              // ── Section 3: Support & Legal ────────────────────────────────
              _sectionHeader(strings.t('help_support')),
              _buildSettingsGroup(<Widget>[
                _settingsItem(
                  LucideIcons.phoneCall,
                  strings.t('help_support'),
                  strings.t('help_support_subtitle'),
                  accentColor: brandGreen,
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const HelpSupportScreen(),
                      ),
                    );
                  },
                ),
                _settingsItem(
                  LucideIcons.shield,
                  strings.t('privacy_policy'),
                  strings.t('privacy_policy_subtitle'),
                  accentColor: const Color(0xFF475569),
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => WebPageScreen(
                          title: strings.t('privacy_policy'),
                          url: 'https://vahanconnect.com/privacy-policy',
                        ),
                      ),
                    );
                  },
                ),
                _settingsItem(
                  LucideIcons.fileText,
                  'Terms & Conditions',
                  'Read service terms and usage policy',
                  accentColor: const Color(0xFF475569),
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const WebPageScreen(
                          title: 'Terms & Conditions',
                          url: 'https://vahanconnect.com/terms-and-conditions',
                        ),
                      ),
                    );
                  },
                ),
                if (!widget.isStudent)
                  _settingsItem(
                    LucideIcons.trash2,
                    'Delete Account',
                    'Request permanent removal of your account & data',
                    accentColor: AppColors.red,
                    titleColor: AppColors.red,
                    onTap: _showDeleteAccountDialog,
                  ),
              ]),
              const SizedBox(height: 18),

              // ── Sign Out & Version Footer ─────────────────────────────────
              Material(
                color: isDark
                    ? AppColors.red.withValues(alpha: 0.12)
                    : const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  onTap: _logout,
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: AppColors.red.withValues(alpha: 0.25),
                      ),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Icon(LucideIcons.logOut, size: 17, color: AppColors.red),
                        SizedBox(width: 8),
                        Text(
                          'Sign Out',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.red,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_appVersion.isNotEmpty) ...<Widget>[
                const SizedBox(height: 14),
                Center(
                  child: Text(
                    'VahanConnect · ${strings.t('app_version')} $_appVersion',
                    style: TextStyle(
                      color: onSurface.withValues(alpha: 0.45),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _sectionHeader(String title) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 9),
      child: Row(
        children: <Widget>[
          Container(
            width: 3.5,
            height: 14,
            decoration: BoxDecoration(
              color: AppTheme.primaryBlue,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13.5,
              letterSpacing: -0.1,
              color: isDark ? Colors.white : const Color(0xFF0F172A),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsGroup(List<Widget> children) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFFF1F5F9);
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      items.add(children[i]);
      if (i < children.length - 1) {
        items.add(
          Divider(
            height: 1,
            thickness: 1,
            indent: 58,
            endIndent: 14,
            color: dividerColor,
          ),
        );
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color ?? Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.03),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: items),
    );
  }

  Widget _settingsItem(
    IconData icon,
    String title,
    String subtitle, {
    Color accentColor = AppTheme.primaryBlue,
    Color? titleColor,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final mutedText = isDark ? Colors.grey.shade400 : const Color(0xFF64748B);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: <Widget>[
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: accentColor, size: 17.5),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.8,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.1,
                        color: titleColor ?? onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w500,
                        color: mutedText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              trailing ??
                  Icon(
                    LucideIcons.chevronRight,
                    size: 17,
                    color: isDark
                        ? Colors.grey.shade500
                        : const Color(0xFF94A3B8),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLanguageTile() {
    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, settings) {
        final strings = AppStrings.of(context);
        final label = _localeLabel(strings, settings.locale);
        return _settingsItem(
          LucideIcons.compass,
          strings.t('language'),
          label,
          accentColor: AppTheme.primaryBlue,
          onTap: _showLanguagePicker,
        );
      },
    );
  }

  Widget _buildThemeTile() {
    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, settings) {
        final strings = AppStrings.of(context);
        return _settingsItem(
          LucideIcons.sparkles,
          strings.t('theme'),
          _themeLabel(strings, settings.themeMode),
          accentColor: const Color(0xFF475569),
          onTap: _showThemePicker,
        );
      },
    );
  }

  Widget _buildDashboardTile() {
    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, settings) {
        final label = settings.dashboardStyle == 'cards'
            ? 'Executive Cards'
            : (settings.dashboardStyle == 'overview'
                ? 'Overview (chart)'
                : 'Live map');
        return _settingsItem(
          LucideIcons.layoutDashboard,
          'Dashboard style',
          label,
          accentColor: const Color(0xFF2E9D38),
          onTap: _showDashboardPicker,
        );
      },
    );
  }

  Widget _buildVoiceAlertsTile() {
    return _settingsSwitch(
      LucideIcons.megaphone,
      'Voice alerts',
      _voiceAlerts
          ? 'Speaks alerts out loud, with the vehicle number'
          : 'Off — turn on to hear alerts spoken aloud',
      accentColor: const Color(0xFF2E9D38),
      value: _voiceAlerts,
      enabled: true,
      onChanged: (v) async {
        setState(() => _voiceAlerts = v);
        await VoiceAnnouncer.instance.setEnabled(v);
        await CustomNotificationSoundService.syncVoicePref();
      },
    );
  }

  Widget _buildDeviceHealthTile() {
    final hasIssues = (_deviceHealthNeeds ?? 0) > 0;
    return _settingsItem(
      LucideIcons.activity,
      'Device Health',
      _deviceHealthNeeds == null
          ? 'Check your trackers'
          : (_deviceHealthNeeds == 0
              ? 'All trackers healthy'
              : '$_deviceHealthNeeds device(s) need attention'),
      accentColor: hasIssues ? AppColors.red : const Color(0xFF2E9D38),
      trailing: hasIssues
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.red,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$_deviceHealthNeeds',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            )
          : null,
      onTap: () async {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => const DeviceHealthScreen(),
          ),
        );
        _loadDeviceHealthBadge();
      },
    );
  }

  Future<void> _loadDeviceHealthBadge() async {
    try {
      final report = await DeviceHealthRepository().fetchHealth();
      if (!mounted) return;
      setState(() => _deviceHealthNeeds = report.needsAttention);
    } catch (_) {
      // Badge is a nicety — the screen itself reports its own errors.
    }
  }

  Widget _buildAlertsTile() {
    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, settings) {
        return _settingsItem(
          LucideIcons.bell,
          'Notifications',
          settings.alertFilterMode == 'essential'
              ? 'Only start/stop & overspeed'
              : 'All alerts',
          accentColor: AppTheme.primaryBlue,
          onTap: _showAlertsPicker,
        );
      },
    );
  }

  Future<void> _showDashboardPicker() async {
    final cubit = context.read<SettingsCubit>();
    final current = cubit.state.dashboardStyle;
    final selected = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 16),
              _optionTile(sheetCtx, 'cards', 'Executive Cards', current,
                  'Telematics cards, live active stream & quick track'),
              _optionTile(sheetCtx, 'map', 'Live map', current,
                  'Full-screen fleet map'),
              _optionTile(sheetCtx, 'overview', 'Overview (chart)', current,
                  'Status pie chart, tap to see on map'),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (selected == null) return;
    await cubit.setDashboardStyle(selected);
  }

  Future<void> _showAlertsPicker() async {
    final cubit = context.read<SettingsCubit>();
    final current = cubit.state.alertFilterMode;
    final selected = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 16),
              _optionTile(sheetCtx, 'all', 'All alerts', current,
                  'Every notification'),
              _optionTile(sheetCtx, 'essential', 'Essential only', current,
                  'Only ignition start/stop & overspeed'),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (selected == null) return;
    await cubit.setAlertFilterMode(selected);
  }

  Widget _optionTile(BuildContext ctx, String value, String label,
      String current, String subtitle) {
    final selected = value == current;
    return ListTile(
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: selected ? AppColors.primary : AppColors.grey,
      ),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      onTap: () => Navigator.pop(ctx, value),
    );
  }

  String _localeLabel(AppStrings strings, Locale? locale) {
    if (locale == null) return strings.t('language_system');
    switch (locale.languageCode) {
      case 'hi':
        return strings.t('language_hindi');
      case 'pa':
        return strings.t('language_punjabi');
      default:
        return strings.t('language_english');
    }
  }

  String _themeLabel(AppStrings strings, ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return strings.t('theme_light');
      case ThemeMode.dark:
        return strings.t('theme_dark');
      case ThemeMode.system:
        return strings.t('theme_system');
    }
  }

  Future<void> _showLanguagePicker() async {
    final cubit = context.read<SettingsCubit>();
    final current = cubit.state.locale?.languageCode;
    final strings = AppStrings.of(context);
    final selected = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              _languageOption(sheetCtx, 'system', strings.t('language_system'), current == null),
              _languageOption(sheetCtx, 'en', strings.t('language_english'), current == 'en'),
              _languageOption(sheetCtx, 'hi', strings.t('language_hindi'), current == 'hi'),
              _languageOption(sheetCtx, 'pa', strings.t('language_punjabi'), current == 'pa'),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (selected == null) return;
    if (selected == 'system') {
      await cubit.setLocale(null);
    } else {
      await cubit.setLocale(Locale(selected));
    }
  }

  Widget _languageOption(BuildContext ctx, String code, String label, bool selected) {
    return ListTile(
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: selected ? AppColors.primary : AppColors.grey,
      ),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      onTap: () => Navigator.pop(ctx, code),
    );
  }

  Future<void> _showThemePicker() async {
    final cubit = context.read<SettingsCubit>();
    final current = cubit.state.themeMode;
    final strings = AppStrings.of(context);
    final selected = await showModalBottomSheet<ThemeMode>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              _themeOption(sheetCtx, ThemeMode.system, strings.t('theme_system'), current),
              _themeOption(sheetCtx, ThemeMode.light, strings.t('theme_light'), current),
              _themeOption(sheetCtx, ThemeMode.dark, strings.t('theme_dark'), current),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (selected == null) return;
    await cubit.setThemeMode(selected);
  }

  Widget _themeOption(BuildContext ctx, ThemeMode mode, String label, ThemeMode current) {
    final selected = mode == current;
    return ListTile(
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: selected ? AppColors.primary : AppColors.grey,
      ),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      onTap: () => Navigator.pop(ctx, mode),
    );
  }

  Widget _settingsSwitch(
    IconData icon,
    String title,
    String subtitle, {
    Color accentColor = AppTheme.primaryBlue,
    required bool value,
    required bool enabled,
    required ValueChanged<bool> onChanged,
  }) {
    return _settingsItem(
      icon,
      title,
      subtitle,
      accentColor: accentColor,
      onTap: enabled ? () => onChanged(!value) : null,
      trailing: Transform.scale(
        scale: 0.88,
        child: Switch.adaptive(
          value: value,
          activeThumbColor: const Color(0xFF2E9D38),
          activeTrackColor: const Color(0xFF2E9D38).withValues(alpha: 0.35),
          onChanged: enabled ? onChanged : null,
        ),
      ),
    );
  }
}
