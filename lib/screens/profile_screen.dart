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
import 'package:fleet_monitor/widgets/gap_widget.dart';
import 'package:fleet_monitor/widgets/help_sport.dart';
import 'package:fleet_monitor/widgets/profile_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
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
    _loadDeviceHealthBadge();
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
    return Scaffold(
      // Student mode: no drawer at all (it would expose the full app menu with
      // no route back to the locked map).
      drawer: widget.isStudent ? null : AppDrawer(onSelectTab: widget.onSelectTab),
      appBar: AppBar(
        title: const AppLogo(),
        leading: widget.isStudent
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.of(context).pop(),
              )
            : Builder(
                builder: (context) => IconButton(
                  icon: const Icon(Icons.menu_rounded),
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
        actions: <Widget>[
          IconButton(
            onPressed: _logout,
            icon: const Icon(Icons.logout_rounded, color: AppColors.offline),
          ),
          GapWidget(),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: BlocBuilder<ProfileCubit, ProfileState>(
          builder: (context, state) {
            if (state is ProfileLoadingState &&
                state.userProfileModel == null) {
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
                        Icons.cloud_off_rounded,
                        size: 48,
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
                        style: TextStyle(
                          color: Colors.grey.shade600,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: () =>
                            context.read<ProfileCubit>().fetchProfile(),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(AppStrings.of(context).t('retry')),
                      ),
                    ],
                  ),
                ),
              );
            }

            final userData = state.userProfileModel?.data;
            if (userData == null) {
              return Center(child: CustomText(text: AppStrings.of(context).t('no_profile_found')));
            }

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              child: Column(
                children: <Widget>[
                  Center(
                    child: Column(
                      children: <Widget>[
                        CircleAvatar(
                          radius: 50,
                          backgroundColor: AppColors.blueLight,
                          backgroundImage: userData.avatarUrl.isNotEmpty
                              ? NetworkImage(userData.avatarUrl)
                              : null,
                          child: userData.avatarUrl.isEmpty
                              ? const Icon(
                                  Icons.person_outline,
                                  size: 42,
                                  color: AppColors.primary,
                                )
                              : null,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          userData.fullName.isEmpty
                              ? AppStrings.of(context).t('fleet_user')
                              : userData.fullName,
                          style: const TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (userData.phone.isNotEmpty || userData.email.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 6),
                          Text(
                            userData.phone.isNotEmpty ? userData.phone : userData.email,
                            style: TextStyle(
                              color: Colors.grey.shade600,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  GapWidget(size: 16),
                  // Account Settings (view/edit profile) is hidden for a
                  // locked student sub-user.
                  if (!widget.isStudent) ...<Widget>[
                    _sectionHeader(AppStrings.of(context).t('account_settings')),
                    _settingsItem(
                      Icons.person_outline_rounded,
                      AppStrings.of(context).t('view_edit_profile'),
                      AppStrings.of(context).t('change_basic_info'),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const ProfileWidget(),
                          ),
                        );
                      },
                    ),
                    GapWidget(size: 8),
                  ],
                  _sectionHeader(AppStrings.of(context).t('security')),
                  if (!widget.isStudent)
                    _settingsItem(
                      Icons.lock_reset_rounded,
                      'Change Password',
                      'Update your account login password',
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const ProfileWidget(initialTab: 1),
                          ),
                        );
                      },
                    ),
                  _settingsSwitch(
                    Icons.fingerprint_rounded,
                    AppStrings.of(context).t('biometric_login'),
                    _biometricSupported
                        ? AppStrings.of(context).t('biometric_login_subtitle')
                        : AppStrings.of(context).t('biometric_unsupported'),
                    value: _biometricEnabled,
                    enabled: _biometricSupported && !_biometricBusy,
                    onChanged: _toggleBiometricLogin,
                  ),
                  _settingsSwitch(
                    Icons.data_saver_on_rounded,
                    AppStrings.of(context).t('data_saver'),
                    AppStrings.of(context).t('data_saver_subtitle'),
                    value: DataSaver.isOn,
                    enabled: true,
                    onChanged: (v) async {
                      await DataSaver.set(v);
                      if (mounted) setState(() {});
                    },
                  ),
                  _settingsSwitch(
                    Icons.push_pin_outlined,
                    AppStrings.of(context).t('trip_live_card'),
                    AppStrings.of(context).t('trip_live_card_subtitle'),
                    value: _tripLiveEnabled,
                    enabled: true,
                    onChanged: (v) async {
                      await TripLiveCard.instance.setEnabled(v);
                      if (mounted) setState(() => _tripLiveEnabled = v);
                    },
                  ),
                  _buildDeviceHealthTile(),
                  _settingsItem(
                    Icons.help_outline_rounded,
                    AppStrings.of(context).t('help_support'),
                    AppStrings.of(context).t('help_support_subtitle'),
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
                    Icons.privacy_tip_outlined,
                    AppStrings.of(context).t('privacy_policy'),
                    AppStrings.of(context).t('privacy_policy_subtitle'),
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => WebPageScreen(
                            title: AppStrings.of(context).t('privacy_policy'),
                            url: 'https://vahanconnect.com/privacy-policy',
                          ),
                        ),
                      );
                    },
                  ),
                  _settingsItem(
                    Icons.description_outlined,
                    'Terms & Conditions',
                    'Read service terms and usage policy',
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
                  GapWidget(size: 8),
                  _sectionHeader(AppStrings.of(context).t('preferences')),
                  _buildLanguageTile(),
                  _buildThemeTile(),
                  _buildDashboardTile(),
                  _buildAlertsTile(),
                  _buildVoiceAlertsTile(),
                  if (!widget.isStudent) ...<Widget>[
                    GapWidget(size: 8),
                    _settingsItem(
                      Icons.delete_forever_outlined,
                      'Delete Account',
                      'Request permanent removal of your account & data',
                      onTap: _showDeleteAccountDialog,
                    ),
                  ],
                  GapWidget(size: 16),
                  if (_appVersion.isNotEmpty)
                    Text(
                      '${AppStrings.of(context).t('app_version')} $_appVersion',
                      style: TextStyle(
                        color: AppColors.grey.withValues(alpha: 0.6),
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 16,
            color: AppColors.primary,
          ),
        ),
      ),
    );
  }

  Widget _settingsItem(
    IconData icon,
    String title,
    String subtitle, {
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color ?? Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: ListTile(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: AppColors.primary, size: 20),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          subtitle,
          style: const TextStyle(fontSize: 12, color: AppColors.grey),
        ),
        trailing:
            trailing ??
            const Icon(Icons.chevron_right_rounded, color: AppColors.grey),
        onTap: onTap,
      ),
    );
  }

  Widget _buildLanguageTile() {
    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, settings) {
        final strings = AppStrings.of(context);
        final label = _localeLabel(strings, settings.locale);
        return _settingsItem(
          Icons.language_rounded,
          strings.t('language'),
          label,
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
          Icons.brightness_6_rounded,
          strings.t('theme'),
          _themeLabel(strings, settings.themeMode),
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
          Icons.dashboard_rounded,
          'Dashboard style',
          label,
          onTap: _showDashboardPicker,
        );
      },
    );
  }

  /// Spoken alerts toggle. OPT-IN (default off — the app behaves exactly as
  /// before until someone turns this on); the announcement itself is built
  /// and spoken by VoiceAnnouncer when a push arrives — this only flips the
  /// pref.
  Widget _buildVoiceAlertsTile() {
    return _settingsItem(
      Icons.record_voice_over_rounded,
      'Voice alerts',
      _voiceAlerts
          ? 'Speaks alerts out loud, with the vehicle number'
          : 'Off — turn on to hear alerts spoken aloud',
      trailing: Switch.adaptive(
        value: _voiceAlerts,
        onChanged: (v) async {
          setState(() => _voiceAlerts = v);
          await VoiceAnnouncer.instance.setEnabled(v);
          // Tell the server too: voice-on phones receive their pushes on the
          // SILENT channel, so the spoken sentence is the only audio instead
          // of playing on top of the channel sound. (syncVoicePref reads the
          // just-saved pref itself — no argument — so rapid toggling always
          // ends with the newest state on the server.)
          await CustomNotificationSoundService.syncVoicePref();
        },
      ),
    );
  }

  /// Device Health, with a live count of what needs fixing in the subtitle —
  /// a menu row reading "Device Health" invites nobody in, but "2 devices
  /// need attention" is the whole reason the screen exists. Loaded once and
  /// cached in state; a failure just leaves the neutral subtitle.
  Widget _buildDeviceHealthTile() {
    return _settingsItem(
      Icons.sensors_rounded,
      'Device Health',
      _deviceHealthNeeds == null
          ? 'Check your trackers'
          : (_deviceHealthNeeds == 0
              ? 'All trackers healthy'
              : '$_deviceHealthNeeds device(s) need attention'),
      trailing: (_deviceHealthNeeds ?? 0) > 0
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFD32F2F),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '$_deviceHealthNeeds',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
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
        // Coming back from the screen, the owner may have fixed something.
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
          Icons.notifications_active_rounded,
          'Notifications',
          settings.alertFilterMode == 'essential'
              ? 'Only start/stop & overspeed'
              : 'All alerts',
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
    required bool value,
    required bool enabled,
    required ValueChanged<bool> onChanged,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color ?? Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: SwitchListTile.adaptive(
        value: value,
        onChanged: enabled ? onChanged : null,
        secondary: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: AppColors.primary, size: 20),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          subtitle,
          style: const TextStyle(fontSize: 12, color: AppColors.grey),
        ),
        activeThumbColor: AppColors.primary,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      ),
    );
  }
}
