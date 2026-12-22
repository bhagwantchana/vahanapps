import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/models/report_model.dart';
import 'package:fleet_monitor/models/model_helpers.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/report_repository.dart';
import 'package:fleet_monitor/screens/trip_replay_screen.dart';
import 'package:fleet_monitor/widgets/app_logo.dart';
import 'package:fleet_monitor/widgets/drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/services/report_pdf_builder.dart';

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key, this.initialReportKey, this.onSelectTab});

  final String? initialReportKey;

  /// Lets the shared drawer switch dashboard tabs from this screen.
  final ValueChanged<int>? onSelectTab;

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  final ReportRepository _reportRepository = ReportRepository();
  ReportData? _reportData;
  String _reportKey = 'daily_running';
  String _period = 'daily';
  final String _groupBy = 'vehicle';
  final String _dueStatus = 'all';
  int _vehicleId = 0;
  String? _fromDate;
  String? _toDate;
  bool _isLoading = false;
  bool _isExporting = false;
  bool _isPdfExporting = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    if (widget.initialReportKey != null && widget.initialReportKey!.isNotEmpty) {
      _reportKey = widget.initialReportKey!;
    }
    _fetchReport();
  }

  Future<void> _fetchReport({bool includeExport = false}) async {
    setState(() {
      _isLoading = !includeExport;
      _error = '';
      if (includeExport) {
        _isExporting = true;
      }
    });

    try {
      final result = await _reportRepository.fetchReports(
        reportKey: _reportKey,
        period: _period,
        vehicleId: _vehicleId,
        dueStatus: _dueStatus,
        groupBy: _groupBy,
        fromDate: _fromDate,
        toDate: _toDate,
        includeExport: includeExport,
      );

      if (!mounted) {
        return;
      }

      if (includeExport) {
        await _exportCsv(result.data?.exportData);
      }

      setState(() {
        _reportData = result.data;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _error = error.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isExporting = false;
        });
      }
    }
  }

  Future<void> _exportCsv(ReportExport? export) async {
    if (export == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.of(context).t('export_unavailable'))),
      );
      return;
    }

    final bytes = export.decodeBytes();
    if (bytes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.of(context).t('export_failed'))),
      );
      return;
    }

    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/${export.fileName}');
    await file.writeAsBytes(bytes, flush: true);
    await Share.shareXFiles(
      <XFile>[XFile(file.path)],
      text: 'Fleet report export',
    );
  }

  Future<void> _exportPdf() async {
    final report = _reportData;
    if (report == null || report.isEmpty || _isPdfExporting) return;

    setState(() => _isPdfExporting = true);
    try {
      final strings = AppStrings.of(context);
      final bytes = await ReportPdfBuilder.build(
        report,
        fallbackTitle: '${strings.t('reports')} (${_reportKey.replaceAll('_', ' ')})',
      );
      final dir = await getTemporaryDirectory();
      final safeKey = _reportKey.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final stamp = _fromDate ?? _ymd(DateTime.now());
      final file = File('${dir.path}/vahanconnect_${safeKey}_$stamp.pdf');
      await file.writeAsBytes(bytes, flush: true);
      if (!mounted) return;
      await Share.shareXFiles(
        <XFile>[XFile(file.path)],
        text: 'VahanConnect PDF Report',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.of(context).t('export_failed'))),
      );
    } finally {
      if (mounted) {
        setState(() => _isPdfExporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _reportData;
    final meta = report?.meta ?? const ReportMeta();

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      drawer: AppDrawer(onSelectTab: widget.onSelectTab, activeTab: 3),
      appBar: AppBar(
        elevation: 0,
        automaticallyImplyLeading: false,
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(LucideIcons.menu),
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        title: const AppLogo(),
        actions: <Widget>[
          if (_reportData != null && !_reportData!.isEmpty) ...<Widget>[
            IconButton(
              tooltip: AppStrings.of(context).t('export_pdf'),
              icon: _isPdfExporting
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.primaryGreen),
                    )
                  : Icon(LucideIcons.fileText, color: AppTheme.primaryBlue, size: 20),
              onPressed: _isPdfExporting ? null : _exportPdf,
            ),
            IconButton(
              tooltip: AppStrings.of(context).t('share_report_summary'),
              icon: Icon(LucideIcons.share2, color: Theme.of(context).colorScheme.onSurface, size: 19),
              onPressed: () {
                final r = _reportData!;
                final lines = <String>[
                  'VahanConnect Report ($_reportKey)',
                  if (r.fromDate.isNotEmpty) 'Period: ${r.fromDate} - ${r.toDate}',
                  for (final c in r.summaryCards) '${c.label}: ${c.value}',
                ];
                Share.share(lines.join('\n'));
              },
            ),
          ],
          IconButton(
            icon: _isExporting
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.primaryBlue),
                  )
                : Icon(LucideIcons.download, color: Theme.of(context).colorScheme.onSurface, size: 20),
            onPressed: _isExporting ? null : () => _fetchReport(includeExport: true),
          ),
        ],
      ),
      body: _isLoading && report == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: <Widget>[
                _buildModernFilterHub(meta),
                if (_error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(12)),
                      child: Row(
                        children: [
                          Icon(LucideIcons.alertCircle, size: 16, color: Colors.red),
                          const SizedBox(width: 8),
                          Expanded(child: Text(_error, style: const TextStyle(color: Colors.red, fontSize: 12, fontWeight: FontWeight.w600))),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _fetchReport,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      children: <Widget>[
                        _buildDateRangeBar(report),
                        if (report != null && !report.isEmpty) ...<Widget>[
                          const SizedBox(height: 8),
                          _buildOverspeedMapShortcut(report),
                        ],
                        const SizedBox(height: 12),
                        if (report != null && report.isEmpty)
                          _buildEmptyState(report)
                        else ...<Widget>[
                          _buildPremiumSummary(report?.summaryCards ?? const <ReportSummaryCard>[]),
                          const SizedBox(height: 24),
                          _buildPremiumChart(report?.chart ?? const ReportChart()),
                          const SizedBox(height: 24),
                          _buildModernTable(report?.rows ?? const <Map<String, dynamic>>[]),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildOverspeedMapShortcut(ReportData report) {
    VehicleRecord? matchedVehicle;
    try {
      final list =
          context.read<VehicleCubit>().state.vechileListModel?.data ??
              const <VehicleRecord>[];
      if (_vehicleId > 0) {
        matchedVehicle = list.where((v) => v.id == _vehicleId).firstOrNull;
      } else if (list.length == 1) {
        matchedVehicle = list.first;
      }
    } catch (_) {}

    DateTime? parseStart(String ymd) {
      if (ymd.trim().isEmpty) return null;
      return DateTime.tryParse('${ymd.trim()}T00:00:00');
    }

    DateTime? parseEnd(String ymd) {
      if (ymd.trim().isEmpty) return null;
      return DateTime.tryParse('${ymd.trim()}T23:59:59');
    }

    final fromDt = parseStart(_fromDate ?? report.fromDate);
    final toDt = parseEnd(_toDate ?? report.toDate);

    return Align(
      alignment: Alignment.centerRight,
      child: TextButton.icon(
        onPressed: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => TripReplayScreen(
                initialVehicle: matchedVehicle,
                initialFrom: fromDt,
                initialTo: toDt,
              ),
            ),
          );
        },
        icon: const Icon(LucideIcons.gauge, size: 15, color: Colors.redAccent),
        label: Text(
          matchedVehicle != null
              ? 'View Overspeed Spots on Map (${matchedVehicle.displayName})'
              : 'View Overspeed Spots on Replay Map',
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppTheme.primaryBlue,
          ),
        ),
        style: TextButton.styleFrom(
          backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.08),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  /// Human date like "26 Aug 2026" from the server's "2026-08-26".
  String _prettyDate(String ymd) {
    final parts = ymd.split('-');
    if (parts.length != 3) return ymd;
    const months = <String>['', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final m = int.tryParse(parts[1]) ?? 0;
    final d = int.tryParse(parts[2]) ?? 0;
    if (m < 1 || m > 12 || d < 1) return ymd;
    return '$d ${months[m]} ${parts[0]}';
  }

  String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        Widget preset(String title, DateTime from, DateTime to) => ListTile(
              leading: Icon(LucideIcons.calendar, size: 18, color: AppTheme.primaryBlue),
              title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
              onTap: () {
                Navigator.pop(sheetCtx);
                setState(() {
                  _fromDate = _ymd(from);
                  _toDate = _ymd(to);
                });
                _fetchReport();
              },
            );
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Text(
                    AppStrings.of(context).t('date_range'),
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
                  ),
                ),
                preset(AppStrings.of(context).t('today'), now, now),
                preset(
                  AppStrings.of(context).t('yesterday'),
                  now.subtract(const Duration(days: 1)),
                  now.subtract(const Duration(days: 1)),
                ),
                preset(AppStrings.of(context).t('last_7_days'), now.subtract(const Duration(days: 6)), now),
                preset(AppStrings.of(context).t('last_30_days'), now.subtract(const Duration(days: 29)), now),
                ListTile(
                  leading: Icon(LucideIcons.calendarRange, size: 18, color: AppTheme.primaryGreen),
                  title: Text(
                    AppStrings.of(context).t('custom_range'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onTap: () async {
                    Navigator.pop(sheetCtx);
                    final picked = await showDateRangePicker(
                      context: context,
                      firstDate: now.subtract(const Duration(days: 180)),
                      lastDate: now,
                    );
                    if (picked != null && mounted) {
                      setState(() {
                        _fromDate = _ymd(picked.start);
                        _toDate = _ymd(picked.end);
                      });
                      _fetchReport();
                    }
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Always-visible bar stating which period this report covers. Tapping
  /// switches quickly between Today, Yesterday, Last 7 Days, 30 Days or Custom.
  Widget _buildDateRangeBar(ReportData? report) {
    final from = report?.fromDate ?? '';
    final to = report?.toDate ?? '';
    final label = (from.isEmpty || to.isEmpty)
        ? 'Last 7 days'
        : (from == to
            ? _prettyDate(from)
            : '${_prettyDate(from)}  –  ${_prettyDate(to)}');
    final isMaintenance = _reportKey == 'maintenance_due';
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: isMaintenance ? null : _pickDateRange,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.primaryBlue.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: <Widget>[
            Icon(LucideIcons.calendarDays, size: 16, color: AppTheme.primaryBlue),
            const SizedBox(width: 8),
            Text('Period: ',
                style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.grey.shade600,
                    fontWeight: FontWeight.w600)),
            Expanded(
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.primaryBlue)),
            ),
            if (!isMaintenance)
              Icon(LucideIcons.chevronDown, size: 16, color: AppTheme.primaryBlue),
          ],
        ),
      ),
    );
  }

  /// Clear "nothing here" state, so an empty period never renders as a blank
  /// page. Names the exact date window it looked in.
  Widget _buildEmptyState(ReportData report) {
    final from = report.fromDate;
    final to = report.toDate;
    final range = (from.isEmpty || to.isEmpty)
        ? 'the last 7 days'
        : '${_prettyDate(from)} – ${_prettyDate(to)}';
    return Padding(
      padding: const EdgeInsets.only(top: 60),
      child: Column(
        children: <Widget>[
          Icon(LucideIcons.fileText, size: 46, color: Colors.grey.shade400),
          const SizedBox(height: 14),
          Text('No records in this period',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Colors.grey.shade700)),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Text(
              'Nothing was recorded for $range. Try another report or a different vehicle.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: Colors.grey.shade500),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModernFilterHub(ReportMeta meta) {
    return Container(
      color: Theme.of(context).cardColor,
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            _filterBubble('Report', _reportKey, meta.reportOptions, (val) {
              setState(() => _reportKey = val);
              _fetchReport();
            }),
            const SizedBox(width: 10),
            _filterBubble('Period', _period, meta.periodOptions, (val) {
              setState(() => _period = val);
              _fetchReport();
            }),
            const SizedBox(width: 10),
            _filterBubble('Vehicle', _vehicleId.toString(), [
              const ReportOption(key: '0', label: 'All Vehicles'),
              ...meta.vehicleOptions.map((v) => ReportOption(key: v.id.toString(), label: v.label)),
            ], (val) {
              setState(() => _vehicleId = int.parse(val));
              _fetchReport();
            }),
          ],
        ),
      ),
    );
  }

  Widget _filterBubble(String label, String current, List<ReportOption> options, Function(String) onSelect) {
    if (options.isEmpty) {
      return const SizedBox.shrink();
    }
    final selectedLabel = options.firstWhere((o) => o.key == current, orElse: () => options.first).label;
    return GestureDetector(
      onTap: () => _showFilterPicker(label, options, current, onSelect),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(100),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Row(
          children: [
            Text('$label: ', style: TextStyle(fontSize: 11, color: Colors.grey.shade600, fontWeight: FontWeight.w600)),
            Text(selectedLabel, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onSurface)),
            const SizedBox(width: 4),
            Icon(LucideIcons.chevronDown, size: 14, color: Colors.grey),
          ],
        ),
      ),
    );
  }

  void _showFilterPicker(String title, List<ReportOption> options, String current, Function(String) onSelect) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (context) => SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(AppStrings.of(context).tf('select_title', {'title': title}), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              const SizedBox(height: 16),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: options.length,
                  itemBuilder: (context, i) {
                    final opt = options[i];
                    final isSelected = opt.key == current;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(opt.label, style: TextStyle(fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500, color: isSelected ? AppTheme.primaryBlue : Theme.of(context).colorScheme.onSurface)),
                      trailing: isSelected ? Icon(LucideIcons.check, color: AppTheme.primaryBlue, size: 20) : null,
                      onTap: () {
                        onSelect(opt.key);
                        Navigator.pop(context);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }



  Widget _buildPremiumSummary(List<ReportSummaryCard> cards) {
    if (cards.isEmpty) return const SizedBox.shrink();
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: cards.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 2.2,
      ),
      itemBuilder: (context, index) {
        final card = cards[index];
        final colors = [AppColors.primary, Colors.green, Colors.orange, Colors.purple, Colors.blue];
        final color = colors[index % colors.length];
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)],
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
                child: Icon(_getIconForLabel(card.label), color: color, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(card.label, style: TextStyle(color: Colors.grey.shade500, fontSize: 10, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
                    Text(card.value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.w900)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  IconData _getIconForLabel(String label) {
    final lower = label.toLowerCase();
    if (lower.contains('distance') || lower.contains('km')) return LucideIcons.mapPin;
    if (lower.contains('fuel')) return LucideIcons.fuel;
    if (lower.contains('speed')) return LucideIcons.gauge;
    if (lower.contains('time') || lower.contains('idle')) return LucideIcons.clock;
    if (lower.contains('cost')) return LucideIcons.indianRupee;
    return LucideIcons.barChart;
  }

  Widget _buildPremiumChart(ReportChart chart) {
    final hasData = chart.series.any((series) => series.data.isNotEmpty);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(AppStrings.of(context).t('visual_analytics'), style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w900, fontSize: 16)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(8)),
                child: Text(chart.type.toUpperCase(), style: const TextStyle(color: AppTheme.primaryBlue, fontSize: 10, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          const SizedBox(height: 24),
          SizedBox(
            height: 220,
            child: hasData ? _chartWidget(chart) : Center(child: Text(AppStrings.of(context).t('no_chart_data'))),
          ),
        ],
      ),
    );
  }

  Widget _chartWidget(ReportChart chart) {
    if (chart.type == 'line') {
      return _lineChart(chart);
    }
    if (chart.type == 'donut') {
      return _pieChart(chart);
    }
    return _barChart(chart);
  }

  Widget _lineChart(ReportChart chart) {
    final primary = chart.series.isNotEmpty ? chart.series.first : const ReportSeries();
    if (primary.data.isEmpty) {
      return Center(child: Text(AppStrings.of(context).t('no_chart_data')));
    }

    final spots = <FlSpot>[];
    for (var i = 0; i < primary.data.length; i++) {
      spots.add(FlSpot(i.toDouble(), primary.data[i]));
    }

    final maxY = primary.data.reduce((a, b) => a > b ? a : b);
    return LineChart(
      LineChartData(
        gridData: const FlGridData(show: true),
        borderData: FlBorderData(show: false),
        minY: 0,
        maxY: maxY <= 0 ? 10 : maxY * 1.2,
        lineBarsData: <LineChartBarData>[
          LineChartBarData(
            spots: spots,
            isCurved: true,
            color: AppTheme.primaryBlue,
            barWidth: 3,
            belowBarData: BarAreaData(
              show: true,
              color: AppTheme.primaryBlue.withValues(alpha: 0.12),
            ),
            dotData: const FlDotData(show: false),
          ),
        ],
        titlesData: const FlTitlesData(
          topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
        ),
      ),
    );
  }

  Widget _barChart(ReportChart chart) {
    final primary = chart.series.isNotEmpty ? chart.series.first : const ReportSeries();
    if (primary.data.isEmpty) {
      return Center(child: Text(AppStrings.of(context).t('no_chart_data')));
    }

    final groups = <BarChartGroupData>[];
    for (var i = 0; i < primary.data.length; i++) {
      groups.add(
        BarChartGroupData(
          x: i,
          barRods: <BarChartRodData>[
            BarChartRodData(
              toY: primary.data[i],
              color: AppTheme.primaryGreen,
              width: 16,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
            ),
          ],
        ),
      );
    }

    return BarChart(
      BarChartData(
        gridData: const FlGridData(show: true),
        borderData: FlBorderData(show: false),
        titlesData: const FlTitlesData(
          topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
        ),
        barGroups: groups,
      ),
    );
  }

  Widget _pieChart(ReportChart chart) {
    final primary = chart.series.isNotEmpty ? chart.series.first : const ReportSeries();
    if (primary.data.isEmpty) {
      return Center(child: Text(AppStrings.of(context).t('no_chart_data')));
    }

    final colors = <Color>[
      AppTheme.primaryBlue,
      AppTheme.primaryGreen,
      Colors.orange,
      Colors.deepPurple,
      AppColors.red,
    ];

    final sections = <PieChartSectionData>[];
    for (var i = 0; i < primary.data.length; i++) {
      final category = i < chart.categories.length ? chart.categories[i] : 'Item ${i + 1}';
      sections.add(
        PieChartSectionData(
          value: primary.data[i],
          color: colors[i % colors.length],
          title: '${category.split(' ').first}\n${primary.data[i].toStringAsFixed(0)}',
          radius: 70,
          titleStyle: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      );
    }

    return PieChart(PieChartData(sections: sections, centerSpaceRadius: 30));
  }

  Widget _buildModernTable(List<Map<String, dynamic>> rows) {
    if (rows.isEmpty) return const SizedBox.shrink();

    final columns = rows.first.keys.toList(growable: false);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(AppStrings.of(context).t('detailed_report_data'), style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w900, fontSize: 16)),
          ),
          const SizedBox(height: 16),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowColor: WidgetStateProperty.all(Theme.of(context).colorScheme.surfaceContainerHighest),
              horizontalMargin: 20,
              columnSpacing: 30,
              headingRowHeight: 48,
              dataRowMinHeight: 48,
              dataRowMaxHeight: 56,
              border: TableBorder(horizontalInside: BorderSide(color: Colors.grey.shade100, width: 1)),
              columns: columns
                  .map((column) => DataColumn(
                        label: Text(humanizeSnakeCase(column), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: AppColors.accent)),
                      ))
                  .toList(),
              rows: rows
                  .take(30)
                  .map((row) => DataRow(
                        cells: columns.map((column) => DataCell(Text((row[column] ?? '').toString(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface)))).toList(),
                      ))
                  .toList(),
            ),
          ),
          if (rows.length > 30)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Text(
                AppStrings.of(context).tf('showing_rows_export', <String, String>{
                  'shown': '30',
                  'total': '${rows.length}',
                }),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade600,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
