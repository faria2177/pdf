import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/services/backup_service.dart';

void main() {
  test('manifest round trip keeps folders and tags', () {
    final m = BackupManifest(['Office', 'Home'], [
      BackupEntry(file: 'files/0001_a.pdf', name: 'a.pdf', folder: 'Office', tags: ['bill'], at: 5),
      BackupEntry(file: 'files/0002_b.jpg', name: 'b.jpg', at: 7),
    ]);
    final back = BackupManifest.decode(m.encode())!;
    expect(back.folders, ['Office', 'Home']);
    expect(back.items.length, 2);
    expect(back.items[0].folder, 'Office');
    expect(back.items[0].tags, ['bill']);
    expect(back.items[1].folder, isNull);
    expect(back.items[1].at, 7);
  });
  test('other zips are rejected', () {
    expect(BackupManifest.decode('{"items":[]}'), isNull);
    expect(BackupManifest.decode('not json'), isNull);
  });
}
