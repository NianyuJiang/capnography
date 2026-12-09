// ════════════════════════════════════════════════════════════════════════
//  device_session.dart
//  Confidence: HIGH — I wrote the complete file in this conversation.
//  This is verbatim what I produced. AES refactor in the other
//  conversation did not change this file (it's pure data architecture).
// ════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:fl_chart/fl_chart.dart' show FlSpot;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'device_info.dart';
import 'device_names.dart';

// ══════════════════════════════════════════════════════════════════════════
//  DeviceSession
//  ─────────────────────────────────────────────────────────────────────────
//  One instance per connected device. Holds everything that belongs to
//  that device — BLE handle, subscription, waveform buffer, current values,
//  session timing, optional patient metadata.
//
//  Lives as long as the device is connected. Survives page navigation
//  because it's owned by BleManager (a singleton), not any widget.
// ══════════════════════════════════════════════════════════════════════════
/// Which board is behind a connection. Both boards advertise the same name
/// and use the same service, so the person picks it on the Monitor page.
enum DeviceKind { microphone, nonMicrophone }

/// Remembered per device id while the app runs (survives auto re-connect).
final Map<String, DeviceKind> _rememberedKinds = {};

class DeviceSession {
  static const int maxPoints = 300;

  final BluetoothDevice device;
  final int slot; // display number 1..4

  /// Optional patient/device info supplied by a QR scan.
  ///   keys: mac, name, patient, age, note
  /// `mac` is always present; everything else may be missing or empty.
  final Map<String, dynamic> meta;

  // ── BLE wiring ──
  BluetoothCharacteristic? notifyChar;
  BluetoothCharacteristic? historyChar; // device's flash-history sync char (null on old firmware)
  BluetoothCharacteristic? infoChar;    // device-info (health + event log) char; null on old firmware
  final ValueNotifier<DeviceInfo?> info = ValueNotifier(null);
  bool isDisposed = false;
  StreamSubscription? notifySub;
  StreamSubscription? stateSub;

  // ── Live data ──
  final Queue<FlSpot> points = Queue<FlSpot>();
  double currentCo2 = 0.0;
  double peakCo2 = 0.0;
  int breathCount = 0;
  double _x = 0.0;

  // Breath counting is driven by the firmware's breath_flag (rising edges),
  // not by the pCO2 value. [_breathStarts] holds recent breath-start times
  // (seconds since connect) for the rolling rate.
  static const int _rateWindowBreaths = 8;
  static const double _rateStaleSec = 15.0;
  final Queue<double> _breathStarts = Queue<double>();

  // ── Mic RMS / on-device breath_flag waveform ──
  // x = seconds since connect, so gaps between BLE notifies (the firmware
  // sends flag+RMS at ~5 Hz) show as real time gaps rather
  // than being squashed into a fixed per-sample index like [points] above.
  static const int maxRmsPoints = 400;
  // When a gap between two real samples is worth filling, insert one
  // linearly-interpolated point roughly every _rmsInterpStepSec of real
  // time between them (capped) so the line reads as a continuous trace
  // instead of jumping straight from one sample to the next.
  static const double _rmsInterpStepSec = 0.15;
  static const int _rmsInterpMaxFill = 80;

  final Queue<FlSpot> rmsPoints = Queue<FlSpot>();
  final Queue<bool> rmsBreathFlags = Queue<bool>(); // parallel to rmsPoints

  // ── Non-microphone board: exhale-flag and temperature traces ──
  // One point per live packet; x = packet index, same window as [points].
  final Queue<FlSpot> flagPoints = Queue<FlSpot>();
  final Queue<FlSpot> tempPoints = Queue<FlSpot>();
  double currentTemp = double.nan;
  double _fx = 0.0, _tx = 0.0;
  double currentRms = 0.0;
  bool currentBreath = false;

  double? _lastRmsT;
  double? _lastRmsValue;
  bool _lastBreathFlag = false;

  // ── Session timing ──
  final DateTime connectedAt = DateTime.now();
  final ValueNotifier<String> elapsedNotifier = ValueNotifier('00:00:00');
  Timer? _clock;

  // ── Per-tick notifier so widgets can rebuild just this session ──
  final ValueNotifier<int> tick = ValueNotifier(0);

  DeviceSession({
    required this.device,
    required this.slot,
    Map<String, dynamic>? meta,
  }) : meta = meta ?? const {};

  String get mac => device.remoteId.str;

  DeviceKind? get kind => _rememberedKinds[mac];
  set kind(DeviceKind? k) {
    if (k == null) {
      _rememberedKinds.remove(mac);
    } else {
      _rememberedKinds[mac] = k;
    }
    tick.value++;
  }

  String get displayName {
    final fromMeta = (meta['name'] as String?)?.trim();
    if (fromMeta != null && fromMeta.isNotEmpty) return fromMeta;
    final fromBle = bleNameOf(device);
    if (fromBle.isNotEmpty) return fromBle;
    return 'Device #$slot';
  }

  String? get patient {
    final p = (meta['patient'] as String?)?.trim();
    return (p == null || p.isEmpty) ? null : p;
  }

  void startClock() {
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      final e = DateTime.now().difference(connectedAt);
      elapsedNotifier.value =
          '${e.inHours.toString().padLeft(2, '0')}:'
          '${(e.inMinutes % 60).toString().padLeft(2, '0')}:'
          '${(e.inSeconds % 60).toString().padLeft(2, '0')}';
    });
  }

  void stopClock() {
    _clock?.cancel();
  }

  /// Process a new CO2 sample from this device.
  void addSample(double co2) {
    currentCo2 = co2;
    if (co2 > peakCo2) peakCo2 = co2;

    points.add(FlSpot(_x++, co2));
    if (points.length > maxPoints) points.removeFirst();
    tick.value++;
  }

  double get _elapsedSec =>
      DateTime.now().difference(connectedAt).inMilliseconds / 1000.0;

  /// Process a new mic RMS + breath_flag sample from this device.
  ///
  /// If real samples arrive far apart (e.g. a dropped notify), the gap since
  /// the previous real sample is backfilled with linearly-interpolated
  /// points so the plotted line doesn't visibly jump. The breath_flag
  /// itself is never interpolated -- it's a discrete on-device decision, so
  /// backfilled points carry whatever flag was active *before* this new
  /// sample, and the color only switches at the real sample where the
  /// firmware actually reported the change.
  void addRmsSample(double rms, bool breath) {
    final t = _elapsedSec;

    if (_lastRmsT != null && _lastRmsValue != null) {
      final gap = t - _lastRmsT!;
      if (gap > _rmsInterpStepSec * 1.5) {
        final fillCount = ((gap / _rmsInterpStepSec).floor() - 1)
            .clamp(0, _rmsInterpMaxFill)
            .toInt();
        for (int i = 1; i <= fillCount; i++) {
          final frac = i / (fillCount + 1);
          _pushRmsPoint(
            _lastRmsT! + gap * frac,
            _lastRmsValue! + (rms - _lastRmsValue!) * frac,
            _lastBreathFlag,
          );
        }
      }
    }

    _pushRmsPoint(t, rms, breath);
    flagPoints.add(FlSpot(_fx++, breath ? 1.0 : 0.0));
    if (flagPoints.length > maxPoints) flagPoints.removeFirst();

    // Rising edge of the on-device breath_flag = one breath.
    if (breath && !_lastBreathFlag) {
      breathCount++;
      _breathStarts.add(t);
      while (_breathStarts.length > _rateWindowBreaths) {
        _breathStarts.removeFirst();
      }
    }

    _lastRmsT = t;
    _lastRmsValue = rms;
    _lastBreathFlag = breath;
    currentRms = rms;
    currentBreath = breath;
    tick.value++;
  }

  /// Temperature (deg C) from float 3 of the live packet.
  void addTempSample(double c) {
    currentTemp = c;
    tempPoints.add(FlSpot(_tx++, c));
    if (tempPoints.length > maxPoints) tempPoints.removeFirst();
  }

  void _pushRmsPoint(double t, double value, bool breath) {
    rmsPoints.add(FlSpot(t, value));
    rmsBreathFlags.add(breath);
    if (rmsPoints.length > maxRmsPoints) {
      rmsPoints.removeFirst();
      rmsBreathFlags.removeFirst();
    }
  }

  void resetStats() {
    peakCo2 = 0;
    breathCount = 0;
    _breathStarts.clear();
    tick.value++;
  }

  double get breathRate {
    // Rolling rate over the last few breaths (breaths/min). 0 if fewer than
    // two breaths, or if the last breath was a while ago (apnea / idle).
    if (_breathStarts.length < 2) return 0;
    if (_elapsedSec - _breathStarts.last > _rateStaleSec) return 0;
    final span = _breathStarts.last - _breathStarts.first;
    if (span <= 0) return 0;
    return (_breathStarts.length - 1) * 60.0 / span;
  }

  Future<void> dispose() async {
    isDisposed = true;
    stopClock();
    await notifySub?.cancel();
    await stateSub?.cancel();
    elapsedNotifier.dispose();
    info.dispose();
    tick.dispose();
  }
}
