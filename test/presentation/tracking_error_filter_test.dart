import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/presentation/tracking/tracking_screen.dart';

void main() {
  test('suppresses transient Cronet and mobile tile network errors', () {
    expect(
      isTransientMapTileError(
        'Failed to load tile 14/11580/6661: CronetUrlRequest failed net::ERR_INTERNET_DISCONNECTED',
      ),
      isTrue,
    );
    expect(
      isTransientMapTileError(
        "Couldn't connect to server during tile fetch (net::ERR_NETWORK_CHANGED)",
      ),
      isTrue,
    );
    expect(
      isTransientMapTileError('Online connectivity is disabled'),
      isTrue,
    );
    expect(
      isTransientMapTileError('Socket timeout while downloading vector tile'),
      isTrue,
    );
  });

  test('preserves non-transient Mapbox authentication or style configuration errors', () {
    expect(
      isTransientMapTileError('HTTP 401 Unauthorized: Invalid Mapbox access token'),
      isFalse,
    );
    expect(
      isTransientMapTileError('Style JSON missing required sprite source'),
      isFalse,
    );
  });
}
