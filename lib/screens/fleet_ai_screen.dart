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
    final briefing = FleetAiEngine.analyze(
      vehicles: vehicleCubit.state.vechileListModel?.data ?? const <VehicleRecord>[],
      alerts: alertsCubit.state.alertListModel?.data ?? const <AlertItem>[],
      documents: _docs,
    );
    final intro = FleetAiEngine.answerQuery(
      query: 'status summary',
      vehicles: vehicleCubit.state.vechileListModel?.data ?? const <VehicleRecord>[],
      alerts: alertsCubit.state.alertListModel?.data ?? const <AlertItem>[],
      documents: _docs,
    );
    setState(() {
      _messages.add(
        _ChatMessage(
          isUser: false,
          text:
              'VahanAI ready (100% Free On-Device AI — Score ${briefing.healthScore}/100).\n\n${intro.answer}',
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

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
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

    final quickPrompts = <String>[
      strings.t('ai_prompt_status'),
      strings.t('ai_prompt_km'),
      strings.t('ai_prompt_safety'),
      strings.t('ai_prompt_waste'),
      strings.t('ai_prompt_expiry'),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: <Widget>[
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: <Color>[AppTheme.primaryBlue, AppTheme.primaryGreen],
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                LucideIcons.sparkles,
                size: 16,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              strings.t('ai_title'),
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ],
        ),
      ),
      body: Column(
        children: <Widget>[
          if (briefing.insights.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.primaryBlue.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppTheme.primaryBlue.withValues(alpha: 0.16),
                ),
              ),
              child: Row(
                children: <Widget>[
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: briefing.healthScore >= 80
                        ? AppTheme.primaryGreen
                        : Colors.orange,
                    child: Text(
                      '${briefing.healthScore}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '${strings.t('ai_score_label')} · ${briefing.insights.length} ${strings.t('ai_alerts_found')}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                          ),
                        ),
                        Text(
                          briefing.insights.first.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              itemCount: _messages.length,
              itemBuilder: (ctx, i) {
                final m = _messages[i];
                return Align(
                  alignment:
                      m.isUser ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.of(context).size.width * 0.84,
                    ),
                    margin: const EdgeInsets.symmetric(vertical: 5),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: m.isUser
                          ? AppTheme.primaryBlue
                          : Theme.of(context).cardColor,
                      borderRadius: BorderRadius.circular(16),
                      border: m.isUser
                          ? null
                          : Border.all(
                              color: Colors.grey.withValues(alpha: 0.2),
                            ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          m.text,
                          style: TextStyle(
                            color: m.isUser
                                ? Colors.white
                                : Theme.of(context).colorScheme.onSurface,
                            fontSize: 13.5,
                            height: 1.38,
                          ),
                        ),
                        if (m.actions.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: m.actions
                                .map(
                                  (a) => ActionChip(
                                    avatar: const Icon(
                                      LucideIcons.arrowUpRight,
                                      size: 14,
                                    ),
                                    label: Text(
                                      a.label,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    onPressed: () => _handleAction(a),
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
          SizedBox(
            height: 42,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: quickPrompts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) => ActionChip(
                label: Text(
                  quickPrompts[i],
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onPressed: () => _ask(quickPrompts[i]),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _input,
                      textInputAction: TextInputAction.send,
                      onSubmitted: _ask,
                      decoration: InputDecoration(
                        hintText: strings.t('ai_input_hint'),
                        filled: true,
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CircleAvatar(
                    backgroundColor: AppTheme.primaryGreen,
                    child: IconButton(
                      icon: const Icon(
                        LucideIcons.send,
                        color: Colors.white,
                        size: 18,
                      ),
                      onPressed: () => _ask(_input.text),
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
}
