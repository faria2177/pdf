import '../../scan/image_filters.dart' as app;
import 'image_processor.dart' as ds;

/// The effect chosen in the camera (✦) or the import screen, handed to the
/// next screen instead of being baked into the photo.
///
/// The camera used to apply its effect and then the review / ID card screen
/// applied its own filter on top — every scan was filtered twice (washed or
/// crushed colours, blotches, and changing the effect seemed to do nothing).
/// Now the camera only crops; the review screen applies the chosen filter
/// once, and it can still be changed there.
class ScanEffectChoice {
  ScanEffectChoice._();

  /// Set by the camera / import, read (and cleared) by the next screen.
  static app.ScanFilter? last;

  static app.ScanFilter? take() {
    final f = last;
    last = null;
    return f;
  }

  /// The review screens' version of a camera effect, or null for effects
  /// only the camera pipeline has (those are still applied there).
  static app.ScanFilter? reviewable(ds.ScanFilter f) => switch (f) {
        ds.ScanFilter.original => app.ScanFilter.original,
        ds.ScanFilter.auto => app.ScanFilter.auto,
        ds.ScanFilter.enhance => app.ScanFilter.enhance,
        ds.ScanFilter.magicColor => app.ScanFilter.magic,
        ds.ScanFilter.shadowFree => app.ScanFilter.noShadow,
        ds.ScanFilter.grayscale => app.ScanFilter.gray,
        ds.ScanFilter.blackWhite => app.ScanFilter.bw,
        ds.ScanFilter.lighten => app.ScanFilter.lighten,
        _ => null,
      };
}
