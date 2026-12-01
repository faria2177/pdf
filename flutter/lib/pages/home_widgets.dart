import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../services/recent_store.dart';
import '../services/thumbnail_service.dart';

/// One tool: round tinted icon with its name under it.
class HomeTool {
  const HomeTool(this.icon, this.title, this.onTap, {this.tone = 0});
  final IconData icon;
  final String title;
  final VoidCallback onTap;

  /// 0 = primary, 1 = tertiary, 2 = secondary colour of the app theme.
  final int tone;
}

/// A group of tools under a heading ("Scan", "Edit", …).
class ToolSection {
  const ToolSection(this.title, this.tools);
  final String title;
  final List<HomeTool> tools;
}

Color toneColor(ColorScheme s, int tone) => switch (tone) {
      1 => s.tertiary,
      2 => s.secondary,
      _ => s.primary,
    };

class ToolCircle extends StatelessWidget {
  const ToolCircle({required this.tool, this.size = 60, super.key});
  final HomeTool tool;
  final double size;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final c = toneColor(s, tool.tone);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: tool.onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(shape: BoxShape.circle, color: c.withValues(alpha: .14)),
              child: Icon(tool.icon, color: c, size: size * .46),
            ),
            const SizedBox(height: 8),
            Text(
              tool.title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: s.onSurface, height: 1.15),
            ),
          ],
        ),
      ),
    );
  }
}

/// 4 tools a row.
class ToolGrid extends StatelessWidget {
  const ToolGrid({required this.tools, super.key});
  final List<HomeTool> tools;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final w = (c.maxWidth / 4).floorToDouble();
      return Wrap(
        children: [
          for (final t in tools) SizedBox(width: w, child: ToolCircle(tool: t)),
        ],
      );
    });
  }
}

String two(int v) => v.toString().padLeft(2, '0');
String stamp(DateTime t) => '${two(t.day)}/${two(t.month)}/${t.year} ${two(t.hour)}:${two(t.minute)}';

/// First page (PDF), the picture (image) or a file badge, in a rounded tile.
class DocThumb extends StatefulWidget {
  const DocThumb({required this.item, this.size = 76, super.key});
  final RecentFile item;
  final double size;

  @override
  State<DocThumb> createState() => _DocThumbState();
}

class _DocThumbState extends State<DocThumb> {
  late final Future<File?>? _thumb = widget.item.isPdf ? ThumbnailService.thumbnailFor(widget.item.path) : null;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final item = widget.item;
    Widget child;
    if (item.isImage) {
      child = Image.file(File(item.path), fit: BoxFit.cover, cacheWidth: 200, gaplessPlayback: true,
          errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: s.outline));
    } else if (item.isPdf) {
      child = FutureBuilder<File?>(
        future: _thumb,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const SizedBox.shrink();
          final f = snap.data;
          if (f == null) return Center(child: Icon(Icons.lock_outline, color: s.outline));
          return Image.file(f, fit: BoxFit.cover, alignment: Alignment.topCenter, gaplessPlayback: true);
        },
      );
    } else {
      final (icon, color) = switch (item.ext) {
        'docx' || 'doc' => (Icons.description, const Color(0xFF2B579A)),
        'xlsx' || 'xls' => (Icons.table_chart, const Color(0xFF217346)),
        'pptx' || 'ppt' => (Icons.slideshow, const Color(0xFFD24726)),
        'txt' => (Icons.notes, const Color(0xFF616161)),
        'zip' => (Icons.folder_zip, const Color(0xFFF57C00)),
        _ => (Icons.insert_drive_file, s.outline),
      };
      child = Container(
        color: s.surfaceContainerHighest,
        child: Center(
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, color: Colors.white, size: widget.size * .34),
          ),
        ),
      );
    }
    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: s.outlineVariant.withValues(alpha: .6)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(fit: StackFit.expand, children: [
        child,
        if (item.isPdf)
          Positioned(
            left: 4,
            top: 4,
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(color: s.primary, borderRadius: BorderRadius.circular(4)),
              child: Icon(Icons.picture_as_pdf, size: widget.size * .2, color: s.onPrimary),
            ),
          ),
      ]),
    );
  }
}

/// A document row: thumbnail, name, "date time | ⧉ pages", tick box.
class DocRow extends StatelessWidget {
  const DocRow({
    required this.item,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.onCheck,
    this.actions,
    super.key,
  });
  final RecentFile item;
  final bool selected;
  final VoidCallback onTap, onLongPress, onCheck;

  /// Buttons under the row (the newest document on Home).
  final List<(String, VoidCallback)>? actions;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final meta = Text(
      stamp(item.openedAt),
      style: TextStyle(color: s.onSurfaceVariant, fontSize: 13),
    );
    return Material(
      color: selected ? s.primaryContainer.withValues(alpha: .45) : Colors.transparent,
      child: Column(children: [
        InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(children: [
              DocThumb(key: ValueKey(item.path), item: item),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(item.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 6),
                  Row(children: [
                    meta,
                    if (item.isPdf) ...[
                      Container(
                          margin: const EdgeInsets.symmetric(horizontal: 8), width: 1, height: 12, color: s.outlineVariant),
                      Icon(Icons.auto_stories_outlined, size: 14, color: s.onSurfaceVariant),
                      const SizedBox(width: 3),
                      FutureBuilder<int?>(
                        future: ThumbnailService.pageCount(item.path),
                        builder: (context, snap) => Text('${snap.data ?? ''}',
                            style: TextStyle(color: s.onSurfaceVariant, fontSize: 13)),
                      ),
                    ],
                    if (item.folder != null) ...[
                      const SizedBox(width: 8),
                      Icon(Icons.folder_outlined, size: 14, color: s.onSurfaceVariant),
                      const SizedBox(width: 2),
                      Flexible(
                        child: Text(item.folder!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: s.onSurfaceVariant, fontSize: 13)),
                      ),
                    ],
                  ]),
                ]),
              ),
              IconButton(
                onPressed: onCheck,
                icon: Icon(selected ? Icons.check_box : Icons.check_box_outline_blank,
                    color: selected ? s.primary : s.outline),
              ),
            ]),
          ),
        ),
        if (actions != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(children: [
              for (var i = 0; i < actions!.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onPressed: actions![i].$2,
                    child: Text(actions![i].$1),
                  ),
                ),
              ],
            ]),
          ),
      ]),
    );
  }
}

/// Grid cell for a document (Files, grid view).
class DocTile extends StatelessWidget {
  const DocTile({required this.item, required this.selected, required this.onTap, required this.onLongPress, super.key});
  final RecentFile item;
  final bool selected;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(children: [
          Stack(children: [
            LayoutBuilder(builder: (context, c) => DocThumb(item: item, size: c.maxWidth)),
            if (selected)
              Positioned(
                right: 4,
                top: 4,
                child: CircleAvatar(
                    radius: 11, backgroundColor: s.primary, child: Icon(Icons.check, size: 15, color: s.onPrimary)),
              ),
          ]),
          const SizedBox(height: 6),
          Text(item.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''),
              maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12.5)),
        ]),
      ),
    );
  }
}

/// Pill that looks like a search field and opens search.
class SearchPill extends StatelessWidget {
  const SearchPill({required this.onTap, this.hint = 'Search', super.key});
  final VoidCallback onTap;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Material(
      color: s.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Icon(Icons.search, color: s.onSurfaceVariant),
            const SizedBox(width: 10),
            Text(hint, style: TextStyle(color: s.onSurfaceVariant, fontSize: 16)),
          ]),
        ),
      ),
    );
  }
}

/// Tools tab: title, What's New, a banner, a sticky row of section tabs, and
/// the sections as circle grids. Tapping a tab scrolls to its section; the
/// tab follows the scrolling.
class ToolsTab extends StatefulWidget {
  const ToolsTab({required this.sections, required this.onWhatsNew, super.key});
  final List<ToolSection> sections;
  final VoidCallback onWhatsNew;

  @override
  State<ToolsTab> createState() => _ToolsTabState();
}

class _ToolsTabState extends State<ToolsTab> {
  final _scroll = ScrollController();
  late final _keys = [for (final _ in widget.sections) GlobalKey()];
  int _current = 0;
  bool _jumping = false;
  static const _barH = 52.0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_follow);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  double? _offsetOf(int i) {
    final ctx = _keys[i].currentContext;
    if (ctx == null) return null;
    final box = ctx.findRenderObject();
    if (box == null) return null;
    return RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset - _barH;
  }

  void _follow() {
    if (_jumping) return;
    var cur = 0;
    for (var i = 0; i < _keys.length; i++) {
      final o = _offsetOf(i);
      if (o != null && o <= _scroll.offset + 8) cur = i;
    }
    if (_scroll.hasClients && _scroll.offset >= _scroll.position.maxScrollExtent - 4) cur = _keys.length - 1;
    if (cur != _current) setState(() => _current = cur);
  }

  Future<void> _go(int i) async {
    final o = _offsetOf(i);
    if (o == null) return;
    setState(() => _current = i);
    _jumping = true;
    await _scroll.animateTo(o.clamp(0, _scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    _jumping = false;
  }

  void _search() {
    final all = [for (final s in widget.sections) ...s.tools];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => _ToolSearch(tools: all),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return SafeArea(
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 8, 8),
              child: Row(children: [
                const Expanded(
                  child: Text('Tools', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
                ),
                FilledButton.tonalIcon(
                  onPressed: widget.onWhatsNew,
                  icon: const Icon(Icons.article_outlined, size: 20),
                  label: const Text("What's New"),
                ),
                IconButton(onPressed: _search, icon: const Icon(Icons.search, size: 28)),
              ]),
            ),
          ),
          SliverToBoxAdapter(
            child: Container(
              margin: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              padding: const EdgeInsets.fromLTRB(20, 22, 16, 22),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                gradient: LinearGradient(
                  colors: [s.primaryContainer, s.tertiaryContainer.withValues(alpha: .9)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Text('CamStudio AI',
                          style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: s.onPrimaryContainer)),
                      const SizedBox(width: 4),
                      Icon(Icons.auto_awesome, color: s.primary),
                    ]),
                    const SizedBox(height: 6),
                    Text('Smart document tools that work on your phone.',
                        style: TextStyle(color: s.onPrimaryContainer.withValues(alpha: .85))),
                  ]),
                ),
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: s.primary,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [BoxShadow(color: s.primary.withValues(alpha: .35), blurRadius: 14, offset: const Offset(0, 6))],
                  ),
                  child: Icon(Icons.auto_awesome, color: s.onPrimary, size: 32),
                ),
              ]),
            ),
          ),
          SliverPersistentHeader(
            pinned: true,
            delegate: _TabsHeader(
              height: _barH,
              titles: [for (final x in widget.sections) x.title],
              current: _current,
              onTap: _go,
              color: s.surface,
            ),
          ),
          for (var i = 0; i < widget.sections.length; i++)
            SliverToBoxAdapter(
              key: _keys[i],
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 18, 12, 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 8, bottom: 10),
                    child: Text(widget.sections[i].title,
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  ),
                  ToolGrid(tools: widget.sections[i].tools),
                ]),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 120)),
        ],
      ),
    );
  }
}

class _TabsHeader extends SliverPersistentHeaderDelegate {
  _TabsHeader({required this.height, required this.titles, required this.current, required this.onTap, required this.color});
  final double height;
  final List<String> titles;
  final int current;
  final ValueChanged<int> onTap;
  final Color color;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final s = Theme.of(context).colorScheme;
    return Container(
      color: color,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          for (var i = 0; i < titles.length; i++)
            InkWell(
              onTap: () => onTap(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text(titles[i],
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: i == current ? FontWeight.w600 : FontWeight.w400,
                        color: i == current ? s.primary : s.onSurfaceVariant,
                      )),
                  const SizedBox(height: 6),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: i == current ? 26 : 0,
                    height: 3,
                    decoration: BoxDecoration(color: s.primary, borderRadius: BorderRadius.circular(2)),
                  ),
                ]),
              ),
            ),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(_TabsHeader old) => old.current != current || old.titles.length != titles.length || old.color != color;
}

class _ToolSearch extends StatefulWidget {
  const _ToolSearch({required this.tools});
  final List<HomeTool> tools;

  @override
  State<_ToolSearch> createState() => _ToolSearchState();
}

class _ToolSearchState extends State<_ToolSearch> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final hits = [
      for (final t in widget.tools)
        if (_q.isEmpty || t.title.toLowerCase().contains(_q.toLowerCase())) t
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
          autofocus: true,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search tools', border: OutlineInputBorder()),
          onChanged: (v) => setState(() => _q = v.trim()),
        ),
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .5),
          child: SingleChildScrollView(
            child: ToolGrid(tools: [
              for (final t in hits)
                HomeTool(t.icon, t.title, () {
                  Navigator.pop(context);
                  t.onTap();
                }, tone: t.tone),
            ]),
          ),
        ),
      ]),
    );
  }
}
