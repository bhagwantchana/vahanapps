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

  RechargeOptions _options = const RechargeOptions();
  bool _loadingOptions = true;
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

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final vehicles = _eligibleVehicles;
    final isIos = defaultTargetPlatform == TargetPlatform.iOS;
    final priceLabel = _options.annualPlanPriceInr.toStringAsFixed(0);
    final totalLabel = _totalAmount.toStringAsFixed(0);

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 14,
          bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: AppTheme.primaryBlue.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      LucideIcons.wallet,
                      size: 20,
                      color: AppTheme.primaryBlue,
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
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        Text(
                          isIos
                              ? 'Support: ${_options.supportPhone}'
                              : '${_options.currencySymbol} $priceLabel / ${strings.t('year_1')} · ${_options.supportPhone}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: <Widget>[
                  Expanded(
                    child: ChoiceChip(
                      label: Center(
                        child: Text(
                          isIos
                              ? strings.t('year_1')
                              : '${strings.t('year_1')} (${_options.currencySymbol} $priceLabel)',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      selected: _years == 1,
                      onSelected: (_) => setState(() => _years = 1),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ChoiceChip(
                      label: Center(
                        child: Text(
                          isIos
                              ? strings.t('years_2')
                              : '${strings.t('years_2')} (${_options.currencySymbol} ${(_options.annualPlanPriceInr * 2).toStringAsFixed(0)})',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      selected: _years == 2,
                      onSelected: (_) => setState(() => _years = 2),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: vehicles.length,
                  itemBuilder: (ctx, i) {
                    final v = vehicles[i];
                    final checked = _selectedDeviceIds.contains(v.deviceId);
                    final isDue = v.showExpiryBadge;
                    return CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: checked,
                      onChanged: (val) {
                        setState(() {
                          if (val == true) {
                            _selectedDeviceIds.add(v.deviceId);
                          } else {
                            _selectedDeviceIds.remove(v.deviceId);
                          }
                        });
                      },
                      title: Text(
                        v.displayName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                        ),
                      ),
                      subtitle: Text(
                        v.expiryBadgeLabel.isNotEmpty
                            ? '${v.expiryDate} (${v.expiryBadgeLabel})'
                            : (v.expiryDate.isNotEmpty ? v.expiryDate : strings.t('subs_no_expiry')),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isDue ? AppColors.red : Colors.grey.shade600,
                          fontWeight: isDue ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (!isIos) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryBlue.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Text(
                        '${_selectedDeviceIds.length} × $_years yr',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        '${strings.t('total')}: ${_options.currencySymbol} $totalLabel',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 16,
                          color: AppTheme.primaryBlue,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_loadingOptions)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              if (!isIos && _options.hasUpi) ...<Widget>[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primaryGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: _selectedDeviceIds.isEmpty ? null : _launchUpi,
                    icon: const Icon(LucideIcons.smartphone, size: 18),
                    label: Text(
                      strings.t('pay_via_upi'),
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _utrController,
                  decoration: InputDecoration(
                    labelText: strings.t('upi_utr_hint'),
                    prefixIcon: const Icon(LucideIcons.hash, size: 17),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primaryBlue,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _submitting || _selectedDeviceIds.isEmpty
                          ? null
                          : () => _submit(
                              _utrController.text.trim().isNotEmpty
                                  ? 'upi'
                                  : 'request',
                            ),
                      icon: _submitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(LucideIcons.checkCircle2, size: 18),
                      label: Text(
                        isIos
                            ? 'Request Service Callback'
                            : (_utrController.text.trim().isNotEmpty
                                ? strings.t('confirm_upi_recharge')
                                : strings.t('submit_recharge_request')),
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: strings.t('call'),
                    onPressed: _callSupport,
                    icon: const Icon(LucideIcons.phoneCall, size: 18),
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
