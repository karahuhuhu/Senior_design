import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

void main() {
  runApp(const BabyMonitorApp());
}

class BabyMonitorApp extends StatelessWidget {
  const BabyMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Baby Monitor',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.purple),
      home: const SetupPage(),
    );
  }
}

/// --------------------
/// SETUP PAGE
/// --------------------
class SetupPage extends StatefulWidget {
  const SetupPage({super.key});

  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  final _esp32IpController = TextEditingController(text: "192.168.1.100");

  // If backend is running on your laptop:
  // - Android emulator uses: http://10.0.2.2:3000
  // - Physical phone uses: http://<your-laptop-LAN-IP>:3000
  final _backendController = TextEditingController(text: "http://10.0.2.2:3000");

  final _nameController = TextEditingController(text: "Emma");
  final _ageController = TextEditingController(text: "8");

  bool _loading = false;
  String? _err;

  Future<int> _createUserProfile() async {
    final backend = _backendController.text.trim();
    final url = Uri.parse("$backend/users");

    final res = await http
        .post(
          url,
          headers: {"Content-Type": "application/json"},
          body: jsonEncode({
            "name": _nameController.text.trim(),
            "age_months": int.tryParse(_ageController.text) ?? 1,
          }),
        )
        .timeout(const Duration(seconds: 4));

    if (res.statusCode != 200) {
      throw Exception("Create user failed: HTTP ${res.statusCode} ${res.body}");
    }

    final data = jsonDecode(res.body);
    final id = data["id"];
    if (id is int) return id;
    if (id is num) return id.toInt();
    throw Exception("Bad response: ${res.body}");
  }

  Future<void> _start() async {
    setState(() {
      _loading = true;
      _err = null;
    });

    try {
      final userId = await _createUserProfile();

      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LiveMonitorPage(
            userId: userId,
            age: int.tryParse(_ageController.text) ?? 1,
            esp32Host: _esp32IpController.text.trim(),
            backendBaseUrl: _backendController.text.trim(),
            alarmEnabledInitial: true,
          ),
        ),
      );
    } catch (e) {
      setState(() => _err = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _esp32IpController.dispose();
    _backendController.dispose();
    _nameController.dispose();
    _ageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Baby Monitor Setup")),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            TextField(
              controller: _backendController,
              decoration: const InputDecoration(labelText: "Backend Base URL (Node)"),
            ),
            TextField(
              controller: _esp32IpController,
              decoration: const InputDecoration(labelText: "ESP32 IP"),
            ),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: "Baby Name"),
            ),
            TextField(
              controller: _ageController,
              decoration: const InputDecoration(labelText: "Baby Age (months)"),
              keyboardType: TextInputType.number,
            ),
            const SizedBox(height: 18),
            if (_err != null)
              Text(_err!, style: const TextStyle(color: Colors.red)),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: _loading ? null : _start,
              child: Text(_loading ? "Saving..." : "Start Monitoring"),
            ),
          ],
        ),
      ),
    );
  }
}

/// --------------------
/// LIVE MONITOR PAGE
/// --------------------
class LiveMonitorPage extends StatefulWidget {
  final int userId;
  final int age;
  final String esp32Host;
  final String backendBaseUrl;
  final bool alarmEnabledInitial;

  const LiveMonitorPage({
    super.key,
    required this.userId,
    required this.age,
    required this.esp32Host,
    required this.backendBaseUrl,
    required this.alarmEnabledInitial,
  });

  @override
  State<LiveMonitorPage> createState() => _LiveMonitorPageState();
}

class _LiveMonitorPageState extends State<LiveMonitorPage> {
  Timer? _pollTimer;
  Timer? _uploadTimer;

  int _bpm = 0;
  double _tempC = 0.0;
  String _pose = "UNKNOWN";

  bool _connected = false;
  bool _alarmEnabled = true;
  bool _demoMode = true;
  bool _alarmShowing = false;
  bool _wasHigh = false;

  final _rng = Random();
  double _simBpm = 110;
  int _ticks = 0;

  double get _maxHr => 220.0 - widget.age;
  double get _highThreshold => _maxHr * 0.85;

  @override
  void initState() {
    super.initState();
    _alarmEnabled = widget.alarmEnabledInitial;
    _startPollingForUI();
    _startUploadingEvery10s();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _uploadTimer?.cancel();
    super.dispose();
  }

  Future<Map<String, dynamic>> _fetchDataFromEsp32(String host) async {
    final url = Uri.parse("http://$host/data");
    final res = await http.get(url).timeout(const Duration(seconds: 2));

    if (res.statusCode != 200) {
      throw Exception("ESP32 HTTP ${res.statusCode}");
    }

    final data = jsonDecode(res.body);
    return Map<String, dynamic>.from(data);
  }

  Future<int> _fetchBpmOnly(String host) async {
    final url = Uri.parse("http://$host/bpm");
    final res = await http.get(url).timeout(const Duration(seconds: 2));

    if (res.statusCode != 200) throw Exception("HTTP ${res.statusCode}");
    final data = jsonDecode(res.body);
    final v = data["bpm"];
    if (v is num) return v.toInt();
    if (v is String) return int.parse(v);
    throw Exception("Bad JSON: ${res.body}");
  }

  void _startPollingForUI() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      try {
        if (_demoMode) {
  final bpm = _simulateBpm();
  final pose = _simulatePose();

  if (!mounted) return;
  setState(() {
    _bpm = bpm;
    _tempC = 36.7;
    _pose = pose;
    _connected = true;
  });

  _handleAlarmLogic(bpm);
  return;
}

        final data = await _fetchDataFromEsp32(widget.esp32Host);

        final bpmVal = data["bpm"];
        final tempVal = data["temp_c"] ?? data["temp"] ?? data["temperature"];
        final poseVal = data["pose"];

        final bpm = (bpmVal is num) ? bpmVal.toInt() : int.parse("$bpmVal");
        final tempC = (tempVal is num) ? tempVal.toDouble() : double.tryParse("$tempVal") ?? 0.0;
        final pose = (poseVal ?? "UNKNOWN").toString();

        if (!mounted) return;
        setState(() {
          _bpm = bpm;
          _tempC = tempC;
          _pose = pose;
          _connected = true;
        });

        _handleAlarmLogic(bpm);
      } catch (_) {
        if (!_demoMode) {
          try {
            final bpm = await _fetchBpmOnly(widget.esp32Host);
            if (!mounted) return;
            setState(() {
              _bpm = bpm;
              _connected = true;
            });
            _handleAlarmLogic(bpm);
            return;
          } catch (_) {}
        }

        if (!mounted) return;
        setState(() {
          _connected = false;
          _bpm = 0;
        });
      }
    });
  }

  void _startUploadingEvery10s() {
    _uploadTimer?.cancel();
    _uploadTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      try {
        if (!_demoMode && !_connected) return;

        final url = Uri.parse("${widget.backendBaseUrl}/sensor-logs");
        final nowIso = DateTime.now().toIso8601String();

        final res = await http
            .post(
              url,
              headers: {"Content-Type": "application/json"},
              body: jsonEncode({
                "user_id": widget.userId,
                "bpm": _bpm,
                "temp_c": _tempC,
                "pose": _pose,
                "recorded_at": nowIso,
              }),
            )
            .timeout(const Duration(seconds: 4));

        if (res.statusCode != 200) {
          // ignore quietly
        }
      } catch (_) {
        // ignore upload errors
      }
    });
  }
String _simulatePose() {
  const poses = ["BACK", "LEFT", "RIGHT", "TUMMY"];

  // 每隔几秒才可能改变一次
  if (_rng.nextDouble() < 0.2) {
    return poses[_rng.nextInt(poses.length)];
  }

  return _pose; // 保持当前姿势
}
  int _simulateBpm() {
    
    _ticks++;
    const baseline = 120.0;
    final drift = (baseline - _simBpm) * 0.05;
    final noise = (_rng.nextDouble() - 0.5) * 6.0;

    if (_ticks % (_rng.nextInt(16) + 20) == 0) {
      _simBpm = max(_simBpm, _highThreshold + 20);
    }

    if (_simBpm > baseline + 10) {
      _simBpm -= 6;
    } else {
      _simBpm += drift + noise;
    }

    return _simBpm.clamp(70.0, 220.0).round();
  }

  void _handleAlarmLogic(int bpm) {
    if (!_alarmEnabled) return;
    final highNow = bpm > _highThreshold;
    if (highNow && !_wasHigh) _showHighAlarmDialog(bpm);
    _wasHigh = highNow;
  }

  Future<void> _showHighAlarmDialog(int bpm) async {
    if (_alarmShowing) return;
    _alarmShowing = true;

    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text("🚨 High Heart Rate Alert"),
        content: Text("BPM: $bpm\nThreshold: ${_highThreshold.round()}"),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("OK"),
          )
        ],
      ),
    );

    _alarmShowing = false;
  }

  void _openHistoryPage() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => HistoryPage(
          userId: widget.userId,
          backendBaseUrl: widget.backendBaseUrl,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text("Live Monitor (User ${widget.userId})"),
        actions: [
          IconButton(
            onPressed: _openHistoryPage,
            icon: const Icon(Icons.history),
            tooltip: "View History",
          ),
        ],
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(_connected ? "Connected" : "Disconnected"),
              const SizedBox(height: 10),
              Text("$_bpm BPM", style: const TextStyle(fontSize: 48)),
              const SizedBox(height: 8),
              Text("${_tempC.toStringAsFixed(1)} °C", style: const TextStyle(fontSize: 28)),
              const SizedBox(height: 8),
              Text("Pose: $_pose", style: const TextStyle(fontSize: 24)),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton(
                    onPressed: () => setState(() => _simBpm = _highThreshold + 30),
                    child: const Text("Demo: Trigger Alarm"),
                  ),
                  OutlinedButton.icon(
                    onPressed: _openHistoryPage,
                    icon: const Icon(Icons.history),
                    label: const Text("View History"),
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

/// --------------------
/// HISTORY PAGE
/// --------------------
class HistoryPage extends StatefulWidget {
  final int userId;
  final String backendBaseUrl;

  const HistoryPage({
    super.key,
    required this.userId,
    required this.backendBaseUrl,
  });

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  bool _loading = true;
  String? _error;
  List<SensorLog> _logs = [];

  double _avgBpm() {
    if (_logs.isEmpty) return 0;

    final valid = _logs.where((e) => e.bpm > 0).toList();
    if (valid.isEmpty) return 0;

    final sum = valid.fold<int>(0, (a, b) => a + b.bpm);
    return sum / valid.length;
  }

  double _avgTemp() {
    if (_logs.isEmpty) return 0;

    final sum = _logs.fold<double>(0, (a, b) => a + b.tempC);
    return sum / _logs.length;
  }

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final url = Uri.parse(
        "${widget.backendBaseUrl}/sensor-logs?user_id=${widget.userId}",
      );

      final res = await http.get(url).timeout(const Duration(seconds: 5));

      if (res.statusCode != 200) {
        throw Exception(
          "Failed to load history: HTTP ${res.statusCode} ${res.body}",
        );
      }

      final data = jsonDecode(res.body);

      if (data is! List) {
        throw Exception("Expected a JSON list, got: ${res.body}");
      }

      final logs = data
          .map((e) => SensorLog.fromJson(Map<String, dynamic>.from(e)))
          .toList();

      // 按时间从旧到新排序，便于检测姿势变化
      logs.sort((a, b) => a.recordedAt.compareTo(b.recordedAt));

      // 只保留 pose 变化的记录
      final filtered = <SensorLog>[];
      String? lastPose;

      for (final log in logs) {
        final currentPose = log.pose.trim().toUpperCase();

        if (lastPose == null || currentPose != lastPose) {
          filtered.add(log);
          lastPose = currentPose;
        }
      }

      // 页面显示时最新的在最上面
      final result = filtered.reversed.toList();

      if (!mounted) return;
      setState(() {
        _logs = result;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
      });
    } finally {
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
    }
  }

  String _formatTime(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return "$y-$m-$d $hh:$mm:$ss";
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text("History (User ${widget.userId})"),
      ),
      body: RefreshIndicator(
        onRefresh: _loadHistory,
        child: _loading
            ?  ListView(
                children: const[
                  SizedBox(height: 250),
                  Center(child: CircularProgressIndicator()),
                ],
              )
            : _error != null
                ? ListView(
                    children: [
                      const SizedBox(height: 120),
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            _error!,
                            style: const TextStyle(color: Colors.red),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  )
                : _logs.isEmpty
                    ? ListView(
                        children: const [
                          SizedBox(height: 120),
                          Center(child: Text("No history yet")),
                        ],
                      )
                    : ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    "Average Values",
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    "Average BPM: ${_avgBpm().toStringAsFixed(1)}",
                                    style: const TextStyle(fontSize: 16),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    "Average Temperature: ${_avgTemp().toStringAsFixed(1)} °C",
                                    style: const TextStyle(fontSize: 16),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    "Pose Changes: ${_logs.length}",
                                    style: const TextStyle(fontSize: 16),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          ...List.generate(_logs.length, (index) {
                            final log = _logs[index];
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Card(
                                child: ListTile(
                                  contentPadding: const EdgeInsets.all(16),
                                  title: Text(
                                    "${log.bpm} BPM   |   ${log.tempC.toStringAsFixed(1)} °C",
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  subtitle: Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text("Pose: ${log.pose}"),
                                        const SizedBox(height: 4),
                                        Text(
                                          "Recorded at: ${_formatTime(log.recordedAt.toLocal())}",
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }),
                        ],
                      ),
      ),
    );
  }
}

/// --------------------
/// MODEL
/// --------------------
class SensorLog {
  final int? id;
  final int userId;
  final int bpm;
  final double tempC;
  final String pose;
  final DateTime recordedAt;

  SensorLog({
    this.id,
    required this.userId,
    required this.bpm,
    required this.tempC,
    required this.pose,
    required this.recordedAt,
  });

  factory SensorLog.fromJson(Map<String, dynamic> json) {
    return SensorLog(
      id: json["id"] is num ? (json["id"] as num).toInt() : null,
      userId: json["user_id"] is num
          ? (json["user_id"] as num).toInt()
          : int.tryParse("${json["user_id"]}") ?? 0,
      bpm: json["bpm"] is num
          ? (json["bpm"] as num).toInt()
          : int.tryParse("${json["bpm"]}") ?? 0,
      tempC: json["temp_c"] is num
          ? (json["temp_c"] as num).toDouble()
          : double.tryParse("${json["temp_c"]}") ?? 0.0,
      pose: (json["pose"] ?? "UNKNOWN").toString(),
      recordedAt:
          DateTime.tryParse("${json["recorded_at"]}") ?? DateTime.now(),
    );
  }
}