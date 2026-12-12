import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/robot_screen.dart';
import 'package:frontend/services/mqtt_service.dart';

// FilledButton.icon builds a private subclass on older Flutter SDKs, so match
// by `is` instead of the exact runtime type.
Finder filledButton(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((widget) => widget is FilledButton),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global'),
      (_) async => 1,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global/events'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['playerId'];
          messenger.setMockMethodCallHandler(
            MethodChannel('xyz.luan/audioplayers/events/$id'),
            (_) async => null,
          );
        }
        return 1;
      },
    );
  });
  tearDown(MqttService.disconnect);
  testWidgets('offline robot cannot move or stream audio and exposes setup', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: RobotScreen()));
    await tester.pumpAndSettle();
    expect(find.text('로봇 연결 대기'), findsOneWidget);
    final stop = tester.widget<FilledButton>(filledButton('로봇 정지'));
    expect(stop.onPressed, isNull);
    final listen = tester.widget<FilledButton>(filledButton('마이크 소리 듣기'));
    expect(listen.onPressed, isNull);
    await tester.scrollUntilVisible(find.text('로봇 연결 설정'), 300);
    await tester.tap(find.text('로봇 연결 설정'));
    await tester.pumpAndSettle();
    expect(find.text('앱 전용 MQTT 계정'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
