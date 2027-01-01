import 'package:flutter_test/flutter_test.dart';
import 'package:findmoser_app/features/attendance/services/attendance_dwell_tracker.dart';

void main() {
  final start = DateTime.utc(2026, 10, 7, 1);
  late AttendanceDwellTracker tracker;
  setUp(
    () => tracker = AttendanceDwellTracker(
      expectedRoom: 'Room305',
      rssiThreshold: -70,
    ),
  );

  void reading(
    int seconds, {
    String beacon = 'esp32-a',
    String room = 'Room305',
    int rssi = -65,
  }) {
    final time = start.add(Duration(seconds: seconds));
    tracker.observe(
      beaconKey: beacon,
      roomId: room,
      rssi: rssi,
      observedAt: time,
      now: time,
    );
  }

  test('15 seconds needs fresh continuous advertisements at the threshold', () {
    for (var second = 0; second < 15; second++) {
      reading(second, rssi: -70);
      expect(tracker.complete, isFalse);
    }
    reading(15, rssi: -70);
    expect(tracker.complete, isTrue);
    expect(tracker.verifiedDuration, const Duration(seconds: 15));
  });

  test('a timer and duplicated cached advertisement cannot finish a dwell', () {
    reading(0);
    reading(2);
    final same = start.add(const Duration(seconds: 2));
    expect(
      tracker.observe(
        beaconKey: 'esp32-a',
        roomId: 'Room305',
        rssi: -40,
        observedAt: same,
        now: start.add(const Duration(seconds: 3)),
      ),
      isFalse,
    );
    expect(tracker.verifiedDuration, const Duration(seconds: 2));
    expect(tracker.expire(start.add(const Duration(seconds: 6))), isTrue);
    expect(tracker.complete, isFalse);
    expect(tracker.hasEvidence, isFalse);
  });

  test(
    'brief weak signal dips do not cancel dwell; sustained loss or invalid signal resets',
    () {
      for (var second = 0; second <= 10; second++) {
        reading(second);
      }
      // Momentary RSSI dip within the 3-second grace window preserves dwell.
      reading(11, rssi: -75);
      expect(tracker.hasEvidence, isTrue);
      expect(tracker.verifiedDuration, const Duration(seconds: 10));

      // Recovering with a valid reading resumes progress cleanly.
      reading(12);
      expect(tracker.hasEvidence, isTrue);
      expect(tracker.verifiedDuration, const Duration(seconds: 12));

      // Sustained weak readings past the 3-second gap expire and reset.
      reading(14, rssi: -75);
      expect(tracker.expire(start.add(const Duration(seconds: 16))), isTrue);
      expect(tracker.hasEvidence, isFalse);

      // Invalid positive RSSI still immediately resets evidence.
      reading(17);
      expect(tracker.hasEvidence, isTrue);
      reading(18, rssi: 1);
      expect(tracker.hasEvidence, isFalse);
    },
  );

  test('a different room can never count toward the requested room', () {
    reading(0);
    reading(1);
    reading(2, room: 'Room306');
    expect(tracker.hasEvidence, isFalse);
    for (var second = 3; second <= 20; second++) {
      reading(second, room: 'room305');
    }
    expect(tracker.complete, isFalse);
  });

  test('switching physical beacon identity restarts even in the same room', () {
    for (var second = 0; second <= 10; second++) {
      reading(second);
    }
    reading(11, beacon: 'esp32-b');
    expect(tracker.beaconKey, 'esp32-b');
    expect(tracker.verifiedDuration, Duration.zero);
  });

  test('a gap beyond 3 seconds restarts even if expiry timer was delayed', () {
    reading(0);
    reading(3);
    expect(tracker.verifiedDuration, const Duration(seconds: 3));
    reading(7);
    expect(tracker.verifiedDuration, Duration.zero);
    expect(tracker.complete, isFalse);
  });

  test('future, stale and out-of-order advertisements cannot add evidence', () {
    reading(0);
    reading(2);
    for (final seconds in [-2, 1, 5]) {
      expect(
        tracker.observe(
          beaconKey: 'esp32-a',
          roomId: 'Room305',
          rssi: -50,
          observedAt: start.add(Duration(seconds: seconds)),
          now: start.add(const Duration(seconds: 3)),
        ),
        isFalse,
      );
    }
    expect(tracker.verifiedDuration, const Duration(seconds: 2));
    expect(tracker.complete, isFalse);
  });

  test(
    'clock rollback invalidates evidence instead of preserving progress',
    () {
      reading(0);
      reading(2);
      expect(tracker.expire(start.add(const Duration(seconds: 1))), isTrue);
      expect(tracker.hasEvidence, isFalse);
    },
  );

  test('diagnostics may select a room but cannot combine rooms', () {
    tracker = AttendanceDwellTracker();
    reading(0, room: 'Room306');
    reading(2, room: 'Room306');
    reading(3, room: 'Room305');
    expect(tracker.roomId, 'Room305');
    expect(tracker.verifiedDuration, Duration.zero);
    tracker.reset();
    expect(tracker.roomId, isNull);
    expect(tracker.rssi, isNull);
  });

  test('default unrestricted RSSI does not reset dwell on weak readings and tracks stats', () {
    tracker = AttendanceDwellTracker(expectedRoom: 'Room305');
    final samples = [-85, -95, -72, -68, -80, -90, -75, -70, -82, -77, -71, -65, -88, -79, -74, -69];
    for (var second = 0; second < samples.length; second++) {
      reading(second, rssi: samples[second]);
    }
    expect(tracker.complete, isTrue);
    expect(tracker.sampleCount, samples.length);
    expect(tracker.minRssi, -95);
    expect(tracker.maxRssi, -65);
    final sorted = [...samples]..sort();
    expect(tracker.medianRssi, sorted[sorted.length ~/ 2]);

    tracker.reset();
    expect(tracker.sampleCount, 0);
    expect(tracker.minRssi, isNull);
    expect(tracker.medianRssi, isNull);
    expect(tracker.maxRssi, isNull);
  });
}
