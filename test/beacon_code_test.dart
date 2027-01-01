import 'package:flutter_test/flutter_test.dart';
import 'package:findmoser_app/core/app_constants.dart';
import 'package:findmoser_app/features/attendance/models/attendance_model.dart';
import 'package:findmoser_app/features/attendance/models/beacon_code.dart';

// Same vector as functions/test/beacon_code.test.js and the firmware
// self-test: counter 58000000 (0x03750280), tag 902d0dc994306ed2.
const _payload = [
  1, 0x03, 0x75, 0x02, 0x80, //
  0x90, 0x2d, 0x0d, 0xc9, 0x94, 0x30, 0x6e, 0xd2,
];

void main() {
  group('BeaconCode.tryParse', () {
    test('reads counter and tag from the firmware payload', () {
      final code = BeaconCode.tryParse({
        AppConstants.beaconCodeCompanyId: _payload,
      });
      expect(code, const BeaconCode(counter: 58000000, tag: '902d0dc994306ed2'));
    });

    test('ignores missing, foreign, short and unknown-version data', () {
      expect(BeaconCode.tryParse({}), isNull);
      expect(BeaconCode.tryParse({0x004C: _payload}), isNull); // Apple ID
      expect(
        BeaconCode.tryParse({
          AppConstants.beaconCodeCompanyId: _payload.sublist(0, 9),
        }),
        isNull,
      );
      expect(
        BeaconCode.tryParse({
          AppConstants.beaconCodeCompanyId: [2, ..._payload.sublist(1)],
        }),
        isNull,
      );
      expect(
        BeaconCode.tryParse({
          AppConstants.beaconCodeCompanyId: [1, 0, 0, 0, 0, ..._payload.sublist(5)],
        }),
        isNull,
      );
    });
  });

  group('BeaconCodeCollector', () {
    const a = BeaconCode(counter: 10, tag: 'aaaaaaaaaaaaaaaa');
    const b = BeaconCode(counter: 11, tag: 'bbbbbbbbbbbbbbbb');

    test('keeps distinct codes from one beacon in counter order', () {
      final c = BeaconCodeCollector()
        ..observe('beacon-1', b)
        ..observe('beacon-1', a)
        ..observe('beacon-1', a)
        ..observe('beacon-1', null);
      expect(c.codes, [a, b]);
    });

    test('switching beacons or resetting discards earlier codes', () {
      final c = BeaconCodeCollector()..observe('beacon-1', a);
      c.observe('beacon-2', null);
      expect(c.isEmpty, isTrue);
      c
        ..observe('beacon-2', b)
        ..reset();
      expect(c.isEmpty, isTrue);
    });

    test('caps the number of codes, keeping the newest', () {
      final c = BeaconCodeCollector();
      for (var i = 1; i <= 30; i++) {
        c.observe('beacon-1', BeaconCode(counter: i, tag: 'cccccccccccccccc'));
      }
      expect(c.codes.length, BeaconCodeCollector.maxCodes);
      expect(c.codes.first.counter, 11);
      expect(c.codes.last.counter, 30);
    });
  });

  test('codes survive the local outbox round trip for offline retries', () {
    final record = AttendanceRecord(
      id: 's_u',
      studentId: 'u',
      studentName: 'U',
      facultyId: 'f',
      classId: 'c',
      sessionId: 's',
      subject: 'IT',
      beaconId: 'FindMoSer_Room305',
      roomId: 'Room305',
      zoneName: 'Room305',
      rssi: -60,
      dwellSeconds: 15,
      deviceId: 'd',
      localTimestamp: DateTime.fromMillisecondsSinceEpoch(1000),
      date: '2026-12-28',
      beaconCodes: const [BeaconCode(counter: 58000000, tag: '902d0dc994306ed2')],
    );
    final restored = AttendanceRecord.fromMap('s_u', record.toLocalMap());
    expect(restored.beaconCodes, record.beaconCodes);
    // Older outbox entries without codes still load.
    final legacy = record.toLocalMap()..remove('beaconCodes');
    expect(AttendanceRecord.fromMap('s_u', legacy).beaconCodes, isEmpty);
  });
}
