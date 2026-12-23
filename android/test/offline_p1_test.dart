import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/state/tor_provider.dart';

void main() {
  test('waiting_connection is queued/live with plain text', () {
    final jobs = [
      {'id': 1, 'status': 'waiting_connection', 'downloaded': 5, 'total': 10},
    ];
    expect(downloadQueueSummary(jobs).queued, 1);
    expect(downloadQueuePosition(jobs, 1), 1);
    expect(downloadErrorText('waiting_connection'), 'waiting for connection');
  });
  test('Tor offline precheck has plain text', () {
    expect(torErrorText('offline'), contains('You are offline'));
  });
}
