import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';

import 'ble_manager.dart';
import 'device_detail_page.dart';
import 'device_info.dart';
import 'device_session.dart';
import 'glass.dart';
import 'theme_manager.dart';

// ══════════════════════════════════════════════════════════════════════════
//  ContinuousDetailPage — live view for the NON-microphone board
//  (firmware "Capnography_Continue"). Three plots, same look as the
//  microphone page:
//    1. exhale flag      (float 0 of the live packet; step trace)
//    2. pCO₂ ratio       (float 2: PD_405 / PD_470)
//    3. temperature, °C  (float 3)
//  Reached from the Monitor page by choosing "non-Microphone".
//  Auto-closes if the device disconnects while it is open.
// ══════════════════════════════════════════════════════════════════════════
class ContinuousDetailPage extends StatelessWidget {
  final DeviceSession session;
  const ContinuousDetailPage({super.key, required this.session});

  @override
  Widget build(BuildContext context) {
    final tm = ThemeManager.instance;
    const accent = ThemeManager.green;

    return ValueListenableBuilder<List<DeviceSession>>(
      valueListenable: BleManager.instance.sessionsNotifier,
      builder: (_, sessions, __) {
        if (!sessions.any((s) => s.mac == session.mac)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (Navigator.canPop(context)) Navigator.pop(context);
          });
        }
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: LiquidBackground(
            child: SafeArea(
              child: ValueListenableBuilder<int>(
                valueListenable: session.tick,
                builder: (_, __, ___) => Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DetailHeader(session: session, tm: tm, accent: accent),
                      const SizedBox(height: 14),
                      Expanded(
                        flex: 2,
                        child: _ExhaleFlagPlot(session: session, tm: tm),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        flex: 3,
                        child: _ValuePlot(
                          tm: tm,
                          title: 'pCO₂ RATIO',
                          unit: '405 / 470',
                          valueText: session.points.isEmpty
                              ? '--'
                              : session.currentCo2.toStringAsFixed(3),
                          spots: session.points.toList(),
                          color: ThemeManager.green,
                          decimals: 3,
                          minSpan: 0.02,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        flex: 3,
                        child: _ValuePlot(
                          tm: tm,
                          title: 'TEMPERATURE',
                          unit: '°C',
                          valueText: session.currentTemp.isFinite
                              ? session.currentTemp.toStringAsFixed(1)
                              : '--',
                          spots: session.tempPoints.toList(),
                          color: ThemeManager.orange,
                          decimals: 1,
                          minSpan: 1.0,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                              child: _TrackerCard(session: session, tm: tm)),
                          const SizedBox(width: 8),
                          Expanded(
                              child: AutoReconnectSwitch(
                                  session: session, tm: tm)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ── Card shell with a title and the live value on the right ──────────────
class _PlotShell extends StatelessWidget {
  final ThemeManager tm;
  final String title;
  final String valueText;
  final String unit;
  final Color color;
  final Widget child;
  const _PlotShell({
    required this.tm,
    required this.title,
    required this.valueText,
    required this.unit,
    required this.color,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(6, 12, 16, 10),
      decoration: BoxDecoration(
        color: tm.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: tm.textSub,
                    fontSize: 10,
                    letterSpacing: 2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Text(
                  valueText,
                  style: TextStyle(
                    color: color,
                    fontSize: 22,
                    fontWeight: FontWeight.w300,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (unit.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(unit,
                        style: TextStyle(color: tm.textSub, fontSize: 10)),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(child: child),
        ],
      ),
    );
  }
}

// ── 1. Exhale flag: step trace, red while the firmware says "exhale" ─────
class _ExhaleFlagPlot extends StatelessWidget {
  final DeviceSession session;
  final ThemeManager tm;
  const _ExhaleFlagPlot({required this.session, required this.tm});

  @override
  Widget build(BuildContext context) {
    final pts = session.flagPoints.toList();
    final on = session.currentBreath;
    final color = on ? ThemeManager.redChart : ThemeManager.blue;
    return _PlotShell(
      tm: tm,
      title: 'EXHALE FLAG',
      valueText: on ? 'EXHALE' : 'no exhale',
      unit: '',
      color: color,
      child: pts.length < 2
          ? Center(
              child: Text('Waiting for data…',
                  style: TextStyle(color: tm.textSub, fontSize: 11)))
          : LineChart(
              LineChartData(
                minY: -0.15,
                maxY: 1.25,
                clipData: const FlClipData.all(),
                lineTouchData: const LineTouchData(enabled: false),
                gridData: const FlGridData(show: false),
                borderData: FlBorderData(show: false),
                titlesData: const FlTitlesData(
                  topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: pts,
                    isCurved: false,
                    isStepLineChart: true,
                    color: ThemeManager.redChart,
                    barWidth: 2.2,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(
                      show: true,
                      color: ThemeManager.redChart.withValues(alpha: 0.18),
                      cutOffY: 0,
                      applyCutOffY: true,
                    ),
                  ),
                ],
              ),
              duration: Duration.zero,
            ),
    );
  }
}

// ── 2./3. Auto-ranged value trace (ratio, temperature) ───────────────────
class _ValuePlot extends StatelessWidget {
  final ThemeManager tm;
  final String title, unit, valueText;
  final List<FlSpot> spots;
  final Color color;
  final int decimals;
  final double minSpan;
  const _ValuePlot({
    required this.tm,
    required this.title,
    required this.unit,
    required this.valueText,
    required this.spots,
    required this.color,
    required this.decimals,
    required this.minSpan,
  });

  ({double lo, double hi}) _range() {
    var lo = double.infinity, hi = -double.infinity;
    for (final p in spots) {
      if (p.y < lo) lo = p.y;
      if (p.y > hi) hi = p.y;
    }
    if (!lo.isFinite) return (lo: 0.0, hi: minSpan);
    var span = hi - lo;
    if (span < minSpan) {
      final mid = (hi + lo) / 2;
      lo = mid - minSpan / 2;
      hi = mid + minSpan / 2;
      span = minSpan;
    }
    final pad = span * 0.12;
    return (lo: lo - pad, hi: hi + pad);
  }

  @override
  Widget build(BuildContext context) {
    final r = _range();
    final interval = (r.hi - r.lo) / 4;
    return _PlotShell(
      tm: tm,
      title: title,
      valueText: valueText,
      unit: unit,
      color: color,
      child: spots.length < 2
          ? Center(
              child: Text('Waiting for data…',
                  style: TextStyle(color: tm.textSub, fontSize: 11)))
          : LineChart(
              LineChartData(
                minY: r.lo,
                maxY: r.hi,
                clipData: const FlClipData.all(),
                lineTouchData: LineTouchData(
                  enabled: true,
                  handleBuiltInTouches: true,
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => Colors.black.withValues(alpha: 0.82),
                    tooltipRoundedRadius: 8,
                    getTooltipItems: (s) => s
                        .map((t) => LineTooltipItem(
                              t.y.toStringAsFixed(decimals + 1),
                              const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ))
                        .toList(),
                  ),
                ),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: interval,
                  getDrawingHorizontalLine: (_) => FlLine(
                    color: tm.border,
                    strokeWidth: 0.5,
                    dashArray: const [3, 6],
                  ),
                ),
                borderData: FlBorderData(show: false),
                titlesData: FlTitlesData(
                  topTitles:
                      const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles:
                      const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  bottomTitles:
                      const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 40,
                      interval: interval,
                      getTitlesWidget: (v, _) => Text(
                        v.toStringAsFixed(decimals),
                        style: TextStyle(
                          color: tm.textSub,
                          fontSize: 9,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: spots,
                    isCurved: true,
                    preventCurveOverShooting: true,
                    curveSmoothness: 0.25,
                    color: color,
                    barWidth: 2.2,
                    isStrokeCapRound: true,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(
                      show: true,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          color.withValues(alpha: 0.22),
                          color.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              duration: Duration.zero,
            ),
    );
  }
}

// ── Exhale-tracker / device health card ──────────────────────────────────
class _TrackerCard extends StatelessWidget {
  final DeviceSession session;
  final ThemeManager tm;
  const _TrackerCard({required this.session, required this.tm});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DeviceInfo?>(
      valueListenable: session.info,
      builder: (_, info, __) {
        String title, sub;
        Color color;
        if (session.infoChar == null) {
          title = 'Device status';
          sub = 'not in this firmware';
          color = tm.textSub;
        } else if (info == null) {
          title = 'Device status';
          sub = 'reading…';
          color = tm.textSub;
        } else if (info.hasProblem) {
          title = 'Device warning';
          final parts = <String>[];
          if (info.flashErrors > 0) parts.add('flash errors ${info.flashErrors}');
          if (info.notifyErrors > 0) parts.add('notify errors ${info.notifyErrors}');
          if (!info.historyReady) parts.add('no history buffer');
          sub = parts.join(' · ');
          color = ThemeManager.orange;
        } else if (!info.calibrated) {
          title = 'Learning breaths';
          sub = 'exhale flag starts after ~60 s';
          color = ThemeManager.cyan;
        } else {
          // For this firmware the info "threshold" field carries the breath
          // period in ms.
          final s = info.threshold / 1000.0;
          title = 'Tracking exhale';
          sub = s > 0.1
              ? 'period ${s.toStringAsFixed(1)} s · '
                  '${(60.0 / s).toStringAsFixed(0)} brpm'
              : 'ok';
          color = ThemeManager.green;
        }
        return GlassCard(
          borderRadius: 14,
          elevated: false,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                info != null && info.hasProblem
                    ? Icons.warning_amber_rounded
                    : Icons.monitor_heart_outlined,
                color: color,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title,
                        style: TextStyle(
                            color: tm.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    Text(sub,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: tm.textSub, fontSize: 10)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
