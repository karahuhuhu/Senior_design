import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../main.dart'; // for TandonitesTag

// --------------------
// Models
// --------------------

class EspData {
  final int bpm;
  final double? tempC;
  final String pose; // BACK/TUMMY/LEFT/RIGHT/UNKNOWN
  final double ax, ay, az;

  EspData({
    required this.bpm,
    required this.tempC,
    required this.pose,
    required this.ax,
    required this.ay,
    required this.az,
  });

  factory EspData.fromJson(Map<String, dynamic> j) {
    final bpmVal = (j['bpm'] is num) ? (j['bpm'] as num).toInt() : 0;

    double? temp;
    final t = j['temp_c'];
    if (t is num) temp = t.toDouble();

    final pose = (j['pose'] ?? 'UNKNOWN').toString();

    final accel = (j['accel_g'] is Map) ? (j['accel_g'] as Map) : {};
    final ax = (accel['x'] is num) ? (accel['x'] as num).toDouble() : 0.0;
    final ay = (accel['y'] is num) ? (accel['y'] as num).toDouble() : 0.0;
    final az = (accel['z'] is num) ? (accel['z'] as num).toDouble() : 0.0;

    return EspData(bpm: bpmVal, tempC: temp, pose: pose, ax: ax, ay: ay, az: az);
  }
}

class _DemoGen {
  final rng = Random();
  double simBpm = 120;
  double simTemp = 36.6;
  int ticks = 0;

  EspData next({required int highTh, required int lowTh}) {
    ticks++;

    // bpm
    const baseline = 125.0;
    final drift = (baseline - simBpm) * 0.06;
    final noise = (rng.nextDouble() - 0.5) * 6.0;
    if (ticks % (rng.nextInt(16) + 20) == 0) {
      simBpm = max(simBpm, highTh + 25);
    }
    if (simBpm > baseline + 10) {
      simBpm -= 6;
    } else {
      simBpm += drift + noise;
    }
    final bpm = simBpm.clamp(50.0, 220.0).round();

    // temp
    simTemp += (rng.nextDouble() - 0.5) * 0.06;
    final temp = simTemp.clamp(35.5, 38.8);

    // pose
    const poses = ["BACK", "LEFT", "RIGHT", "TUMMY"];
    final pose = poses[(ticks ~/ 40) % poses.length];

    // accel (fake)
    final ax = (rng.nextDouble() - 0.5) * 0.1;
    final ay = (rng.nextDouble() - 0.5) * 0.1;
    final az = 1.0 + (rng.nextDouble() - 0.5) * 0.1;

    return EspData(bpm: bpm, tempC: temp, pose: pose, ax: ax, ay: ay, az: az);
  }
}

// --------------------
// Setup Page
// --------------------

class SetupPage extends StatefulWidget {
  const SetupPage({super.key});

  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  final _ipController = TextEditingController(text: "192.168.1.107"); // update this
  final _ageController = TextEditingController(text: "1"); // months

  @override
  void dispose() {
    _ipController.dispose();
    _ageController.dispose();
    super.dispose();
  }

  void _start() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MonitorPage(
          ageMonths: int.tryParse(_ageController.text) ?? 1,
          host: _ipController.text.trim(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Baby Monitor Setup"),
        actions: const [TandonitesTag()],
      ),
      body: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    TextField(
                      controller: _ipController,
                      decoration: const InputDecoration(
                        labelText: "ESP32 Host",
                        hintText: "e.g. 192.168.1.107   or   172.20.10.4",
                        prefixIcon: Icon(Icons.wifi),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _ageController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: "Baby Age (months)",
                        prefixIcon: Icon(Icons.cake),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _start,
                      icon: const Icon(Icons.monitor_heart),
                      label: const Text("Start Monitoring"),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              "Tip: If emulator cannot reach ESP32 over hotspot/Wi-Fi, use a real phone or a laptop proxy (10.0.2.2).",
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

// --------------------
// Monitor Page (BPM + TEMP + IMU)
// --------------------

class MonitorPage extends StatefulWidget {
  final int ageMonths;
  final String host; // "ip" or "ip:port"

  const MonitorPage({super.key, required this.ageMonths, required this.host});

  @override
  State<MonitorPage> createState() => _MonitorPageState();
}

class _MonitorPageState extends State<MonitorPage> {
  Timer? _timer;

  bool _demoMode = false;
  bool _connected = false;

  EspData? _data;
  String? _lastErr;

  bool _alarmEnabled = true;
  bool _alarmShowing = false;
  bool _inAbnormalZone = false;

  final _demo = _DemoGen();

  int get _highThreshold {
    final m = widget.ageMonths;
    if (m <= 1) return 180;
    if (m <= 12) return 170;
    return 160;
  }

  int get _lowThreshold {
    final m = widget.ageMonths;
    if (m <= 1) return 80;
    return 70;
  }

  @override
  void initState() {
    super.initState();
    _startPolling();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Uri _uri(String path) => Uri.parse("http://${widget.host}$path");

  Future<EspData> _fetchData() async {
    final res = await http.get(_uri("/data")).timeout(const Duration(seconds: 2));
    if (res.statusCode != 200) {
      throw Exception("HTTP ${res.statusCode}: ${res.body}");
    }
    final j = jsonDecode(res.body);
    if (j is! Map<String, dynamic>) {
      throw Exception("Bad JSON: ${res.body}");
    }
    return EspData.fromJson(j);
    }

  Future<bool> _calibrate() async {
    // NOTE: /calibrate blocks ~24 seconds on ESP32. Use a longer timeout.
    final res = await http.get(_uri("/calibrate")).timeout(const Duration(seconds: 35));
    if (res.statusCode != 200) return false;
    final j = jsonDecode(res.body);
    if (j is Map && j["calibrated"] == true) return true;
    return false;
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      try {
        final d = _demoMode
            ? _demo.next(highTh: _highThreshold, lowTh: _lowThreshold)
            : await _fetchData();

        if (!mounted) return;

        setState(() {
          _data = d;
          _connected = true;
          _lastErr = null;
        });

        _handleAlarmLogic(d.bpm);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _connected = false;
          _lastErr = e.toString();
        });
      }
    });
  }

  void _handleAlarmLogic(int bpm) {
    if (!_alarmEnabled) return;

    final highNow = bpm > _highThreshold;
    final lowNow = bpm < _lowThreshold;

    if ((highNow || lowNow) && !_inAbnormalZone) {
      _showAbnormalAlarmDialog(bpm, highNow);
    }
    _inAbnormalZone = highNow || lowNow;
  }

  Future<void> _showAbnormalAlarmDialog(int bpm, bool isHigh) async {
    if (_alarmShowing) return;
    _alarmShowing = true;

    final title = isHigh ? "🚨 High Heart Rate Alert" : "🚨 Low Heart Rate Alert";
    final limit = isHigh ? _highThreshold : _lowThreshold;

    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(title),
        content: Text("BPM: $bpm\nThreshold: $limit"),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text("OK")),
        ],
      ),
    );

    _alarmShowing = false;
  }

  Future<void> _confirmAndCalibrate() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text("Calibrate IMU"),
        content: const Text(
          "This takes ~24 seconds.\n\n"
          "Order: BACK → TUMMY → LEFT → RIGHT\n"
          "Hold the sensor still on each orientation.\n\n"
          "Proceed?",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("Cancel")),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text("Start")),
        ],
      ),
    );

    if (ok != true) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Calibrating... keep sensor still (about 24s)")),
    );

    bool success = false;
    try {
      if (_demoMode) {
        await Future.delayed(const Duration(seconds: 2));
        success = true;
      } else {
        success = await _calibrate();
      }
    } catch (_) {
      success = false;
    }

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(success ? "Calibration ✅" : "Calibration ❌ (check ESP32/IMU)")),
    );
  }

  Color _statusColor() {
    if (_demoMode) return Colors.purple;
    return _connected ? Colors.green : Colors.red;
  }

  String _statusText() {
    if (_demoMode) return "Demo Mode (simulated)";
    return _connected ? "Connected" : "Disconnected";
  }

  Widget _metricTile({
    required IconData icon,
    required String title,
    required String value,
    String? subtitle,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(icon, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle, style: const TextStyle(color: Colors.black54)),
                  ],
                ],
              ),
            ),
            Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;

    final bpmStr = (d == null) ? "--" : d.bpm.toString();
    final tempStr = (d?.tempC == null) ? "--" : d!.tempC!.toStringAsFixed(2);
    final poseStr = (d == null) ? "--" : d.pose;
    final accelStr = (d == null)
        ? "--"
        : "x:${d.ax.toStringAsFixed(2)}  y:${d.ay.toStringAsFixed(2)}  z:${d.az.toStringAsFixed(2)}";

    return Scaffold(
      appBar: AppBar(
        title: const Text("Live Monitor"),
        actions: const [TandonitesTag()],
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          // Top status card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Chip(
                        label: Text(_statusText()),
                        avatar: Icon(Icons.circle, color: _statusColor(), size: 14),
                      ),
                      Chip(label: Text("ESP32: ${widget.host}")),
                      Chip(label: Text("Age: ${widget.ageMonths} mo")),
                      Chip(label: Text("Hi: $_highThreshold  Lo: $_lowThreshold")),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile(
                    value: _demoMode,
                    onChanged: (v) {
                      setState(() => _demoMode = v);
                      _startPolling();
                    },
                    title: const Text("Demo mode"),
                    subtitle: const Text("Use simulated BPM / TEMP / IMU data"),
                    contentPadding: EdgeInsets.zero,
                  ),
                  const Divider(),
                  Row(
                    children: [
                      Expanded(
                        child: SwitchListTile(
                          value: _alarmEnabled,
                          onChanged: (v) => setState(() => _alarmEnabled = v),
                          title: const Text("Alarm"),
                          subtitle: const Text("Age-based BPM alerts"),
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: _confirmAndCalibrate,
                        icon: const Icon(Icons.tune),
                        label: const Text("Calibrate IMU"),
                      ),
                    ],
                  ),
                  if (_lastErr != null && !_demoMode) ...[
                    const SizedBox(height: 8),
                    Text(
                      "Last error: $_lastErr",
                      style: const TextStyle(color: Colors.red),
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 10),

          // Metrics
          _metricTile(
            icon: Icons.favorite,
            title: "Heart Rate (BPM)",
            value: bpmStr,
            subtitle: "Triggers alarm if outside thresholds",
          ),
          _metricTile(
            icon: Icons.thermostat,
            title: "Temperature (°C)",
            value: tempStr,
            subtitle: "TMP36/MCP9700 style conversion",
          ),
          _metricTile(
            icon: Icons.screen_rotation,
            title: "Pose",
            value: poseStr,
            subtitle: "From MPU9250 accel classification",
          ),
          _metricTile(
            icon: Icons.science,
            title: "Accel (g)",
            value: accelStr,
          ),

          const SizedBox(height: 10),

          // Actions
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _startPolling,
                  icon: const Icon(Icons.refresh),
                  label: const Text("Retry / Refresh"),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}