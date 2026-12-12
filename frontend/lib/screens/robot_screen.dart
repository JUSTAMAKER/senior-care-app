import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import '../services/mqtt_service.dart';

class RobotScreen extends StatefulWidget {
  const RobotScreen({super.key});
  @override
  State<RobotScreen> createState() => _RobotScreenState();
}

class _RobotScreenState extends State<RobotScreen> with WidgetsBindingObserver {
  final _player = AudioPlayer();
  final _chunks = Queue<Uint8List>();
  final _host = TextEditingController(),
      _user = TextEditingController(),
      _password = TextEditingController();
  final _port = TextEditingController(text: '8883'),
      _robotId = TextEditingController(text: 'care-01');
  final List<String> _messages = [];
  StreamSubscription? _robotSub, _audioSub, _playerSub;
  Timer? _renew, _heartbeat;
  bool _tls = true, _saving = false, _playing = false, _online = false;
  String? _session;
  int _audioSeq = -1;
  DateTime? _lastStatus;
  Map<String, dynamic> _status = {};
  num? _lastCareTs;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _robotSub = MqttService.robotStream.listen(_onRobot);
    _audioSub = MqttService.audioStream.listen(_onAudio);
    _playerSub = _player.onPlayerComplete.listen((_) {
      _playing = false;
      _playNext();
    });
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_lastStatus != null &&
          DateTime.now().difference(_lastStatus!).inSeconds > 4) {
        if (mounted) setState(() => _online = false);
        _stopListen();
      }
    });
  }

  Future<void> _load() async {
    final config = await MqttService.settings();
    if (!mounted) return;
    if (config != null) {
      setState(() {
        _host.text = config['host'];
        _port.text = '${config['port']}';
        _user.text = config['username'];
        _password.text = config['password'];
        _robotId.text = config['robot_id'];
        _tls = config['tls'];
      });
    }
    await MqttService.connect();
    if (mounted) setState(() {});
  }

  void _onRobot(Map<String, dynamic> doc) {
    if (!mounted) return;
    setState(() {
      if (doc['channel'] == 'status') {
        _status = doc;
        _online = true;
        _lastStatus = DateTime.now();
        final care = doc['check_in'];
        if (care is Map &&
            care['ts'] != _lastCareTs &&
            care['message'] is String) {
          _lastCareTs = care['ts'] as num?;
          _messages.insert(0, care['message']);
        }
      } else if (doc['channel'] == 'online' && doc['online'] != true) {
        _online = false;
      }
      if (doc['message'] is String && doc['ts'] != _lastCareTs) {
        _messages.insert(0, doc['message']);
        if (doc['channel'] == 'care') _lastCareTs = doc['ts'] as num?;
      }
      if (doc['channel'] == 'command_result' && doc['ok'] == false) {
        _messages.insert(0, '명령 실패: ${doc['error']}');
      }
      while (_messages.length > 20) {
        _messages.removeLast();
      }
    });
    if (!_online || (doc['channel'] == 'command_result' && doc['ok'] == false)) {
      _stopListen();
    }
  }

  void _onAudio(Map<String, dynamic> doc) {
    if (_session == null || doc['session'] != _session) return;
    final seq = (doc['seq'] as num?)?.toInt() ?? -1;
    if (seq <= _audioSeq) return;
    _audioSeq = seq;
    try {
      final bytes = base64Decode(doc['audio'] as String);
      if (bytes.length > 100000) return;
      if (_chunks.length >= 2) _chunks.removeFirst();
      _chunks.add(bytes);
      _playNext();
    } catch (_) {
      /* Ignore corrupt audio. */
    }
  }

  Future<void> _playNext() async {
    if (_playing || _chunks.isEmpty || _session == null) return;
    _playing = true;
    try {
      await _player.play(
        BytesSource(_chunks.removeFirst(), mimeType: 'audio/wav'),
      );
    } catch (_) {
      _playing = false;
      _stopListen();
    }
  }

  void _send(String command, {String? session}) {
    try {
      MqttService.command(command, session: session);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  void _startListen() {
    if (!_online) return;
    _session = DateTime.now().microsecondsSinceEpoch.toString();
    _audioSeq = -1;
    _send('listen_start', session: _session);
    final started = DateTime.now();
    _renew = Timer.periodic(const Duration(seconds: 4), (_) {
      if (DateTime.now().difference(started).inSeconds >= 110 || !_online) {
        _stopListen();
        return;
      }
      _send('listen_start', session: _session);
    });
    setState(() {});
  }

  void _stopListen() {
    final session = _session;
    if (session == null) return;
    _session = null;
    _renew?.cancel();
    _chunks.clear();
    _playing = false;
    _player.stop();
    if (MqttService.connected) _send('listen_stop', session: session);
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _stopListen();
  }

  Future<void> _save() async {
    final port = int.tryParse(_port.text);
    if (_host.text.trim().isEmpty ||
        port == null ||
        port < 1 ||
        port > 65535 ||
        _user.text.isEmpty ||
        _password.text.isEmpty ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(_robotId.text)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('주소, 포트, 계정과 로봇 ID를 확인해 주세요.')),
      );
      return;
    }
    _stopListen();
    setState(() => _saving = true);
    try {
      await MqttService.configure({
        'host': _host.text.trim(),
        'port': port,
        'tls': _tls,
        'username': _user.text,
        'password': _password.text,
        'robot_id': _robotId.text,
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _renew?.cancel();
    _heartbeat?.cancel();
    if (_session != null && MqttService.connected) {
      try {
        MqttService.command('listen_stop', session: _session);
      } catch (_) {}
    }
    WidgetsBinding.instance.removeObserver(this);
    _robotSub?.cancel();
    _audioSub?.cancel();
    _playerSub?.cancel();
    _player.dispose();
    for (final c in [_host, _port, _user, _password, _robotId]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const labels = {
      'multiple_targets': '여러 낙상 대상 확인 필요',
      'idle': '대기 중',
      'navigating': '어르신께 이동 중',
      'arrived': '도착·정지',
      'checking': '안부 확인 중',
      'blocked': '경로가 막혀 정지',
      'localization_lost': '위치 확인 필요',
      'target_stale': '낙상 위치 갱신 대기',
      'paused': '일시 정지',
      'disconnected': '연결 끊김',
      'navigation_timeout': '이동 시간 초과',
      'person_too_close': '사람이 가까워 정지',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('돌봄 로봇')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            _online ? (labels[_status['state']] ?? '상태 확인 중') : '로봇 연결 대기',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            '위치: ${_status['x'] ?? '-'}, ${_status['y'] ?? '-'} m · 방향 ${_status['heading'] ?? '-'}°',
          ),
          if (_status['motors_enabled'] == false)
            const Text('모터 출력이 꺼진 확인 모드입니다.'),
          if (_status['motor_error'] != null)
            Text('모터 오류: ${_status['motor_error']}'),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _online ? () => _send('stop') : null,
            icon: const Icon(Icons.stop_circle),
            label: const Text('로봇 정지'),
          ),
          OutlinedButton(
            onPressed: _online && _session == null
                ? () => _send('resume')
                : null,
            child: const Text('이동 재개'),
          ),
          FilledButton.tonalIcon(
            onPressed: _session != null
                ? _stopListen
                : (_online ? _startListen : null),
            icon: Icon(
              _session == null ? Icons.hearing : Icons.hearing_disabled,
            ),
            label: Text(_session == null ? '마이크 소리 듣기' : '듣기 종료'),
          ),
          const Text(
            '듣는 동안 로봇이 정지합니다. 약 2초 단위로 소리를 들으며, 화면을 나가면 종료됩니다. 이동 재개는 별도로 눌러 주세요.',
          ),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: _online ? () => _send('companion_on') : null,
                  child: const Text('말동무 켜기'),
                ),
              ),
              Expanded(
                child: TextButton(
                  onPressed: _online ? () => _send('companion_off') : null,
                  child: const Text('말동무 끄기'),
                ),
              ),
            ],
          ),
          const Text('말동무 목소리는 AI가 생성합니다.'),
          const Divider(),
          Text('안부 메시지', style: Theme.of(context).textTheme.titleLarge),
          if (_messages.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('낙상 감지와 로봇 응답이 여기에 표시됩니다.'),
            ),
          ..._messages.map(
            (message) => Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(message),
              ),
            ),
          ),
          ExpansionTile(
            title: const Text('로봇 연결 설정'),
            children: [
              TextField(
                controller: _host,
                decoration: const InputDecoration(labelText: 'MQTT 서버 주소'),
              ),
              TextField(
                controller: _port,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '포트'),
              ),
              TextField(
                controller: _robotId,
                decoration: const InputDecoration(labelText: '로봇 ID'),
              ),
              TextField(
                controller: _user,
                decoration: const InputDecoration(labelText: '앱 전용 MQTT 계정'),
              ),
              TextField(
                controller: _password,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'MQTT 비밀번호'),
              ),
              SwitchListTile(
                title: const Text('TLS 암호화'),
                subtitle: const Text('공인 인증서가 있는 서버를 사용하세요.'),
                value: _tls,
                onChanged: (v) => setState(() => _tls = v),
              ),
              if (MqttService.lastError != null) Text(MqttService.lastError!),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? '연결 중…' : '저장하고 연결'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
