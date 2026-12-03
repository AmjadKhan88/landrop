import 'package:flutter_test/flutter_test.dart';
import 'package:landrop/network_service.dart';

void main() {
  test('transfer progress is clamped to 100%', () {
    const progress = TransferProgress(
      direction: TransferDirection.send,
      status: TransferStatus.transferring,
      fileName: 'sample.bin',
      peerLabel: 'Test peer',
      bytesTransferred: 150,
      totalBytes: 100,
      speedMBps: 1,
      estimatedRemaining: Duration.zero,
    );

    expect(progress.progress, 1.0);
    expect(progress.isActive, isTrue);
  });

  test('idle progress is not active', () {
    final progress = TransferProgress.idle();

    expect(progress.progress, 0);
    expect(progress.isActive, isFalse);
  });
}
