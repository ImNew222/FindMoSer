import '../../../core/app_constants.dart';

/// One rotating proximity code read from a classroom beacon advertisement.
///
/// Manufacturer data (company 0xFFFF): version(1) | counter(4, BE) | tag(8).
/// The app cannot check the tag (it has no key); the Cloud Function does.
/// See esp32/findmoser_beacon/findmoser_beacon.ino and
/// functions/src/beacon_code.js for the format.
class BeaconCode {
  final int counter;
  final String tag; // 16 lowercase hex characters

  const BeaconCode({required this.counter, required this.tag});

  static const _payloadLength = 1 + 4 + 8;

  /// Returns null when the advertisement has no (or an unknown) code, e.g.
  /// old firmware or a beacon whose clock has not synced yet.
  static BeaconCode? tryParse(Map<int, List<int>> manufacturerData) {
    final data = manufacturerData[AppConstants.beaconCodeCompanyId];
    if (data == null ||
        data.length != _payloadLength ||
        data[0] != AppConstants.beaconCodeVersion) {
      return null;
    }
    final counter =
        ((data[1] & 0xFF) << 24) |
        ((data[2] & 0xFF) << 16) |
        ((data[3] & 0xFF) << 8) |
        (data[4] & 0xFF);
    if (counter <= 0) return null;
    final tag = data
        .sublist(5)
        .map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0'))
        .join();
    return BeaconCode(counter: counter, tag: tag);
  }

  factory BeaconCode.fromMap(Map<String, dynamic> map) =>
      BeaconCode(counter: map['counter'] as int, tag: map['tag'] as String);

  Map<String, dynamic> toMap() => {'counter': counter, 'tag': tag};

  @override
  bool operator ==(Object other) =>
      other is BeaconCode && other.counter == counter && other.tag == tag;

  @override
  int get hashCode => Object.hash(counter, tag);

  @override
  String toString() => 'BeaconCode(counter: $counter, tag: $tag)';
}

/// Collects the codes one beacon advertised during a single dwell. Switching
/// beacons or losing the dwell evidence starts over, so every submitted code
/// comes from the beacon that proved proximity.
class BeaconCodeCollector {
  static const maxCodes = 20; // the Cloud Function accepts at most 20

  String? _beaconKey;
  final _codes = <int, BeaconCode>{};

  List<BeaconCode> get codes =>
      (_codes.values.toList()..sort((a, b) => a.counter.compareTo(b.counter)));
  bool get isEmpty => _codes.isEmpty;

  void observe(String beaconKey, BeaconCode? code) {
    if (_beaconKey != beaconKey) {
      _codes.clear();
      _beaconKey = beaconKey;
    }
    if (code == null) return;
    _codes[code.counter] = code;
    while (_codes.length > maxCodes) {
      final oldest = _codes.keys.reduce((a, b) => a < b ? a : b);
      _codes.remove(oldest);
    }
  }

  void reset() {
    _codes.clear();
    _beaconKey = null;
  }
}
