import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

class MqttService {
  static const topicFrame = 'senior_care/camera/frame';
  static const topicAction = 'senior_care/action';
  static const _storage = FlutterSecureStorage();
  static MqttServerClient? _client;
  static StreamSubscription? _updates;
  static Timer? _retry;
  static Future<void>? _connecting;
  static bool _closed = false;
  static String robotId = 'care-01';
  static String? lastError;
  static String get root => 'senior_care/robots/$robotId';
  static bool get connected =>
      _client?.connectionStatus?.state == MqttConnectionState.connected;
  static final _frames = StreamController<Uint8List>.broadcast();
  static final _actions = StreamController<Map<String, dynamic>>.broadcast();
  static final _robot = StreamController<Map<String, dynamic>>.broadcast();
  static final _audio = StreamController<Map<String, dynamic>>.broadcast();
  static Stream<Uint8List> get frameStream => _frames.stream;
  static Stream<Map<String, dynamic>> get actionStream => _actions.stream;
  static Stream<Map<String, dynamic>> get robotStream => _robot.stream;
  static Stream<Map<String, dynamic>> get audioStream => _audio.stream;

  static Future<Map<String, dynamic>?> settings() async {
    final raw = await _storage.read(key: 'robot_mqtt');
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  static Future<void> configure(Map<String, dynamic> data) async {
    disconnect();
    if (_connecting != null) await _connecting;
    await _storage.write(key: 'robot_mqtt', value: jsonEncode(data));
    _closed = false;
    await connect();
  }

  static Future<void> connect() {
    if (connected) return Future.value();
    _closed = false;
    return _connecting ??= _connect().whenComplete(() => _connecting = null);
  }

  static Future<void> _connect() async {
    final config = await settings();
    if (_closed) return;
    if (config == null) {
      lastError = '로봇 연결 설정을 먼저 입력해 주세요.';
      return;
    }
    robotId = config['robot_id'] as String;
    await _updates?.cancel();
    final id = 'care_app_${DateTime.now().microsecondsSinceEpoch}';
    final client = MqttServerClient.withPort(
      config['host'] as String,
      id,
      config['port'] as int,
    );
    _client = client;
    client.secure = config['tls'] == true;
    client.logging(on: false);
    client.keepAlivePeriod = 10;
    client.connectTimeoutPeriod = 7000;
    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(id)
        .startClean();
    client.onDisconnected = () {
      _robot.add({'channel': 'online', 'online': false});
      if (!_closed) {
        _retry?.cancel();
        _retry = Timer(const Duration(seconds: 3), () {
          if (!_closed) connect();
        });
      }
    };
    try {
      await client.connect(
        config['username'] as String,
        config['password'] as String,
      );
      if (_closed) {
        client.disconnect();
        return;
      }
      if (!connected) throw StateError('MQTT 연결 거절');
      lastError = null;
      for (final topic in [
        topicFrame,
        topicAction,
        '$root/status',
        '$root/care',
        '$root/dialogue',
        '$root/delivery',
        '$root/command_result',
        '$root/online',
        '$root/audio',
      ]) {
        client.subscribe(
          topic,
          topic == '$root/audio' || topic == topicFrame
              ? MqttQos.atMostOnce
              : MqttQos.atLeastOnce,
        );
      }
      _updates = client.updates?.listen((messages) {
        for (final message in messages) {
          final pub = message.payload as MqttPublishMessage;
          try {
            final raw = utf8.decode(pub.payload.message);
            if (message.topic == topicFrame) {
              _frames.add(base64Decode(raw));
            } else if (message.topic == '$root/online') {
              _robot.add({'channel': 'online', 'online': raw == 'online'});
            } else {
              final doc = jsonDecode(raw) as Map<String, dynamic>;
              if (message.topic == topicAction) {
                _actions.add(doc);
              } else if (doc['robot_id'] == robotId) {
                final ts = (doc['ts'] as num?)?.toDouble();
                final age =
                    DateTime.now().millisecondsSinceEpoch / 1000 - (ts ?? 0);
                if (age < -3 || age > 15) continue;
                if (message.topic == '$root/audio') {
                  if (!pub.header!.retain) _audio.add(doc);
                } else {
                  _robot.add({
                    ...doc,
                    'channel': message.topic.split('/').last,
                  });
                }
              }
            }
          } catch (_) {
            /* Drop malformed network payloads. */
          }
        }
      });
    } catch (e) {
      lastError = '연결 실패: $e';
      client.disconnect();
    }
  }

  static String command(String name, {String? session}) {
    if (!connected) throw StateError('로봇 연결을 확인해 주세요.');
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final doc = {
      'id': id,
      'robot_id': robotId,
      'command': name,
      'ts': DateTime.now().millisecondsSinceEpoch / 1000,
      if (session != null) 'session': session,
    };
    final builder = MqttClientPayloadBuilder()..addUTF8String(jsonEncode(doc));
    _client!.publishMessage(
      '$root/command',
      MqttQos.atLeastOnce,
      builder.payload!,
      retain: false,
    );
    return id;
  }

  static void disconnect() {
    _closed = true;
    _retry?.cancel();
    _updates?.cancel();
    _client?.disconnect();
    _client = null;
  }
}
