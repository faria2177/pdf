import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_studio/services/update_service.dart';

const _json = '''
[
 {"tag_name":"v0.23.0-b23","draft":false,"prerelease":false,"body":"old app","assets":[]},
 {"tag_name":"studio-v1.15.0-b61","draft":false,"prerelease":false,"body":"older","published_at":"2026-11-30T20:40:00Z",
  "html_url":"https://x/61","assets":[{"name":"CamStudio-1.15.0-b61-arm64.apk","browser_download_url":"https://x/a64","size":100}]},
 {"tag_name":"studio-v1.16.0-b63","draft":false,"prerelease":false,"body":"## What's new\\n- Updates","published_at":"2026-12-01T08:00:00Z",
  "html_url":"https://x/63","assets":[
    {"name":"CamStudio-1.16.0-b63-arm32.apk","browser_download_url":"https://x/b32","size":90},
    {"name":"CamStudio-1.16.0-b63-arm64.apk","browser_download_url":"https://x/b64","size":120}]},
 {"tag_name":"studio-v1.17.0-b70","draft":true,"body":"draft","assets":[]}
]
''';

void main() {
  test('only CamStudio releases, newest build first, drafts skipped', () {
    final r = parseReleases(_json);
    expect(r.map((e) => e.build), [63, 61]);
    expect(r.first.version, '1.16.0');
    expect(r.first.notes, contains('Updates'));
    expect(r.first.published!.year, 2026);
  });

  test('picks the APK for the phone CPU', () {
    final r = parseReleases(_json).first;
    expect(r.apkFor(['arm64-v8a', 'armeabi-v7a'])!.url, 'https://x/b64');
    expect(r.apkFor(['armeabi-v7a', 'armeabi'])!.url, 'https://x/b32');
  });
}
