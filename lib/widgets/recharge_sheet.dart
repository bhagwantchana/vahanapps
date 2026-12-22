import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/recharge_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

/// Non-irritating, 1-tap in-app vehicle plan recharge sheet.
/// Lets fleet owners pay via UPI app (when configured on server) OR submit
/// an instant recharge request to their vendor/admin right inside the app.
class RechargeSheet extends StatefulWidget {
  const RechargeSheet({
    super.key,
    required this.vehicles,
    this.preselectedDeviceId,
  });

  final List<VehicleRecord> vehicles;
  final int? preselectedDeviceId;

  static Future<void> show(
    BuildContext context, {
    required List<VehicleRecord> vehicles,
    int? preselectedDeviceId,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => RechargeSheet(
        vehicles: vehicles,
        preselectedDeviceId: preselectedDeviceId,
      ),
    );
  }

  @override
  State<RechargeSheet> createState() => _RechargeSheetState();
}

class _RechargeSheetState extends State<RechargeSheet> {
  final RechargeRepository _repo = RechargeRepository();
  final TextEditingController _utrController = TextEditingController();
  final Set<int> _selectedDeviceIds = <int>{};

  RechargeOptions _options =
      RechargeRepository.peekCached() ?? const RechargeOptions();
  bool _loadingOptions = RechargeRepository.peekCached() == null;
  bool _submitting = false;
  int _years = 1;

  @override
  void initState() {
    super.initState();
    _seedSelection();
    _loadOptions();
  }

  @override
  void dispose() {
    _utrController.dispose();
    super.dispose();
  }

  void _seedSelection() {
    if (widget.preselectedDeviceId != null && widget.preselectedDeviceId! > 0) {
      _selectedDeviceIds.add(widget.preselectedDeviceId!);
      return;
    }
    for (final v in widget.vehicles) {
      if (v.deviceId > 0 && v.showExpiryBadge) {
        _selectedDeviceIds.add(v.deviceId);
      }
    }
    if (_selectedDeviceIds.isEmpty) {
      for (final v in widget.vehicles) {
        if (v.deviceId > 0) {
          _selectedDeviceIds.add(v.deviceId);
          break;
        }
      }
    }
  }

  Future<void> _loadOptions() async {
    final opts = await _repo.fetchOptions();
    if (!mounted) return;
    setState(() {
      _options = opts;
      _loadingOptions = false;
    });
  }

  List<VehicleRecord> get _eligibleVehicles {
    final list = widget.vehicles.where((v) => v.deviceId > 0).toList();
    list.sort((a, b) {
      final da = a.daysToExpiry ?? 99999;
      final db = b.daysToExpiry ?? 99999;
      return da.compareTo(db);
    });
    return list;
  }

  double get _totalAmount =>
      _options.annualPlanPriceInr * _selectedDeviceIds.length * _years;

  String _selectedLabels() {
    return _eligibleVehicles
        .where((v) => _selectedDeviceIds.contains(v.deviceId))
        .map((v) => v.displayName)
        .join(', ');
  }

  Future<void> _launchUpi() async {
    if (_selectedDeviceIds.isEmpty || !_options.hasUpi) return;
    final uri = RechargeRepository.buildUpiUri(
      upiId: _options.upiId,
      payeeName: _options.upiPayeeName,
      amountInr: _totalAmount,
      transactionNote: 'VahanConnect ${_years}Yr (${_selectedLabels()})',
    );
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    if (!launched) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.of(context).t('no_upi_app'))),
      );
    }
  }

  Future<void> _submit(String mode) async {
    final strings = AppStrings.of(context);
    if (_selectedDeviceIds.isEmpty || _submitting) {
      if (_selectedDeviceIds.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.t('select_vehicle_recharge'))),
        );
      }
      return;
    }

    setState(() => _submitting = true);
    try {
      final msg = await _repo.submitRequest(
        deviceIds: _selectedDeviceIds.toList(growable: false),
        years: _years,
        paymentMode: mode,
        utrRef: _utrController.text.trim(),
      );
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: AppTheme.primaryGreen,
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: AppColors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _callSupport() async {
    final phone = _options.supportPhone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (phone.isEmpty) return;
    await launchUrl(
      Uri(scheme: 'tel', path: phone),
      mode: LaunchMode.externalApplication,
    );
  }

  static const List<String> _months = <String>[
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

  String _formatExpiry(VehicleRecord v, AppStrings strings) {
    final d = v.expiryDateValue;
    if (d != null) {
      final day = d.day.toString().padLeft(2, '0');
      return '${strings.t('subs_valid_till')} $day ${_months[d.month - 1]} ${d.year}';
    }
    if (v.expiryDate.trim().isNotEmpty) return v.expiryDate.trim();
    return strings.t('subs_no_expiry');
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final mutedText = isDark ? Colors.grey.shade400 : const Color(0xFF64748B);
    const brandGreen = Color(0xFF2E9D38);
    final vehicles = _eligibleVehicles;
    final isIos = defaultTargetPlatform == TargetPlatform.iOS;
    final price1Yr = _options.annualPlanPriceInr.toStringAsFixed(0);
    final price2Yr = (_options.annualPlanPriceInr * 2).toStringAsFixed(0);
    final totalLabel = _totalAmount.toStringAsFixed(0);
    final hasUtr = _utrController.text.trim().isNotEmpty;
    final allSelected =
        vehicles.isNotEmpty && _selectedDeviceIds.length == vehicles.length;

    Widget durationCard({
      required int years,
      required String title,
      required String subLabel,
      String? badgeText,
    }) {
      final selected = _years == years;
      return Expanded(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => setState(() => _years = years),
            borderRadius: BorderRadius.circular(15),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
              decoration: BoxDecoration(
                color: selected
                    ? (isDark
                        ? AppTheme.primaryBlue.withValues(alpha: 0.20)
                        : const Color(0xFFF0F6FD))
                    : (isDark
                        ? Colors.white.withValues(alpha: 0.04)
                        : const Color(0xFFF8FAFC)),
                borderRadius: BorderRadius.circular(15),
                border: Border.all(
                  color: selected
                      ? AppTheme.primaryBlue
                      : (isDark
                          ? Colors.white.withValues(alpha: 0.09)
                          : const Color(0xFFE2E8F0)),
                  width: selected ? 1.6 : 1.0,
                ),
                boxShadow: selected
                    ? <BoxShadow>[
                        BoxShadow(
                          color: AppTheme.primaryBlue.withValues(alpha: 0.12),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                            color: selected
                                ? (isDark ? Colors.white : AppTheme.primaryBlue)
                                : onSurface,
                          ),
                        ),
                      ),
                      Icon(
                        selected
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 17,
                        color: selected
                            ? AppTheme.primaryBlue
                            : (isDark
                                ? Colors.grey.shade600
                                : const Color(0xFFCBD5E1)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          subLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: selected ? onSurface : mutedText,
                          ),
                        ),
                      ),
                      if (badgeText != null) ...<Widget>[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: brandGreen.withValues(alpha: 0.13),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badgeText,
                            style: const TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: brandGreen,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 12,
          bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: onSurface.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              // ── Header ────────────────────────────────────────────────────
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[
                          Color(0xFF0F2C4C),
                          AppTheme.primaryBlue,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(13),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: AppTheme.primaryBlue.withValues(alpha: 0.22),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: const Icon(
                      LucideIcons.shieldCheck,
                      size: 20,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          isIos
                              ? 'Request GPS Hardware & SIM Extension'
                              : strings.t('recharge_plan_title'),
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          isIos
                              ? 'Support: ${_options.supportPhone}'
                              : '${_options.currencySymbol} $price1Yr / ${strings.t('year_1')} · ${_options.supportPhone}',
                          style: TextStyle(
                            fontSize: 11.8,
                            color: mutedText,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    onTap: () => Navigator.pop(context),
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: onSurface.withValues(alpha: 0.06),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(LucideIcons.x, size: 16, color: mutedText),
                    ),
                  ),
                ],
              ),
              if (_loadingOptions) ...<Widget>[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: const LinearProgressIndicator(minHeight: 2.5),
                ),
              ],
              const SizedBox(height: 16),
              // ── Plan Duration Cards ───────────────────────────────────────
              Text(
                'SELECT VALIDITY',
                style: TextStyle(
                  fontSize: 10.2,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.7,
                  color: mutedText,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  durationCard(
                    years: 1,
                    title: strings.t('year_1'),
                    subLabel: isIos
                        ? 'Annual validity'
                        : '${_options.currencySymbol} $price1Yr / vehicle',
                  ),
                  const SizedBox(width: 10),
                  durationCard(
                    years: 2,
                    title: strings.t('years_2'),
                    subLabel: isIos
                        ? 'Extended validity'
                        : '${_options.currencySymbol} $price2Yr / vehicle',
                    badgeText: 'Popular',
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // ── Vehicle Selection Header ──────────────────────────────────
              Row(
                children: <Widget>[
                  Text(
                    'SELECT VEHICLES (${_selectedDeviceIds.length}/${vehicles.length})',
                    style: TextStyle(
                      fontSize: 10.2,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.7,
                      color: mutedText,
                    ),
                  ),
                  const Spacer(),
                  if (vehicles.length > 1)
                    InkWell(
                      onTap: () {
                        setState(() {
                          if (allSelected) {
                            _selectedDeviceIds.clear();
                          } else {
                            for (final v in vehicles) {
                              _selectedDeviceIds.add(v.deviceId);
                            }
                          }
                        });
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        child: Text(
                          allSelected ? 'Clear all' : 'Select all',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryBlue,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              // ── Vehicle Cards List ────────────────────────────────────────
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 210),
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: const BouncingScrollPhysics(),
                  itemCount: vehicles.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 7),
                  itemBuilder: (ctx, i) {
                    final v = vehicles[i];
                    final checked = _selectedDeviceIds.contains(v.deviceId);
                    final statusColor = v.isExpired
                        ? const Color(0xFFDC2626)
                        : (v.isExpiringSoon
                            ? const Color(0xFFD97706)
                            : brandGreen);
                    final badgeLabel = v.expiryBadgeLabel.isNotEmpty
                        ? v.expiryBadgeLabel
                        : (v.daysToExpiry != null
                            ? strings.t('subs_active')
                            : strings.t('subs_no_expiry'));

                    return Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            if (checked) {
                              _selectedDeviceIds.remove(v.deviceId);
                            } else {
                              _selectedDeviceIds.add(v.deviceId);
                            }
                          });
                        },
                        borderRadius: BorderRadius.circular(13),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: checked
                                ? (isDark
                                    ? brandGreen.withValues(alpha: 0.14)
                                    : const Color(0xFFF3FAF4))
                                : (isDark
                                    ? Colors.white.withValues(alpha: 0.04)
                                    : const Color(0xFFF8FAFC)),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: checked
                                  ? brandGreen.withValues(alpha: 0.55)
                                  : (isDark
                                      ? Colors.white.withValues(alpha: 0.08)
                                      : const Color(0xFFE2E8F0)),
                              width: checked ? 1.3 : 1.0,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  color:
                                      checked ? brandGreen : Colors.transparent,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: checked
                                        ? brandGreen
                                        : (isDark
                                            ? Colors.grey.shade500
                                            : const Color(0xFFCBD5E1)),
                                    width: 1.5,
                                  ),
                                ),
                                child: checked
                                    ? const Icon(
                                        LucideIcons.check,
                                        size: 13,
                                        color: Colors.white,
                                      )
                                    : null,
                              ),
                              const SizedBox(width: 11),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      v.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13.5,
                                        letterSpacing: -0.2,
                                        color: onSurface,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _formatExpiry(v, strings),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.2,
                                        color: mutedText,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: statusColor.withValues(alpha: 0.11),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  badgeLabel,
                                  style: TextStyle(
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w700,
                                    color: statusColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              // ── Executive Total Summary Banner (Android only) ─────────────
              if (!isIos) ...<Widget>[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 12,
                  ),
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
                    borderRadius: BorderRadius.circular(15),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: const Color(0xFF0D253F).withValues(alpha: 0.20),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'SELECTED SUMMARY',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.7,
                              color: Colors.white.withValues(alpha: 0.70),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${_selectedDeviceIds.length} ${_selectedDeviceIds.length == 1 ? 'Vehicle' : 'Vehicles'} × $_years ${_years == 1 ? 'Year' : 'Years'}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: <Widget>[
                          Text(
                            strings.t('total').toUpperCase(),
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.7,
                              color: Colors.white.withValues(alpha: 0.70),
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            '${_options.currencySymbol} $totalLabel',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 19,
                              letterSpacing: -0.3,
                              color: Colors.white,
                              fontFeatures: <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
              // ── Optional Instant UPI Checkout (Android when configured) ───
              if (!isIos && _options.hasUpi) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  height: 45,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    gradient: _selectedDeviceIds.isEmpty
                        ? null
                        : const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              Color(0xFF58BF5B),
                              Color(0xFF43AD47),
                              Color(0xFF349838),
                            ],
                          ),
                    color: _selectedDeviceIds.isEmpty
                        ? Colors.grey.shade300
                        : null,
                    borderRadius: BorderRadius.circular(13),
                    boxShadow: _selectedDeviceIds.isEmpty
                        ? null
                        : <BoxShadow>[
                            BoxShadow(
                              color: const Color(0xFF349838)
                                  .withValues(alpha: 0.25),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: _selectedDeviceIds.isEmpty ? null : _launchUpi,
                      borderRadius: BorderRadius.circular(13),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          const Icon(
                            LucideIcons.smartphone,
                            size: 17,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            strings.t('pay_via_upi'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _utrController,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    hintText: strings.t('upi_utr_hint'),
                    hintStyle: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: mutedText,
                    ),
                    prefixIcon: Icon(
                      LucideIcons.hash,
                      size: 16,
                      color: mutedText,
                    ),
                    filled: true,
                    fillColor: isDark
                        ? Colors.white.withValues(alpha: 0.04)
                        : const Color(0xFFF8FAFC),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.10)
                            : const Color(0xFFE2E8F0),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(
                        color: AppTheme.primaryBlue,
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 13),
              // ── Submit Request + Clean Support Call CTA ───────────────────
              Row(
                children: <Widget>[
                  Expanded(
                    child: Container(
                      height: 46,
                      decoration: BoxDecoration(
                        gradient: (_submitting || _selectedDeviceIds.isEmpty)
                            ? null
                            : const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: <Color>[
                                  Color(0xFF58BF5B),
                                  Color(0xFF43AD47),
                                  Color(0xFF349838),
                                ],
                              ),
                        color: (_submitting || _selectedDeviceIds.isEmpty)
                            ? (isDark
                                ? Colors.white.withValues(alpha: 0.08)
                                : const Color(0xFFE2E8F0))
                            : null,
                        borderRadius: BorderRadius.circular(13),
                        boxShadow: (_submitting || _selectedDeviceIds.isEmpty)
                            ? null
                            : <BoxShadow>[
                                BoxShadow(
                                  color: const Color(0xFF349838)
                                      .withValues(alpha: 0.25),
                                  blurRadius: 10,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: _submitting || _selectedDeviceIds.isEmpty
                              ? null
                              : () => _submit(hasUtr ? 'upi' : 'request'),
                          borderRadius: BorderRadius.circular(13),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              if (_submitting)
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              else
                                Icon(
                                  LucideIcons.send,
                                  size: 16,
                                  color: (_submitting ||
                                          _selectedDeviceIds.isEmpty)
                                      ? mutedText
                                      : Colors.white,
                                ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  isIos
                                      ? 'Request Service Callback'
                                      : (hasUtr
                                          ? strings.t('confirm_upi_recharge')
                                          : strings
                                              .t('submit_recharge_request')),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: (_submitting ||
                                            _selectedDeviceIds.isEmpty)
                                        ? mutedText
                                        : Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  SizedBox(
                    height: 46,
                    width: 48,
                    child: Material(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(13),
                      child: InkWell(
                        onTap: _callSupport,
                        borderRadius: BorderRadius.circular(13),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color:
                                  AppTheme.primaryBlue.withValues(alpha: 0.24),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            LucideIcons.phoneCall,
                            size: 18,
                            color: isDark
                                ? Colors.white
                                : const Color(0xFF163A63),
                          ),
                        ),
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
}
