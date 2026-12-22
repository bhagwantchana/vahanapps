import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/single_track_cubit/single_track_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/alert_model.dart';
import 'package:fleet_monitor/models/document_item_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/document_repository.dart';
import 'package:fleet_monitor/screens/document_vault_screen.dart';
import 'package:fleet_monitor/screens/trip_replay_screen.dart';
import 'package:fleet_monitor/services/fleet_ai_engine.dart';
import 'package:fleet_monitor/widgets/recharge_sheet.dart';
import 'package:fleet_monitor/widgets/single_vehicle_track.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons/lucide_icons.dart';

class _ChatMessage {
  const _ChatMessage({
    required this.isUser,
    required this.text,
    this.actions = const <AiActionLink>[],
  });

  final bool isUser;
  final String text;
  final List<AiActionLink> actions;
}

/// Zero-cost on-device VahanAI Fleet Copilot & Anomaly Scanner.
class FleetAiScreen extends StatefulWidget {
  const FleetAiScreen({super.key});

  @override
  State<FleetAiScreen> createState() => _FleetAiScreenState();
}

class _FleetAiScreenState extends State<FleetAiScreen> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final DocumentRepository _docRepo = DocumentRepository();
  final List<_ChatMessage> _messages = <_ChatMessage>[];
  List<DocumentItemModel> _docs = const <DocumentItemModel>[];

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final vehicleCubit = context.read<VehicleCubit>();
    final alertsCubit = context.read<AlertsCubit>();
    if (vehicleCubit.state.vechileListModel == null) {
      await vehicleCubit.fetchVehicles();
    }
    if (alertsCubit.state.alertListModel == null) {
      await alertsCubit.fetchAlerts();
    }
    try {
      _docs = await _docRepo.fetchDocuments(limit: 50);
    } catch (_) {
      _docs = const <DocumentItemModel>[];
    }
    if (!mounted) return;
    final intro = FleetAiEngine.answerQuery(
      query: 'status summary',
      vehicles:
          vehicleCubit.state.vechileListModel?.data ?? const <VehicleRecord>[],
      alerts: alertsCubit.state.alertListModel?.data ?? const <AlertItem>[],
      documents: _docs,
    );
    setState(() {
      _messages.add(
        _ChatMessage(
          isUser: false,
          text: intro.answer,
          actions: intro.actions,
        ),
      );
    });
  }

  void _ask(String prompt) {
    final q = prompt.trim();
    if (q.isEmpty) return;
    _input.clear();

    final vehicles =
        context.read<VehicleCubit>().state.vechileListModel?.data ??
            const <VehicleRecord>[];
    final alerts =
        context.read<AlertsCubit>().state.alertListModel?.data ??
            const <AlertItem>[];

    final reply = FleetAiEngine.answerQuery(
      query: q,
      vehicles: vehicles,
      alerts: alerts,
      documents: _docs,
    );

    setState(() {
      _messages.add(_ChatMessage(isUser: true, text: q));
      _messages.add(
        _ChatMessage(
          isUser: false,
          text: reply.answer,
          actions: reply.actions,
        ),
      );
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _handleAction(AiActionLink action) async {
    final vehicles =
        context.read<VehicleCubit>().state.vechileListModel?.data ??
            const <VehicleRecord>[];
    switch (action.actionType) {
      case 'track':
        final v = action.vehicle;
        if (v == null) return;
        await context.read<SingleTrackCubit>().fetchVehicleTrack(v.imei);
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const VehicleDetailScreen()),
        );
        break;
      case 'replay':
        final v = action.vehicle;
        if (v == null) return;
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => TripReplayScreen(initialVehicle: v, autoPlay: true),
          ),
        );
        break;
      case 'recharge':
        final rechargeEnabled = context
                .read<HomeCubit>()
                .state
                .dashboardModel
                ?.data
                ?.appRechargeEnabled ??
            true;
        if (!rechargeEnabled) return;
        await RechargeSheet.show(
          context,
          vehicles: vehicles,
          preselectedDeviceId: action.vehicle?.deviceId,
        );
        break;
      case 'documents':
        await Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const DocumentVaultScreen()),
        );
        break;
    }
  }

  IconData _actionIconFor(String actionType) {
    switch (actionType) {
      case 'track':
        return LucideIcons.navigation;
      case 'replay':
        return Icons.route_rounded;
      case 'recharge':
        return LucideIcons.shieldCheck;
      case 'documents':
        return LucideIcons.folderOpen;
      default:
        return LucideIcons.arrowUpRight;
    }
  }

  /// Renders assistant output as a structured executive briefing card (clean
  /// headline + crisp icon-accented bullet rows) instead of a raw text dump.
  Widget _buildAssistantContent(String text, bool isDark) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final mutedText = isDark ? Colors.grey.shade400 : const Color(0xFF64748B);
    final rawLines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
    if (rawLines.isEmpty) return const SizedBox.shrink();

    final hasHeadline =
        rawLines.length > 1 && !rawLines.first.startsWith('•');
    final headline = hasHeadline ? rawLines.first : null;
    final bodyLines = hasHeadline ? rawLines.sublist(1) : rawLines;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (headline != null) ...<Widget>[
          Text(
            headline,
            style: TextStyle(
              fontSize: 13.8,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
              color: onSurface,
            ),
          ),
          const SizedBox(height: 8),
        ],
        for (var idx = 0; idx < bodyLines.length; idx++) ...<Widget>[
          if (idx > 0) const SizedBox(height: 6),
          _buildStructuredLine(bodyLines[idx], isDark, onSurface, mutedText),
        ],
      ],
    );
  }

  Widget _buildStructuredLine(
    String line,
    bool isDark,
    Color onSurface,
    Color mutedText,
  ) {
    final isBullet = line.startsWith('•');
    final cleaned = isBullet ? line.substring(1).trim() : line;
    if (!isBullet) {
      return Text(
        cleaned,
        style: TextStyle(
          fontSize: 13,
          height: 1.42,
          fontWeight: FontWeight.w500,
          color: onSurface.withValues(alpha: 0.90),
        ),
      );
    }

    final colonIdx = cleaned.indexOf(':');
    final hasKeyVal = colonIdx > 0 && colonIdx < 28;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7.5),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Container(
              width: 5.5,
              height: 5.5,
              decoration: const BoxDecoration(
                color: Color(0xFF2E9D38),
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: hasKeyVal
                ? RichText(
                    text: TextSpan(
                      style: TextStyle(
                        fontFamily:
                            Theme.of(context).textTheme.bodyMedium?.fontFamily,
                        fontSize: 12.6,
                        height: 1.35,
                      ),
                      children: <InlineSpan>[
                        TextSpan(
                          text: '${cleaned.substring(0, colonIdx + 1)} ',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: mutedText,
                          ),
                        ),
                        TextSpan(
                          text: cleaned.substring(colonIdx + 1).trim(),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: onSurface,
                          ),
                        ),
                      ],
                    ),
                  )
                : Text(
                    cleaned,
                    style: TextStyle(
                      fontSize: 12.6,
                      height: 1.36,
                      fontWeight: FontWeight.w600,
                      color: onSurface,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final mutedText = isDark ? Colors.grey.shade400 : const Color(0xFF64748B);
    const brandGreen = Color(0xFF2E9D38);

    final vehicles =
        context.watch<VehicleCubit>().state.vechileListModel?.data ??
            const <VehicleRecord>[];
    final alerts =
        context.watch<AlertsCubit>().state.alertListModel?.data ??
            const <AlertItem>[];
    final briefing = FleetAiEngine.analyze(
      vehicles: vehicles,
      alerts: alerts,
      documents: _docs,
    );

    final quickPrompts = <(IconData, String)>[
      (LucideIcons.activity, strings.t('ai_prompt_status')),
      (LucideIcons.navigation, strings.t('ai_prompt_km')),
      (LucideIcons.shieldCheck, strings.t('ai_prompt_safety')),
      (LucideIcons.fuel, strings.t('ai_prompt_waste')),
      (LucideIcons.calendar, strings.t('ai_prompt_expiry')),
    ];

    final scoreColor = briefing.healthScore >= 80
        ? const Color(0xFF4ADE80)
        : const Color(0xFFFBBF24);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.chevronLeft),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              padding: const EdgeInsets.all(6.5),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[
                    Color(0xFF0F2C4C),
                    AppTheme.primaryBlue,
                  ],
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                LucideIcons.sparkles,
                size: 15,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 9),
            Text(
              strings.t('ai_title'),
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: isDark ? Colors.white : AppTheme.primaryBlue,
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: <Widget>[
          // ── Executive Fleet Intelligence Hero Banner ──────────────────────
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(14, 8, 14, 6),
            padding: const EdgeInsets.all(15),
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
              borderRadius: BorderRadius.circular(20),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: const Color(0xFF0D253F).withValues(alpha: 0.22),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 50,
                  height: 50,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.10),
                    border: Border.all(
                      color: scoreColor.withValues(alpha: 0.85),
                      width: 2.2,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '${briefing.healthScore}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          height: 1.0,
                        ),
                      ),
                      Text(
                        'SCORE',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.65),
                          fontWeight: FontWeight.w700,
                          fontSize: 7.5,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const Icon(
                            LucideIcons.sparkles,
                            size: 12,
                            color: Color(0xFF80D8FF),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            strings.t('ai_score_label').toUpperCase(),
                            style: const TextStyle(
                              color: Color(0xFF80D8FF),
                              fontWeight: FontWeight.w800,
                              fontSize: 10,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        briefing.insights.isEmpty
                            ? 'All ${vehicles.length} vehicles operating normally'
                            : briefing.insights.first.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          _heroMiniBadge(
                            const Color(0xFF4ADE80),
                            '${briefing.movingCount} Moving',
                          ),
                          const SizedBox(width: 10),
                          _heroMiniBadge(
                            const Color(0xFFFBBF24),
                            '${briefing.idleCount} Idle',
                          ),
                          const SizedBox(width: 10),
                          _heroMiniBadge(
                            Colors.white70,
                            '${briefing.totalTodayKm.toStringAsFixed(1)} km',
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // ── Conversation Feed ─────────────────────────────────────────────
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
              itemCount: _messages.length,
              itemBuilder: (ctx, i) {
                final m = _messages[i];
                if (m.isUser) {
                  return Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.of(context).size.width * 0.80,
                      ),
                      margin: const EdgeInsets.symmetric(vertical: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: <Color>[
                            Color(0xFF0F2C4C),
                            AppTheme.primaryBlue,
                          ],
                        ),
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(18),
                          topRight: Radius.circular(18),
                          bottomLeft: Radius.circular(18),
                          bottomRight: Radius.circular(5),
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: const Color(0xFF0F2C4C)
                                .withValues(alpha: 0.16),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Text(
                        m.text,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          height: 1.38,
                        ),
                      ),
                    ),
                  );
                }

                return Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.of(context).size.width * 0.90,
                    ),
                    margin: const EdgeInsets.symmetric(vertical: 6),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: theme.cardTheme.color ?? theme.cardColor,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(6),
                        topRight: Radius.circular(20),
                        bottomLeft: Radius.circular(20),
                        bottomRight: Radius.circular(20),
                      ),
                      border: Border.all(
                        color: isDark
                            ? Colors.white10
                            : const Color(0xFFE2E8F0),
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: const Color(0xFF0F172A)
                              .withValues(alpha: 0.04),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Container(
                              padding: const EdgeInsets.all(4.5),
                              decoration: BoxDecoration(
                                color: AppTheme.primaryBlue
                                    .withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: const Icon(
                                LucideIcons.sparkles,
                                size: 11.5,
                                color: AppTheme.primaryBlue,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'VAHANAI COPILOT',
                              style: TextStyle(
                                fontSize: 9.8,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.7,
                                color: mutedText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        _buildAssistantContent(m.text, isDark),
                        if (m.actions.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 11),
                          Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: m.actions
                                .map(
                                  (a) => Material(
                                    color: a.actionType == 'replay' ||
                                            a.actionType == 'recharge'
                                        ? brandGreen.withValues(alpha: 0.10)
                                        : AppTheme.primaryBlue
                                            .withValues(alpha: 0.09),
                                    borderRadius: BorderRadius.circular(10),
                                    child: InkWell(
                                      onTap: () => _handleAction(a),
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 11,
                                          vertical: 6.5,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: (a.actionType == 'replay' ||
                                                    a.actionType == 'recharge'
                                                ? brandGreen
                                                : AppTheme.primaryBlue)
                                                .withValues(alpha: 0.28),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Icon(
                                              _actionIconFor(a.actionType),
                                              size: 13.5,
                                              color: a.actionType == 'replay' ||
                                                      a.actionType == 'recharge'
                                                  ? brandGreen
                                                  : AppTheme.primaryBlue,
                                            ),
                                            const SizedBox(width: 5.5),
                                            Text(
                                              a.label,
                                              style: TextStyle(
                                                fontSize: 11.8,
                                                fontWeight: FontWeight.w700,
                                                color:
                                                    a.actionType == 'replay' ||
                                                            a.actionType ==
                                                                'recharge'
                                                        ? brandGreen
                                                        : AppTheme.primaryBlue,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                                .toList(growable: false),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),

          // ── Quick Prompt Capsules ─────────────────────────────────────────
          SizedBox(
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              itemCount: quickPrompts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) {
                final (icon, text) = quickPrompts[i];
                return Material(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.05)
                      : Colors.white,
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    onTap: () => _ask(text),
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: isDark
                              ? Colors.white12
                              : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            icon,
                            size: 13,
                            color: AppTheme.primaryBlue,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            text,
                            style: TextStyle(
                              fontSize: 11.8,
                              fontWeight: FontWeight.w600,
                              color: onSurface,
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

          // ── Executive Composer Dock ───────────────────────────────────────
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppTheme.darkSurface
                            : Colors.white,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: isDark
                              ? Colors.white12
                              : const Color(0xFFE2E8F0),
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: const Color(0xFF0F172A)
                                .withValues(alpha: 0.04),
                            blurRadius: 10,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: TextField(
                        controller: _input,
                        textInputAction: TextInputAction.send,
                        onSubmitted: _ask,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                        decoration: InputDecoration(
                          hintText: strings.t('ai_input_hint'),
                          hintStyle: TextStyle(
                            fontSize: 13,
                            color: mutedText,
                            fontWeight: FontWeight.w500,
                          ),
                          prefixIcon: Icon(
                            LucideIcons.sparkles,
                            size: 16,
                            color: AppTheme.primaryBlue.withValues(alpha: 0.7),
                          ),
                          filled: false,
                          isDense: true,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Container(
                    width: 44,
                    height: 44,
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
                      shape: BoxShape.circle,
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color:
                              const Color(0xFF349838).withValues(alpha: 0.28),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => _ask(_input.text),
                        child: const Icon(
                          LucideIcons.send,
                          color: Colors.white,
                          size: 17,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _heroMiniBadge(Color dotColor, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4.5),
        Text(
          text,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.88),
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
