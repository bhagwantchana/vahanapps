import 'package:dio/dio.dart';
import 'package:fleet_monitor/constant/api.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/constant/preferences_key.dart';
import 'package:fleet_monitor/models/model_helpers.dart';
import 'package:fleet_monitor/networks/network_api.dart';

class RechargeOptions {
  const RechargeOptions({
    this.rechargeEnabled = true,
    this.upiId = '',
    this.upiPayeeName = 'VahanConnect',
    this.annualPlanPriceInr = 1800,
    this.isCustomPlan = false,
    this.currencySymbol = 'Rs',
    this.supportPhone = '+91-9988779975',
    this.walletBalance = 0,
  });

  final bool rechargeEnabled;
  final String upiId;
  final String upiPayeeName;
  final double annualPlanPriceInr;
  final bool isCustomPlan;
  final String currencySymbol;
  final String supportPhone;
  final int walletBalance;

  bool get hasUpi => upiId.trim().isNotEmpty;

  factory RechargeOptions.fromJson(Map<String, dynamic> json) {
    final price = toDouble(json['annual_plan_price_inr']);
    final enabledRaw = json['recharge_enabled'];
    final enabled = enabledRaw == null
        ? true
        : (enabledRaw == true ||
            enabledRaw == 1 ||
            enabledRaw.toString() == '1');
    final customRaw = json['is_custom_plan'];
    final isCustom = customRaw == true ||
        customRaw == 1 ||
        customRaw?.toString() == '1';
    return RechargeOptions(
      rechargeEnabled: enabled,
      upiId: toStringValue(json['upi_id']).trim(),
      upiPayeeName: toStringValue(
        json['upi_payee_name'],
        fallback: 'VahanConnect',
      ),
      annualPlanPriceInr: price > 0 ? price : 1800,
      isCustomPlan: isCustom,
      currencySymbol: toStringValue(json['currency_symbol'], fallback: 'Rs'),
      supportPhone: toStringValue(
        json['support_phone'],
        fallback: '+91-9988779975',
      ),
      walletBalance: toInt(json['wallet_balance']),
    );
  }
}

class RechargeRepository {
  final NetworkApi _networkApi = NetworkApi();

  static String _cachedToken = '';
  static RechargeOptions? _cachedOptions;

  static RechargeOptions? peekCached() => _cachedOptions;

  Future<String> _getToken() async {
    return await LocalStorage.readValue(PreferencesKey.token) ?? '';
  }

  Future<RechargeOptions> fetchOptions() async {
    final token = await _getToken();
    if (token != _cachedToken) {
      _cachedToken = token;
      _cachedOptions = null;
    }
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.rechargeOptions,
        options: NetworkApi.buildOptions(authToken: token),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        return _cachedOptions ?? const RechargeOptions();
      }
      final raw = response.data is Map<String, dynamic>
          ? response.data['data']
          : null;
      if (raw is Map<String, dynamic>) {
        final parsed = RechargeOptions.fromJson(raw);
        _cachedOptions = parsed;
        return parsed;
      }
      return _cachedOptions ?? const RechargeOptions();
    } catch (_) {
      // Soft-fail to last cached user rate or sensible defaults so recharge UI
      // remains usable on transient network blips.
      return _cachedOptions ?? const RechargeOptions();
    }
  }

  Future<String> submitRequest({
    required List<int> deviceIds,
    required int years,
    required String paymentMode,
    String utrRef = '',
    String note = '',
  }) async {
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.submitRechargeRequest,
        data: FormData.fromMap(<String, dynamic>{
          'device_ids': deviceIds.join(','),
          'years': years,
          'payment_mode': paymentMode,
          if (utrRef.trim().isNotEmpty) 'utr_ref': utrRef.trim(),
          if (note.trim().isNotEmpty) 'note': note.trim(),
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );

      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
      return apiResponse.message.isNotEmpty
          ? apiResponse.message
          : 'Recharge request submitted successfully.';
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  static Uri buildUpiUri({
    required String upiId,
    required String payeeName,
    required double amountInr,
    required String transactionNote,
  }) {
    return Uri(
      scheme: 'upi',
      host: 'pay',
      queryParameters: <String, String>{
        'pa': upiId.trim(),
        'pn': payeeName.trim().isEmpty ? 'VahanConnect' : payeeName.trim(),
        'am': amountInr.toStringAsFixed(2),
        'cu': 'INR',
        'tn': transactionNote,
      },
    );
  }
}
